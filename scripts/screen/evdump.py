#!/usr/bin/env python3
"""抓取电源键原始事件，带时间戳，用于判定单次按下到底上报几次。"""
import os
import select
import struct
import sys
import time

FMT = "<qqHHi"
SZ = struct.calcsize(FMT)
EV_KEY = 1
NAMES = {0: "RELEASE", 1: "PRESS", 2: "REPEAT"}

DUR = float(sys.argv[1]) if len(sys.argv) > 1 else 60.0


def find():
    for d in sorted(os.listdir("/sys/class/input")):
        if not d.startswith("event"):
            continue
        try:
            with open("/sys/class/input/%s/device/name" % d) as f:
                if f.read().strip() == "pm8941_pwrkey":
                    return "/dev/input/" + d
        except OSError:
            pass
    return None


dev = find()
if not dev:
    print("pwrkey not found")
    sys.exit(1)

fd = os.open(dev, os.O_RDONLY)
t0 = time.monotonic()
print("dumping %s for %.0fs" % (dev, DUR), flush=True)

while time.monotonic() - t0 < DUR:
    left = max(0.05, DUR - (time.monotonic() - t0))
    r, _, _ = select.select([fd], [], [], min(left, 1.0))
    if not r:
        continue
    data = os.read(fd, SZ * 64)
    for off in range(0, len(data) - SZ + 1, SZ):
        sec, usec, etype, code, value = struct.unpack(FMT, data[off:off + SZ])
        print("t=%7.3f  ev=%d (%s)  code=%d  value=%d" % (
            time.monotonic() - t0,
            0 if etype == 0 else 1,
            "SYN" if etype == 0 else "KEY",
            code, value), flush=True)

print("done", flush=True)
