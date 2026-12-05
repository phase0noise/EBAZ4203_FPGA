#!/usr/bin/env python3
"""Decode an ILA capture of the MII wires (tools/ila.tcl CSV) back into Ethernet frames.

    python tools/ila_decode.py dist/ila.csv mrx|mtx

Each sample is one 125 MHz fabric clock: {MII clock, valid, nibble} after the input synchronisers.
Nibbles are taken on the MII clock edge the hardware tap uses (rising for receive, falling for
transmit), frames are rebuilt from preamble/SFD onwards and their CRC-32 is checked.
"""
import csv, sys, zlib


def load(path, direction):
    with open(path, newline="") as f:
        rows = list(csv.reader(f))
    head = rows[0]
    col = next((i for i, h in enumerate(head) if f"ila_{direction}" in h or f"{direction}/mii_sync" in h), None)
    if col is None: sys.exit(f"no {direction}/mii_sync column in {head}")
    trig = next((i for i, h in enumerate(head) if h.strip().upper() == "TRIGGER"), None)
    data = []
    for r in rows[1:]:
        if len(r) <= col or not r[col].strip(): continue
        try: v = int(r[col], 16)
        except ValueError: continue                      # radix row
        data.append((v, trig is not None and r[trig].strip() == "1"))
    return data


def frames(samples, direction):
    edge_rise = direction == "mrx"
    out, nibbles, prev_clk = [], None, None
    for i, (v, _) in enumerate(samples):
        clk, dv, d = v >> 5 & 1, v >> 4 & 1, v & 15
        if prev_clk is not None and clk != prev_clk and clk == (1 if edge_rise else 0):
            if dv:
                if nibbles is None: nibbles = []
                nibbles.append(d)
            elif nibbles is not None:
                out.append(nibbles); nibbles = None
        prev_clk = clk
    if nibbles: out.append(nibbles + [None])                   # cut off by the end of the capture
    return out


def describe(nibbles):
    complete = nibbles[-1] is not None
    nib = [n for n in nibbles if n is not None]
    try: start = next(i for i, n in enumerate(nib) if n == 0xD and i >= 1 and nib[i - 1] == 5)
    except StopIteration: return f"  no SFD found in {len(nib)} nibbles"
    body = nib[start + 1:]
    data = bytes(body[i] | body[i + 1] << 4 for i in range(0, len(body) - 1, 2))
    s = f"  preamble {start} nibbles, {len(data)} bytes"
    if len(data) >= 14:
        s += (f"  dst {data[0:6].hex(':')}  src {data[6:12].hex(':')}  type 0x{data[12:14].hex()}")
    if complete and len(data) >= 64:
        ok = zlib.crc32(data[:-4]) == int.from_bytes(data[-4:], "little")
        s += f"  FCS {'OK' if ok else 'BAD'}"
        if data[12:14] == b"\x08\x00" and len(data) >= 34:
            s += f"  IPv4 {'.'.join(map(str, data[26:30]))} -> {'.'.join(map(str, data[30:34]))} proto {data[23]}"
    elif not complete:
        s += "  (capture ended inside the frame)"
    return s


def main(path, direction="mrx"):
    samples = load(path, direction)
    print(f"{len(samples)} samples ({len(samples) * 8 / 1000:.1f} us at 125 MHz) of {direction}")
    t = next((i for i, (_, tr) in enumerate(samples) if tr), 0)
    print("wire around the trigger (clk valid nibble), one row per 8 ns:")
    for i in range(max(0, t - 4), min(len(samples), t + 12)):
        v = samples[i][0]
        print(f"  {(i - t) * 8:+5d} ns  {v >> 5 & 1} {v >> 4 & 1} {v & 15:x}" + ("   <- trigger" if i == t else ""))
    fr = frames(samples, direction)
    print(f"{len(fr)} frame(s) on the wire:")
    for n in fr: print(describe(n))


if __name__ == "__main__":
    if len(sys.argv) < 2: sys.exit(__doc__)
    main(*sys.argv[1:3])
