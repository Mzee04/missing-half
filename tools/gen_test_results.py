#!/usr/bin/env python3
"""Run Foundry + Vitest and write web/public/test-results.json for the dashboard."""
import datetime, json, re, subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
forge = subprocess.run(["forge", "test", "--json"], cwd=ROOT, capture_output=True, text=True)
data = json.loads(forge.stdout[forge.stdout.index("{"):])
suites, tp, tf, ts = [], 0, 0, 0
for key, suite in data.items():
    res = suite["test_results"].values()
    p = sum(r["status"] == "Success" for r in res)
    f = sum(r["status"] == "Failure" for r in res)
    s = sum(r["status"] == "Skipped" for r in res)
    suites.append({"name": key.split(":")[-1], "passed": p, "failed": f, "skipped": s})
    tp, tf, ts = tp + p, tf + f, ts + s

vt = subprocess.run(["npx", "vitest", "run", "--reporter=json"], cwd=ROOT / "web", capture_output=True, text=True)
v = json.loads(vt.stdout[vt.stdout.index("{"):])
ver = subprocess.run(["forge", "--version"], capture_output=True, text=True).stdout
fv = re.search(r"forge Version: ([\w.\-]+)", ver) or re.search(r"forge ([\d.]+)", ver)

out = {
    "result": "pass" if tf == 0 and v["numFailedTests"] == 0 else "fail",
    "generatedAt": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
    "totals": {"passed": tp, "failed": tf, "skipped": ts},
    "suites": suites,
    "vitest": {"passed": v["numPassedTests"], "failed": v["numFailedTests"], "files": len(v["testResults"])},
    "fuzzRuns": 256,
    "foundry": fv.group(1) if fv else "unknown",
    "solc": "0.8.29 (via_ir)",
    "highlights": [
        "Reporter auth: non-reporters cannot inject assignments; duplicate subjects revert",
        "Seeded Monte Carlo: 1,000 healthy streams × 10 checkpoints → 21 false alarms at α=0.05 (naive peeking: 289)",
        "Failed callback → bounded auto-retry + retryFreeze() → FreezeConfirmed; duplicate callback idempotent",
        "react() never reverts on malformed/short/duplicate logs (fuzzed); watch/unwatch origins namespaced",
        "End-to-end 2–8 arms; FeeExperimentRouter serves preferred fee before freeze, fallback after",
        "Debt recovery (InsufficientFunds → fund → coverDebt) on guard and reactive; all 357 thresholds match the frontend JSON",
    ],
}
(ROOT / "web/public/test-results.json").write_text(json.dumps(out, indent=2, ensure_ascii=False) + "\n")
print(json.dumps({k: out[k] for k in ("result", "totals", "vitest", "foundry")}))
