# A weekly reserve for ChatGPT

## Installed behavior

The native app implements a one-time desktop quit. Enable **Weekly reserve** in Accounts for the current identity or use the account row’s menu. This Mac checks the active login and its actual weekly quota on ordinary refreshes. At 15% remaining or less, Runway checks about every five minutes when the login is idle. A successful dashboard reading restarts the five-minute interval. Sleeping, switching, failed reads and in-flight work can delay detection.

At 5% remaining or less, Runway records the trigger, requests a normal quit of the combined ChatGPT desktop app and shows a pop-up with **Open Accounts**. A declined or unconfirmed quit is reported. The notice stays in Accounts. You can reopen ChatGPT for chat immediately, and coding can also resume. The rule rearms on a verified new weekly window. Runway does not force quit, change logins, stop standalone CLI processes or install hooks.

## Earlier experiment

**Experiment only.** At 5% remaining on one selected account, stop local coding turns and block further coding prompts. Keep ChatGPT available. Display one account-specific warning with the observed balance, reset time, and actions to open Runway Accounts or check usage again. Dismissing it leaves the block in place.

> Weekly 5% reserve reached. Switch accounts in Runway or wait for the weekly reset, then retry.

Nothing in this directory runs as part of Runway. There is no live mode. The experiment uses fabricated identities and quota reads, a real disposable Codex server and a loopback model that never produces tokens. It prints a warning and verifies hook feedback. It does not install a notification, change a real login or interact with running clients.

## What worked

Tested with the macOS Codex CLI 0.179.0. Two clients connect to the **same** new App Server over a private Unix socket.

| Test | Result |
| --- | --- |
| 94.99% used | The Swift policy admits work. Six independent turns reach the mock provider concurrently. |
| 95% used | Publish the block first. The second client finds all six turns, sends a separate interrupt for each and verifies that all six ended as interrupted. |
| Direct prompt and automatically started queue entry | Both produce a blocked hook with the switch message. Zero additional model requests reach the provider. |
| Reset time passes | The Swift policy stays locked through a restart, a missing reading and a lower percentage in the same window. |
| Fresh reading after reset | A new request reaches the mock. The harness stops that test turn during cleanup. |
| Different verified account | The Swift checks leave it open and reject a stop for a mismatched or unassigned turn. Account attribution is simulated. |

The queue entry left the queue. The blocked prompt could report a completed turn. Use the hook result to explain the denial and tell the user to retry. Do not promise to resume or automatically replay an interrupted action.

A second client observed thread status changes without every turn event in the initial probe. Discover loaded threads with pagination and reconcile turn IDs using `thread/turns/list` with `itemsView: "notLoaded"`. Avoid reading transcripts. The test only interrupts IDs it created and verifies both the sender's completion event and the monitor's terminal read. An interrupt acknowledgement alone is insufficient.

## Proposed Runway behavior

