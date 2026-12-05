#!/usr/bin/env python3
"""Send remote commands that the board's FPGA executes by itself (packet engine, UDP port 4242).

    python tools/netcmd.py duty 0.25      set the network-controlled PWM (0..1)
    python tools/netcmd.py toggle         toggle the trigger output
    python tools/netcmd.py pulse          pulse the trigger output
    python tools/netcmd.py sweep [secs]   stream duty updates (fade up and down)
"""
import math, socket, sys, time

BOARD = ("10.42.0.20", 4242)


def packet(op, value=0):
    return b"EBAZ" + bytes([op]) + int(value).to_bytes(3, "big")


def duty(f):
    return packet(1, min(0xFFFFFF, max(0, round(f * 0x1000000))))


def main(a):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    if not a: sys.exit(__doc__)
    if a[0] == "duty" and len(a) > 1: s.sendto(duty(float(a[1])), BOARD)
    elif a[0] == "toggle": s.sendto(packet(2), BOARD)
    elif a[0] == "pulse": s.sendto(packet(3), BOARD)
    elif a[0] == "sweep":
        end, t0, n = time.time() + float(a[1] if len(a) > 1 else 10), time.time(), 0
        while time.time() < end:
            s.sendto(duty((0.5 - 0.5 * math.cos((time.time() - t0) * math.pi)) ** 2.2), BOARD)
            n += 1; time.sleep(0.01)
        s.sendto(duty(0), BOARD)
        print(f"sent {n} commands")
    else: sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])
