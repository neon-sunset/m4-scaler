#!/usr/bin/python3
"""List exactly the scaler driver properties and installed framework exports."""
import ctypes as c
import json
import re
import subprocess


def output(*args):
    return subprocess.check_output(args, text=True)


driver = output("ioreg", "-l", "-w0", "-r", "-d1", "-c", "AppleM2ScalerCSCDriver")
fields = re.search(r'"IOSurfaceAcceleratorCapabilitiesDict" = \{(.*)\}', driver)[1]
caps = {k: int(v) for k, v in re.findall(r'"([^"]+)"=(\d+)', fields)}
assert len(caps) == fields.count("=")
path = "/System/Library/PrivateFrameworks/IOSurfaceAccelerator.framework/IOSurfaceAccelerator"
exports = output("xcrun", "dyld_info", "-exports", path)
lib = c.CDLL(path)
cf = c.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
cf.CFStringGetCString.argtypes = (c.c_void_p, c.c_char_p, c.c_long, c.c_uint32)
cf.CFStringGetCString.restype = c.c_bool
keys = {}
functions = []
for name in re.findall(r"^\s*0x[0-9a-fA-F]+\s+_(\w+)", exports, re.M):
    if name.startswith(("kIOSurfaceAccelerator", "kDisplayColor")):
        value = c.c_void_p.in_dll(lib, name)
        buf = c.create_string_buffer(256)
        if not cf.CFStringGetCString(value, buf, len(buf), 0x08000100):
            raise ValueError(name)
        keys[name] = buf.value.decode()
    else:
        functions.append(name)
print(json.dumps(dict(build=output("sw_vers", "-buildVersion").strip(),
                      chip=output("sysctl", "-n", "machdep.cpu.brand_string").strip(),
                      capabilities=caps, constants=keys, functions=sorted(functions)),
                 sort_keys=True, indent=2))