1. **Opt in per account.** Place “Reserve for ChatGPT” on the account row, off by default. Bind to the verified profile and workspace. Keep this independent of Overview visibility and the combined forecast. The selected percentage is the amount to **keep**. [OpenAI's shared usage guide](https://help.openai.com/en/articles/20001625-understanding-chatgpt-and-codex-shared-usage-limits) explains why advanced ChatGPT use benefits from the reserve and why Instant text can still work after exhaustion.
2. **Verify coverage before offering enforcement.** A fresh Runway App Server cannot control turns owned by independent servers. Each participating coding client needs a verified account, an admission check and a control channel for active turns. A shared daemon alone does not establish which work is coding or which account owns it. If the desktop also handles ChatGPT conversations, require positive attribution for each turn. Show “Coverage incomplete” for unknown clients. Never quit the combined desktop, signal processes by name, replace authentication, stop the shared daemon or interrupt unrelated conversations.
3. **Observe actual weekly usage.** Use the raw `account/rateLimits/read` response bound to the active login. Look for one 10,080-minute window in either position of the Codex bucket. Reject missing identity, conflicting windows, unrelated buckets and expired readings. Never use a pooled balance, a forecast, credits or an assumed reset. The installed schema describes `account/rateLimits/updated` as sparse. Use it to trigger a fresh read, with a second identity check after the read. The mock did not establish reliable quota event delivery to a separate client.
4. **Gate new work first.** Route starts, steering, queued submissions, retries, automations and descendants through an owning client where possible. Use a synchronous [UserPromptSubmit hook](https://developers.openai.com/codex/hooks) for supported prompts. The same documentation describes PreModelRequest as diagnostic only. Hooks alone cannot guarantee coverage. A production integration must handle crashed or untrusted hooks and controller downtime. The prototype uses a 30-second freshness budget for an open decision. Expired data holds new work for verification without cancelling a running turn solely because data went stale. This timing is experimental.
5. **Stop active coding turns.** Serialize observation and state changes. Persist the lock and close admission before issuing interrupts. Recheck ownership and exact turn IDs at dispatch. Reconcile late starts and subagents, bound retries, and report any unconfirmed stops separately. Preserve unrelated terminals and account sessions. Stopping a model turn cannot undo effects or guarantee every shell command stopped.
6. **Keep the account locked.** A different verified login uses its own rule. Returning to the original account restores its lock. Invalidate open permits when identity changes. Reopen after a fresh above-reserve reading from a new weekly period. The experiment conservatively waits until the previous boundary, including after an early manual refill. A local permit never overrides provider restrictions.

The dashboard's 15-minute refresh is too coarse. Use quota events and short, coalesced rechecks during active work near the threshold. Establish an acceptable polling cadence and measure reporting delay before choosing a safety margin. An optional earlier stop can reduce overshoot. Preserve the user's explicit 5% setting unless they choose a margin. Requests already in flight, provider rounding, other devices and ChatGPT itself can spend some of the final 5%. An exact server-side reservation would require provider support.

## Implementation references

- [T3 Code's Codex adapter](https://github.com/pingdotgg/t3code/blob/3cf3327cca07e93724fa0df2e7b5bed159d7f4b0/apps/server/src/orchestration-v2/Adapters/CodexAdapter.ts#L10459-L10977) tracks turn ownership, handles late descendants and waits for completion. Its [quota mapping](https://github.com/pingdotgg/t3code/blob/3cf3327cca07e93724fa0df2e7b5bed159d7f4b0/apps/server/src/provider/codexUsageLimits.ts#L41-L85) distinguishes window duration from slot position. This experiment requires an explicit weekly duration for enforcement.
- [CodexBar's quota warnings](https://github.com/steipete/CodexBar/blob/6c9236a72a81f8ef8f43a87a8d126f1099843387/Sources/CodexBar/UsageStore/UsageStore%2BQuotaWarnings.swift) separate threshold state by account and window. Keep alert deduplication separate from repeated stop checks.
- [Paseo's Codex adapter](https://github.com/getpaseo/paseo/blob/main/packages/server/src/server/agent/providers/codex-app-server-agent.ts#L201-L209) treats shell cleanup separately from interrupting the turn. [OpenAI's interrupt tests](https://github.com/openai/codex/blob/main/codex-rs/app-server/tests/suite/v2/turn_interrupt.rs) cover stale and completed turn IDs.

## Reproduce locally

From this directory on macOS, with Swift 6, Python 3.11+ and Codex CLI on PATH, run the policy checks first. The integration step needs local socket access.

```sh
lab=$(mktemp -d)
swiftc -swift-version 6 -warnings-as-errors WeeklyReserve.swift main.swift -o "$lab/reserve"
"$lab/reserve"
python3 -m venv "$lab/venv"
"$lab/venv/bin/python" -m pip install websockets==15.0.1
"$lab/reserve" | "$lab/venv/bin/python" experiment.py
```

The test creates a fresh temporary home with a local-only provider, an empty credential environment and a hook that reads the Swift decision. It checks the hook and server home, closes its own clients and server, then removes the temporary home. The build directory and virtual environment remain in the temporary directory.

Optionally run `python3 replay.py` to quantify historical overshoot locally. It reads the saved Runway preferences and prints aggregate counts only. It restricts comparisons to rising usage over 14–17 minutes in the same weekly window with unchanged recorded capacity. This is a retrospective across accounts, not a prediction for a particular account or a measurement of sub-minute latency.
