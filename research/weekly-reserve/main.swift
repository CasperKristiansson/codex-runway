import Foundation

// Synthetic identities and protocol fixtures only. This executable has no transport.
let main = Owner(profile: UUID(), accountID: "main")
let other = Owner(profile: UUID(), accountID: "other")
let start = 1_800_000_000
let boundary = start + 3600
typealias Bucket = QuotaRead.Bucket
typealias Window = QuotaRead.Window

func week(_ used: Double, reset: Int = boundary) -> Window {
    Window(usedPercent: used, resetsAt: reset, windowDurationMins: 10080)
}
func read(_ used: Double, reset: Int = boundary) -> QuotaRead {
    QuotaRead(accountId: "main", rateLimits: Bucket(limitId: "codex", primary: week(used, reset: reset),
        secondary: nil), rateLimitsByLimitId: nil)
}

var gate = WeeklyReserve(owner: main, percent: 5)!
precondition(WeeklyReserve(owner: main, percent: 0) == nil)
precondition(WeeklyReserve(owner: main, percent: 100) == nil)
precondition(gate.admission(for: nil, now: start) == .verify)
precondition(gate.admission(for: main, now: start) == .verify)
precondition(!gate.observe(read(94.99), active: main, started: start, now: start))
precondition(gate.admission(for: main, now: start + 31) == .verify)
let openGate = gate.admission(for: main, now: start)
precondition(openGate == .allow)
var simultaneous = gate
precondition(simultaneous.observe(read(95), active: main, started: start, now: start))
precondition(!simultaneous.observe(read(94), active: main, started: start, now: start))
precondition(simultaneous.admission(for: main, now: start) == .reserved(5))
let restarted = try JSONDecoder().decode(WeeklyReserve.self, from: JSONEncoder().encode(gate))
precondition(restarted.admission(for: main, now: start) == .verify)
gate.invalidatePermit()
precondition(gate.admission(for: main, now: start) == .verify)

let short = Window(usedPercent: 100, resetsAt: boundary, windowDurationMins: 300)
for bucket in [
    Bucket(limitId: "codex", primary: short, secondary: nil),
    Bucket(limitId: "codex", primary: week(96), secondary: week(97)),
    Bucket(limitId: "other", primary: week(99), secondary: nil),
    Bucket(limitId: "codex", primary: week(101), secondary: nil),
    Bucket(limitId: "codex", primary: week(99, reset: start), secondary: nil),
    Bucket(limitId: "codex", primary: Window(usedPercent: 95, resetsAt: nil, windowDurationMins: 10080), secondary: nil)
] {
    let invalid = QuotaRead(accountId: "main", rateLimits: bucket, rateLimitsByLimitId: nil)
    precondition(!gate.observe(invalid, active: main, started: start + 1, now: start + 1))
}
for id in [nil, "other"] {
    let wrong = QuotaRead(accountId: id, rateLimits: read(100).rateLimits, rateLimitsByLimitId: nil)
    precondition(!gate.observe(wrong, active: main, started: start + 1, now: start + 1))
}
precondition(!gate.observe(read(96), active: other, started: start + 1, now: start + 1))
precondition(!gate.observe(read(96), active: main, started: start + 1, now: start + 32))
precondition(!gate.shouldInterrupt(active: main, codingTurnOwner: main, now: start + 32))

let fixture = """
{"accountId":"main","rateLimits":{"limitId":"other"},
 "rateLimitsByLimitId":{"codex":{"limitId":"codex",
 "primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":\(boundary)},
 "secondary":{"usedPercent":95,"windowDurationMins":10080,"resetsAt":\(boundary)}}}}
"""
let atLimit = try JSONDecoder().decode(QuotaRead.self, from: Data(fixture.utf8))
let now = start + 33
let warning = gate.observe(atLimit, active: main, started: now, now: now)
precondition(warning)
precondition(!gate.observe(read(97), active: main, started: now + 1, now: now + 1))
precondition(!gate.observe(read(93), active: main, started: now, now: now + 2))
precondition(!gate.observe(read(94), active: main, started: now + 3, now: now + 3))
let saved = try JSONEncoder().encode(gate)
var restored = try JSONDecoder().decode(WeeklyReserve.self, from: saved)
let blocked = restored.admission(for: main, now: now + 4)
precondition(blocked == .reserved(5))
precondition(restored.admission(for: main, now: boundary + 1) == blocked)
precondition(restored.admission(for: other, now: now + 4) == .allow)
precondition(!restored.shouldInterrupt(active: other, codingTurnOwner: main, now: now + 4))
precondition(!restored.shouldInterrupt(active: main, codingTurnOwner: nil, now: now + 4))
precondition(!restored.shouldInterrupt(active: main, codingTurnOwner: other, now: now + 4))
let stop = restored.shouldInterrupt(active: main, codingTurnOwner: main, now: now + 4)
precondition(stop)
precondition(!restored.observe(read(1, reset: boundary + 604800), active: main, started: boundary + 2, now: boundary + 3))
let reset = restored.admission(for: main, now: boundary + 3)
precondition(reset == .allow)
var jumped = WeeklyReserve(owner: other, percent: 8)!
let jump = QuotaRead(accountId: "other", rateLimits: read(98).rateLimits, rateLimitsByLimitId: nil)
precondition(jumped.observe(jump, active: other, started: start, now: start))
precondition(jumped.admission(for: other, now: start) == .reserved(8))

let output: [String: Any] = ["above": openGate.hookOutput, "atLimit": blocked.hookOutput,
    "afterReset": reset.hookOutput, "interrupt": stop, "warn": warning]
print(String(decoding: try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys]), as: UTF8.self))
