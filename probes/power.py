#!/usr/bin/python3
"""Align three offscreen passes with the laptop's slow telemetry refresh."""
import json
import re
import subprocess
import sys
import time


def battery():
    text = subprocess.check_output(["ioreg", "-rn", "AppleSmartBattery", "-l", "-w0"], text=True)
    load, count = [int(re.search(r'"' + key + r'"=(\d+)', text)[1])
                   for key in ("AccumulatedSystemLoad", "SystemLoadAccumulatorCount")]
    return load, count


initial = battery()
deadline = time.monotonic() + 80
while battery() == initial:
    if time.monotonic() > deadline:
        raise SystemExit("No power telemetry update")
    time.sleep(0.25)

modes = ["linear", "ase", "metalfx"]
if sys.argv[1:] == ["--reverse"]:
    modes.reverse()
for mode in modes:
    load, count = battery()
    start = time.monotonic()
    result = subprocess.check_output(["./observe", "./viewport", "--pipeline", mode, "60", "3660"],
                                     stderr=subprocess.STDOUT, text=True)
    end_load, end_count = battery()
    print(json.dumps(dict(mode=mode, seconds=round(time.monotonic()-start, 3),
                          load_sum=end_load-load, load_count=end_count-count,
                          measurements=result.splitlines())), flush=True)
