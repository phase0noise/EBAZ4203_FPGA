#!/usr/bin/env python3
"""Talk to the FPGA's own network node (10.42.0.21) directly: no Linux, no CPU involved.

    python tools/fpgaregs.py id                     read the PL ID and version
    python tools/fpgaregs.py read 0x00c [count]     read registers (byte addresses in the PL window)
    python tools/fpgaregs.py write 0x008 0x1234     write a register (needs 'node on writes' on the board)
    python tools/fpgaregs.py watch                  live Ethernet tap counters, read over the network
    python tools/fpgaregs.py rtt [n]                round-trip times of UDP echo answered by logic
    python tools/fpgaregs.py selftest               check this client against a local fake node

The node must be switched on first, on the board:  node on   (or  node on writes).
Register names accepted instead of numbers: id version scratch cycles periph node.
"""
import os, socket, struct, sys, time

NODE = os.environ.get("EBAZ_NODE", "10.42.0.21")
PORT = 4243
NAMES = {"id": 0x000, "version": 0x004, "scratch": 0x008, "cycles": 0x00C, "periph": 0x090, "node": 0x600}
TAP_RX, TAP_TX = 0x110, 0x140
TAP_NAMES = ["frames", "bytes", "crc errors", "broadcast", "multicast", "arp", "ipv4", "ipv6"]


class Node:
    def __init__(self, host=NODE, port=PORT, timeout=0.5):
        self.addr = (host, port)
        self.s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.s.settimeout(timeout)
        self.seq = int(time.time()) & 0xFFFF0000

    def transact(self, ops):
        """ops: list of (opcode, byte_address, value). Returns [(status, value)] in the same order."""
        if not 1 <= len(ops) <= 32: raise ValueError("1..32 operations per packet")
        self.seq = (self.seq + 1) & 0xFFFFFFFF
        req = b"EBRG" + struct.pack(">I", self.seq)
        for op, addr, val in ops:
            if addr & 3 or not 0 <= addr < 0x1000: raise ValueError(f"bad address {addr:#x}")
            req += struct.pack(">BBHI", op, 0, addr, val & 0xFFFFFFFF)
        for _ in range(3):
            self.s.sendto(req, self.addr)
            try:
                while True:
                    data, _ = self.s.recvfrom(2048)
                    if len(data) == len(req) and data[:4] == b"EBRR" and struct.unpack(">I", data[4:8])[0] == self.seq:
                        return [(data[8 + 8 * i], struct.unpack(">I", data[12 + 8 * i:16 + 8 * i])[0]) for i in range(len(ops))]
            except socket.timeout:
                continue
        raise TimeoutError(f"no answer from {self.addr[0]} (is 'node on' set on the board?)")

    def read(self, addr, count=1):
        out = []
        for base in range(addr, addr + 4 * count, 4 * 32):
            n = min(32, (addr + 4 * count - base) // 4)
            for st, v in self.transact([(1, base + 4 * i, 0) for i in range(n)]):
                if st != 0x81: raise RuntimeError(f"read refused (status {st:#x})")
                out.append(v)
        return out

    def write(self, addr, value):
        (st, _), = self.transact([(2, addr, value)])
        if st == 0x42: raise PermissionError("writes not allowed: run 'node on writes' on the board")
        if st != 0x82: raise RuntimeError(f"write failed (status {st:#x})")


def num(s): return NAMES[s] if s in NAMES else int(s, 0)


def cmd_watch(n):
    prev, t0 = None, None
    print("Ethernet tap counters, read from the fabric over the network (Ctrl-C to stop)")
    while True:
        regs = n.read(TAP_RX, 8) + n.read(TAP_TX, 8); t = time.time()
        if prev:
            dt = t - t0
            rate = lambda i: (regs[i] - prev[i]) / dt
            print(f"rx {regs[0]:>9} frames {rate(1) * 8 / 1e3:8.1f} kbit/s   tx {regs[8]:>9} frames "
                  f"{rate(9) * 8 / 1e3:8.1f} kbit/s   crc errors {regs[2]}/{regs[10]}", flush=True)
        prev, t0 = regs, t
        time.sleep(1)


def cmd_rtt(count):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.settimeout(0.5)
    times = []
    for i in range(count):
        msg = struct.pack(">I", i) + b"x" * 28
        t = time.perf_counter(); s.sendto(msg, (NODE, 7))
        try:
            while True:
                d, _ = s.recvfrom(2048)
                if d == msg: times.append((time.perf_counter() - t) * 1e6); break
        except socket.timeout:
            pass
    if not times: sys.exit("no echo replies (is 'node on' set on the board?)")
    times.sort()
    print(f"{len(times)}/{count} UDP echoes answered by logic; round trip through Windows: "
          f"min {times[0]:.0f} us, median {times[len(times) // 2]:.0f} us, max {times[-1]:.0f} us")
    print("(the fabric's own part is in 'node' on the board: request end -> reply start)")


def selftest():
    """Runs the client against an in-process fake node speaking the same protocol."""
    import threading
    srv = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); srv.bind(("127.0.0.1", 0))
    regs = {0x000: 0xEBA24203, 0x004: 0x00040000}
    allow = {"w": False}

    def serve():
        while True:
            d, a = srv.recvfrom(2048)
            if d == b"stop": return
            rep = b"EBRR" + d[4:8]
            for i in range((len(d) - 8) // 8):
                op, _, addr, val = struct.unpack(">BBHI", d[8 + 8 * i:16 + 8 * i])
                if op == 1: rep += struct.pack(">BBHI", op | 0x80, 0, addr, regs.get(addr, 0))
                elif op == 2 and allow["w"]: regs[addr] = val; rep += struct.pack(">BBHI", op | 0x80, 0, addr, val)
                else: rep += struct.pack(">BBHI", op | 0x40, 0, addr, val)
            srv.sendto(rep, a)
    threading.Thread(target=serve, daemon=True).start()
    n = Node("127.0.0.1", srv.getsockname()[1])
    ok = n.read(0, 2) == [0xEBA24203, 0x00040000]
    try: n.write(8, 5); ok = False
    except PermissionError: pass
    allow["w"] = True; n.write(8, 0xDEADBEEF); ok &= n.read(8)[0] == 0xDEADBEEF
    ok &= len(n.read(0, 40)) == 40
    srv.sendto(b"stop", srv.getsockname())
    print("client selftest", "passed" if ok else "FAILED")
    return 0 if ok else 1


def main(a):
    if not a: sys.exit(__doc__)
    if a[0] == "selftest": return selftest()
    if a[0] == "rtt": return cmd_rtt(int(a[1]) if len(a) > 1 else 200)
    n = Node()
    if a[0] == "id":
        i, v = n.read(0, 2)
        print(f"ID {i:#010x} version {v:#010x}  (answered by logic at {NODE}, the CPU was not involved)")
    elif a[0] == "read":
        addr, cnt = num(a[1]), int(a[2], 0) if len(a) > 2 else 1
        for k, v in enumerate(n.read(addr, cnt)): print(f"{addr + 4 * k:#05x}: {v:#010x}  {v}")
    elif a[0] == "write":
        n.write(num(a[1]), int(a[2], 0)); print(f"{num(a[1]):#05x} <- {int(a[2], 0):#010x}")
    elif a[0] == "watch":
        try: cmd_watch(n)
        except KeyboardInterrupt: pass
    else: sys.exit(__doc__)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
