#!/usr/bin/python3
"""Read T6041 scaler domains and driver capabilities without changing power state."""
import re
import struct
import subprocess


def registry(*args):
    return subprocess.check_output(["ioreg", "-l", "-w", "0", "-d", "1", *args], text=True)


def prop(node, key):
    return bytes.fromhex(re.search(f'"{key}" = <([0-9a-f]+)>', node)[1])


pmgr = registry("-r", "-p", "IODeviceTree", "-n", "pmgr")
# T6041 PMGR device records contain a parent ID, device ID and 16-byte name.
devices = {ident: (name.rstrip(b"\0").decode(), parent)
           for parent, ident, name in struct.iter_unpack("<4xH20xH4x16s", prop(pmgr, "devices"))}
driver = registry("-r", "-c", "AppleM2ScalerCSCDriver")
count = int(re.search(r'"NumScalers" = (\d+)', driver)[1])
print(f"AppleM2ScalerCSCDriver NumScalers={count}")
for i in range(count):
    node = registry("-r", "-p", "IODeviceTree", "-n", f"scaler{i}")
    version, = struct.unpack("<I", prop(node, "hardware-version"))
    for gate, in struct.iter_unpack("<I", prop(node, "power-gates")):
        name, parent = devices[gate]
        if "ASE" in name:
            print(f"scaler{i} revision={version} {name}={gate:#x} parent={devices[parent][0]}={parent:#x}")
print(f"PMGR 0x9b={devices[0x9b][0]}")
for key in ("ASEApiVersion", "CapabilitiesDirectionalScaling", "CapabilitiesDirectionalScalingRatio",
            "CapabilitiesEnhancement", "CapabilitiesMinAseSourceWidth", "CapabilitiesMinAseSourceHeight",
            "FilterHorizontalTapsCount", "FilterVerticalTapsCount"):
    print(re.search(f'"IOSurfaceAccelerator{key}"=([0-9]+)', driver)[0])
print(re.search(r'"kSurfaceAcceleratorCapabilitiesHistogramValues"=\d+', driver)[0])
for key, count in re.findall(r'"((?:AppleM2ScalerCSCHal|M2ScalerScalingASEControl|IosaColorManager|IosaDPEControl)MSR\d+)"=(\d+)', registry()):
    if int(count) > 1:
        print(f"{key}={count}")

prefixes = {4: "DEV", 0: "CLK", 2: "PWR"}
for kind, ident, name in struct.iter_unpack("<HH20x40s", prop(pmgr, "perf-counters")):
    if name.startswith(b"MSR"):
        print(f"{prefixes[kind]}{ident:03d} {name.partition(bytes(1))[0].decode()}")
