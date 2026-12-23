"""Two clients, one disposable Codex server and a loopback-only fake model."""
import json
import os
import queue
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from contextlib import ExitStack
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from websockets.sync.client import unix_connect


class MockModel(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        self.rfile.read(int(self.headers["Content-Length"]))
        self.server.calls.put(self.path)
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        self.wfile.write(b'data: {"type":"response.created","response":{"id":"resp_fake"}}\n\n')
        self.wfile.flush()
        self.server.release.wait(60)


class Client:
    def __init__(self, socket, home):
        self.socket = socket
        self.seq = 0
        self.events = []
        info = self.call("initialize", clientInfo={"name": "reserve_lab", "version": "1"},
                         capabilities={"experimentalApi": True})
        if Path(info["codexHome"]).resolve() != home:
            raise RuntimeError("Unexpected server home")
        self.send({"method": "initialized"})

    def send(self, obj):
        self.socket.send(json.dumps(obj))

    def receive(self, deadline):
        return json.loads(self.socket.recv(timeout=max(0, deadline - time.monotonic())))

    def call(self, method, **params):
        self.seq += 1
        self.send(dict(method=method, id=self.seq, params=params))
        deadline = time.monotonic() + 12
        while True:
            msg = self.receive(deadline)
            if msg.get("id") == self.seq and "method" not in msg:
                if "error" in msg:
                    raise RuntimeError((method, msg["error"]))
                return msg["result"]
            self.events.append(msg)

    def wait(self, method, matches):
        deadline = time.monotonic() + 10
        while True:
            for event in self.events:
                if event.get("method") == method and matches(event["params"]):
                    return event["params"]
            self.events.append(self.receive(deadline))

    def completion(self, turn):
        return self.wait("turn/completed", lambda p: p["turn"]["id"] == turn)["turn"]["status"]

    def latest(self, thread):
        return self.call("thread/turns/list", threadId=thread, itemsView="notLoaded", limit=1)["data"][0]

    def loaded(self):
        cursor = None
        while True:
            page = self.call("thread/loaded/list", limit=2, cursor=cursor)
            yield from page["data"]
            cursor = page["nextCursor"]
            if not cursor:
                return


def close_child(child):
    if child.poll() is None:
        child.terminate()
        child.wait(timeout=8)


def setup(root, stack):
    home = root / "home"
    home.mkdir()
    sock = root / "lab.sock"
    mock = ThreadingHTTPServer(("127.0.0.1", 0), MockModel)
    mock.calls = queue.Queue()
    mock.release = threading.Event()
    threading.Thread(target=mock.serve_forever, daemon=True).start()
    stack.callback(mock.server_close)
    stack.callback(mock.shutdown)
    stack.callback(mock.release.set)
    config = home / "config.toml"
    config.write_text(f"""
model_provider="lab"
model="gpt-5.4"
cli_auth_credentials_store="file"
check_for_update_on_startup=false
[analytics]
enabled=false
[model_providers.lab]
name="lab"
base_url="http://127.0.0.1:{mock.server_port}/v1"
wire_api="responses"
requires_openai_auth=false
""")
    # Read a local Swift decision. The hook never reads or stores prompt text.
    command = f"/bin/cat {root}/decision.json"
    hook = {"type": "command", "command": command, "timeout": 3}
    hooks = home / "hooks.json"
    hooks.write_text(json.dumps({"hooks": {"UserPromptSubmit": [{"hooks": [hook]}]}}))
    temp = root / "tmp"
    temp.mkdir()
    child = subprocess.Popen(
        [shutil.which("codex"), "app-server", "--listen", "unix://" + str(sock)],
        cwd=root, env=dict(HOME=str(root), CODEX_HOME=str(home), PATH="/usr/bin:/bin", TMPDIR=str(temp)),
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
    )
    stack.callback(close_child, child)
    for _ in range(150):
        if sock.is_socket():
            break
        if child.poll() is not None:
            raise RuntimeError("Lab server exited")
        time.sleep(.05)
    # macOS can make the requested path a rendezvous symlink into a
    # private per-user directory. Also check the server's unique home on init.
    parent = sock.resolve().parent.stat()
    if (not sock.is_socket() or sock.stat().st_uid != os.getuid()
            or parent.st_uid != os.getuid() or parent.st_mode & 0o077):
        raise RuntimeError("No private lab socket")
    sender, monitor = [
        Client(stack.enter_context(unix_connect(str(sock), proxy=None)), home) for _ in range(2)
    ]

    def lab_hook():
        entry, = sender.call("hooks/list", cwds=[str(root)])["data"]
        item, = entry["hooks"]
        if item["sourcePath"] != str(hooks) or item["command"] != command or item["eventName"] != "userPromptSubmit":
            raise RuntimeError("Unexpected hook in test home")
        return item

    item = lab_hook()
    with config.open("a") as out:
        print(f'[hooks.state."{item["key"]}"]\ntrusted_hash = "{item["currentHash"]}"', file=out)
    if lab_hook()["trustStatus"] != "trusted":
        raise RuntimeError("Lab hook did not load")
    return sender, monitor, mock.calls


def exercise(root, stack, policy):
    def publish(key):
        temp = root / "decision.tmp"
        temp.write_text(json.dumps(policy[key]))
        temp.replace(root / "decision.json")

    publish("above")
    sender, monitor, calls = setup(root, stack)
    message = [{"type": "text", "text": "synthetic input"}]

    def start(thread):
        return sender.call("turn/start", threadId=thread, input=message)["turn"]["id"]

    def stop(thread, turn):
        # Only exact IDs minted in this test, even if discovery returned other work.
        if owned.get(thread) != turn:
            raise RuntimeError("Not a lab turn")
        current = monitor.latest(thread)
        if current["id"] != turn or current["status"] != "inProgress":
            raise RuntimeError("Turn changed before interruption")
        monitor.call("turn/interrupt", threadId=thread, turnId=turn)

    owned = {}
    for _ in range(6):
        result = sender.call("thread/start", modelProvider="lab", cwd=str(root),
                             sandbox="read-only", approvalPolicy="never")
        if result["modelProvider"] != "lab":
            raise RuntimeError("Unexpected provider")
        thread = result["thread"]["id"]
        owned[thread] = start(thread)
    for _ in owned:
        assert calls.get(timeout=10) == "/v1/responses"
    print(f"Above reserve: {len(owned)} concurrent mock requests in progress")

    # Order matters. Close admission before interrupting, including queued work.
    publish("atLimit")
    assert policy["warn"] and policy["interrupt"]
    print(policy["atLimit"]["reason"])
    assert set(monitor.loaded()) == set(owned)
    for thread, turn in owned.items():
        stop(thread, turn)
    for thread, turn in owned.items():
        assert sender.completion(turn) == "interrupted"
        latest = monitor.latest(thread)
        assert latest["id"] == turn and latest["status"] == "interrupted"
    print(f"At reserve: {len(owned)} interrupted, confirmed by both clients")

    thread = next(iter(owned))
    direct = start(thread)
    sender.completion(direct)
    sender.call("thread/queue/add", threadId=thread, clientUserMessageId="queued", input=message)
    queued = sender.wait("hook/completed", lambda p: p["threadId"] == thread and
                         p["turnId"] != direct and p["run"]["status"] == "blocked")["turnId"]
    sender.completion(queued)
    for turn in (direct, queued):
        event = sender.wait("hook/completed", lambda p: p["turnId"] == turn)
        assert event["run"]["status"] == "blocked"
        assert any(e.get("text") == policy["atLimit"]["reason"] for e in event["run"]["entries"])
    assert calls.empty()
    print("Direct and queued prompts blocked with switch guidance, zero extra model requests")

    publish("afterReset")
    owned[thread] = start(thread)
    assert calls.get(timeout=10) == "/v1/responses"
    stop(thread, owned[thread])
    assert sender.completion(owned[thread]) == "interrupted"
    print("After verified synthetic refill: a new request reached the mock and was cleaned up")


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Run with assertions enabled")
    decisions = json.load(sys.stdin)
    with tempfile.TemporaryDirectory(dir="/private/tmp") as directory, ExitStack() as stack:
        exercise(Path(directory), stack, decisions)
