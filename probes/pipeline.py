#!/usr/bin/python3
"""Run after make viewport observe. One JSON record per offscreen pass."""
import json
import re
import subprocess
import time


def load_counters():
    telemetry = subprocess.check_output(["ioreg", "-rn", "AppleSmartBattery", "-l", "-w0"], text=True)
    keys = ["AccumulatedSystemLoad", "SystemLoadAccumulatorCount"]
    values = [re.search(r'"' + key + r'"=(\d+)', telemetry) for key in keys]
    if all(values):
        return [int(v[1]) for v in values]


def run(mode, cap):
    command = ["./viewport", "--pipeline", mode, str(cap)] if mode != "idle" else ["sleep", "5"]
    before = load_counters()
    start = time.monotonic()
    output = subprocess.check_output(["./observe", *command], stderr=subprocess.STDOUT, text=True)
    elapsed = time.monotonic() - start
    after = load_counters()
    record = dict(mode=mode, cap=cap, seconds=round(elapsed, 3))
    if mode != "idle":
        for k in ["fps", "latency_p50_ms", "latency_p95_ms", "frames"]:
            record[k] = float(re.search(r"\b" + k + r"=([0-9.]+)", output)[1])
    for key in ["ScalerUsage_0", "ScalerUsage_1", "PWR296", "PWR338", "MSR", "GPU Energy"]:
        m = re.search(r"\b" + key + r"=(\d+)", output)
        if m:
            record[key] = int(m[1])
    if before and after:
        record["load_sum"] = after[0] - before[0]
        record["load_count"] = after[1] - before[1]
    print(json.dumps(record), flush=True)


modes = ["ase", "metalfx", "linear", "serial", "native"]
for i in range(3):
    for mode in modes[i:] + modes[:i]:
        run(mode, 0)
for i in range(3):
    run("idle", 0)
    for mode in modes[i:3] + modes[:i]:
        run(mode, 60)
