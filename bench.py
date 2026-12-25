#!/usr/bin/python3
"""Run from the build directory. Write the measurements to standard output."""
import re
import statistics
import subprocess


def run(*args, expected=0):
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    print("$", *args)
    print(result.stdout, end="", flush=True)
    if result.returncode != expected:
        raise SystemExit(f"unexpected return code {result.returncode}")
    return result.stdout


run("sw_vers")
run("sysctl", "-n", "machdep.cpu.brand_string", "hw.model")
run("/usr/bin/python3", "hardware.py")
sweep = run("./scaler", "check")
for fmt in ("BGRA", "420v"):
    if f"{fmt} 2x dir=1 outside=0/4032 worst=0" not in sweep:
        raise SystemExit(f"{fmt} edge regression")
ratios = run("./scaler", "ratios")
for fmt in ("BGRA", "420v"):
    if f"{fmt} 4x dir=2 outside=0/4032 worst=0" not in ratios:
        raise SystemExit(f"{fmt} two-pass edge regression")
for mode in ("enhance-rgb", "dir-down"):
    if "0xe00002c2" not in run("./scaler", mode, "1", expected=1):
        raise SystemExit(f"{mode} unexpected error")

cases = [
    ("plain", 301, 1), ("dir", 301, 1), ("dir", 301, 2),
    ("dir-fast", 301, 1), ("dir-coded", 301, 1),
    ("dir-4x", 301, 1), ("chain", 301, 1),
    ("vt", 301, 1), ("plain-y", 301, 1), ("dir-y", 301, 1), ("both", 301, 1),
    ("copy", 301, 1), ("enhance", 301, 1), ("enhance-ne", 301, 1),
    ("dir-1x", 101, 1), ("both-1x", 101, 1), ("both-1x", 101, 2),
    ("down", 601, 1), ("crop", 3001, 1), ("hist", 1001, 1), ("roi", 1501, 1),
]
metrics = ("fps", "p50_ms", "p95_ms", "p99_ms")
samples = {case: [] for case in cases}
for iteration in range(3):
    run("./observe", "sleep", "1")
    for case in cases[::(-1 if iteration == 1 else 1)]:
        mode, frames, streams = case
        output = run("./observe", "./scaler", mode, str(frames), str(streams))
        samples[case].append([float(re.search(rf"\b{key}=([0-9.]+)", output)[1]) for key in metrics])
        if mode == "copy" and "changed_Y=0/" not in output:
            raise SystemExit("copy changed luma")
        if mode in ("dir", "chain") and "vertical=64..192 sloped=64..192" not in output:
            raise SystemExit("directional upscale exceeded chart levels")

print("Medians of three runs")
print("mode streams frames_per_stream", *metrics)
for (mode, frames, streams), values in samples.items():
    print(mode, streams, frames, *(statistics.median(x) for x in zip(*values)))
