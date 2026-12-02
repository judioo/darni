"""Prints, for SECONDS (argument 1, default 9), the time each HID input type's idle time drops,
that is when an event of that type reached the HID system state, and when IOHIDSystem's
HIDIdleTime (ioreg) was reset. Beside screen-guard-measure.swift."""
import ctypes
import re
import subprocess
import sys
import time


def hid_idle():
    out = subprocess.run(["ioreg", "-c", "IOHIDSystem"], capture_output=True, text=True).stdout
    return int(re.search(r'"HIDIdleTime" = (\d+)', out).group(1)) / 1e9


cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
idle = cg.CGEventSourceSecondsSinceLastEventType
idle.restype = ctypes.c_double
idle.argtypes = [ctypes.c_int32, ctypes.c_uint32]
TYPES = {1: "leftMouseDown", 2: "leftMouseUp", 3: "rightMouseDown", 4: "rightMouseUp", 5: "mouseMoved",
         6: "leftMouseDragged", 7: "rightMouseDragged", 10: "keyDown", 11: "keyUp", 12: "flagsChanged",
         22: "scrollWheel", 25: "otherMouseDown", 26: "otherMouseUp", 27: "otherMouseDragged"}

end = time.time() + float(sys.argv[1] if len(sys.argv) > 1 else 9)
last = {t: idle(1, t) for t in TYPES}
print(f"{time.time():.3f} sampler start; idle s: " + " ".join(f"{TYPES[t]}={int(v)}" for t, v in last.items()), flush=True)
last_hid, tick = hid_idle(), 0
while time.time() < end:
    tick += 1
    if tick % 10 == 0:
        value = hid_idle()
        if value < last_hid - 0.02:
            print(f"{time.time() - value:.3f} ioreg HIDIdleTime reset", flush=True)
        last_hid = value
    for t in TYPES:
        value = idle(1, t)
        if value < last[t] - 0.02:
            print(f"{time.time() - value:.3f} {TYPES[t]} ({t})", flush=True)
        last[t] = value
    time.sleep(0.01)
print(f"{time.time():.3f} sampler end", flush=True)
