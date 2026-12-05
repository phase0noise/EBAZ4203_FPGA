#!/usr/bin/env python3
r"""Hardware regression test: is everything that worked last time still working?

    python tools/regress.py          (or: .\dev.ps1 test)

Needs our Linux running on the board (.\dev.ps1 boot). Takes about two minutes. Checks the PL block,
every peripheral (internal loopbacks), the packet engine, the network node (ARP, ping, register
access, UDP echo) and the telemetry stream. Leaves the node switched off, as after a boot.
"""
import os, re, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import ebaz, fpgaregs

results = []


def check(name, ok, detail=""):
    results.append((name, bool(ok), detail))
    print(f"{'ok  ' if ok else 'FAIL'}  {name:34} {detail}", flush=True)


def tool(*args, timeout=120):
    r = subprocess.run([sys.executable, os.path.join(HERE, args[0]), *args[1:]], capture_output=True, text=True,
                       timeout=timeout)
    return r.stdout + r.stderr


def main():
    try:
        sh = ebaz.LinuxShell(90)
    except Exception as e:
        sys.exit(f"cannot reach the board: {e}")
    if sh.transport != "telnet":
        sys.exit("our Linux is not answering on telnet 10.42.0.20: run  .\\dev.ps1 boot  first")

    out, _ = sh.run("devmem 0x43C00000; devmem 0x43C00004")
    vals = re.findall(r"0x[0-9A-Fa-f]{8}", out)
    check("PL block present", vals[:1] == ["0xEBA24203"], " ".join(vals))

    out, rc = sh.run("ebazctl selftest")
    check("peripherals (ebazctl selftest)", "all peripherals passed" in out, out.splitlines()[-1] if out else "")
    out, rc = sh.run("pkt selftest")
    check("packet engine (pkt selftest)", "packet engine passed" in out, out.splitlines()[-1] if out else "")

    sh.run("node on > /dev/null")
    time.sleep(0.5)
    p = subprocess.run(["ping", "-n", "5", "-w", "1000", "10.42.0.21"], capture_output=True, text=True).stdout
    m = re.search(r"Received = (\d+)", p)
    check("node answers ping (10.42.0.21)", m and m.group(1) == "5", f"{m.group(1) if m else 0}/5 replies")
    try:
        ident = fpgaregs.Node().read(0, 2)
        check("node register access over UDP", ident[0] == 0xEBA24203, f"ID {ident[0]:#010x} version {ident[1]:#010x}")
    except Exception as e:
        check("node register access over UDP", False, str(e))
    rtt = tool("fpgaregs.py", "rtt", "500")
    m = re.search(r"(\d+)/(\d+) UDP echoes", rtt)
    check("node UDP echo (500)", m and int(m.group(1)) >= 495, m.group(0) if m else rtt.strip()[-80:])
    st = tool("fpgastream.py", "--seconds", "3", "--period-us", "1000")
    m = re.search(r"(\d+) packets, (\d+) lost", st)
    check("telemetry stream (3 s at 1 kHz)", m and int(m.group(1)) > 2500 and m.group(2) == "0",
          m.group(0) if m else st.strip()[-80:])
    sh = ebaz.LinuxShell(30)
    sh.run("node off > /dev/null")

    bad = [n for n, ok, _ in results if not ok]
    print(f"\n{len(results) - len(bad)}/{len(results)} passed" + (f"; FAILED: {', '.join(bad)}" if bad else ""))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
