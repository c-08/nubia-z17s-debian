#!/usr/bin/env python3
"""Z17S 电源键 -> 背光开关

按一下息屏（背光 0），再按一下亮屏（恢复原亮度）。
只动 backlight，绝不碰 fb0/blank —— 本机 DPU 原子提交扛不住 blank=4。

注意：长按 ~10s 是 PMIC 硬件强制复位，软件无法拦截。
"""
import os
import select
import struct
import subprocess
import sys
import time

# struct input_event (arm64 64bit): timeval(8+8) + type(2) + code(2) + value(4)
EVENT_FMT = "<qqHHi"
EVENT_SIZE = struct.calcsize(EVENT_FMT)  # 24

EV_KEY = 1
KEY_POWER = 116
SCREEN = "/usr/local/sbin/z17s-screen"
BL = "/sys/class/backlight/backlight/brightness"
DEBOUNCE = 0.4          # 同一按键 400ms 内只处理一次
DEV_NAME = "pm8941_pwrkey"


def log(msg):
    print(msg, flush=True)


def find_pwrkey():
    """按名字找电源键节点，避免重启后 eventN 编号变化。"""
    base = "/sys/class/input"
    try:
        names = sorted(os.listdir(base))
    except OSError:
        return None
    for d in names:
        if not d.startswith("event"):
            continue
        try:
            with open(os.path.join(base, d, "device", "name")) as f:
                if f.read().strip() == DEV_NAME:
                    return "/dev/input/" + d
        except OSError:
            continue
    return None


def brightness():
    with open(BL) as f:
        return int(f.read().strip())


def toggle():
    try:
        cur = brightness()
    except OSError as e:
        log("brightness read failed: %s" % e)
        return
    action = "off" if cur > 0 else "on"
    try:
        r = subprocess.run([SCREEN, action], capture_output=True, text=True, timeout=5)
        out = (r.stdout or r.stderr or "").strip()
        log("KEY_POWER -> %s (%s)" % (action, out))
    except Exception as e:                                   # noqa: BLE001
        log("toggle %s failed: %s" % (action, e))


def main():
    dev = find_pwrkey()
    if not dev:
        log("FATAL: %s not found" % DEV_NAME)
        return 1
    try:
        fd = os.open(dev, os.O_RDONLY)
    except OSError as e:
        log("FATAL: open %s: %s" % (dev, e))
        return 1

    log("watching %s (KEY_POWER=%d), brightness=%d" % (dev, KEY_POWER, brightness()))
    last = 0.0
    while True:
        try:
            ready, _, _ = select.select([fd], [], [], 5)
        except InterruptedError:
            continue
        if not ready:
            continue
        try:
            data = os.read(fd, EVENT_SIZE * 32)
        except OSError as e:
            log("read error: %s (retry)" % e)
            time.sleep(1)
            continue
        for off in range(0, len(data) - EVENT_SIZE + 1, EVENT_SIZE):
            _, _, etype, code, value = struct.unpack(EVENT_FMT, data[off:off + EVENT_SIZE])
            if etype == EV_KEY and code == KEY_POWER and value == 1:
                now = time.monotonic()
                if now - last < DEBOUNCE:
                    continue
                last = now
                toggle()


if __name__ == "__main__":
    sys.exit(main())
