"""Read only local Runway history. Output pooled, aggregate interval counts."""
import json
import plistlib
from pathlib import Path


def summarize(accounts):
    drops, crossings = [], []
    for account in accounts:
        readings = sorted(account["snapshots"], key=lambda s: s["capturedAt"])
        for a, b in zip(readings, readings[1:]):
            if not (a.get("windowDurationMins") == b.get("windowDurationMins") == 10080
                    and a["resetAt"] == b["resetAt"] > b["capturedAt"]
                    and a.get("capacityUnits") == b.get("capacityUnits")
                    and 840 <= b["capturedAt"] - a["capturedAt"] <= 1020
                    and 0 <= a["usedPercent"] < b["usedPercent"] <= 100):
                continue
            drops.append(b["usedPercent"] - a["usedPercent"])
            if a["usedPercent"] < 95 <= b["usedPercent"]:
                crossings.append(100 - b["usedPercent"])
    drops.sort()
    print("Positive 14–17 minute intervals", len(drops))
    if drops:
        print("P50, P95, P99 and max drop in percentage points",
              [drops[int(q * (len(drops) - 1))] for q in (.5, .95, .99, 1)])
    print("Crossings to 5% or less", len(crossings))
    print("Already below 5%", sum(x < 5 for x in crossings))
    print("Already at 0%", sum(x == 0 for x in crossings))


if __name__ == "__main__":
    path = Path.home() / "Library/Preferences/com.casperkristiansson.codex-runway.plist"
    summarize(json.loads(plistlib.loads(path.read_bytes())["codex-runway.accounts.v1"]))
