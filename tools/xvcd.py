#!/usr/bin/env python3
"""Xilinx Virtual Cable (XVC 1.0) server for the Pico JTAG firmware (pico/xvc-firmware).

    python tools/xvcd.py            listen on 127.0.0.1:2542 (Vivado / xsdb: localhost:2542)

Replaces the upstream xvcd-pico.exe. That one shifts USB packets pipelined and never clears the
device's IN endpoint, so a session that ended mid-transfer left a stale reply queued and every later
session read TDO data off by one ("device configuration unstable"). This server drains the endpoint
at every new connection and does strictly one write, one read per packet.
Needs: pip install pyusb libusb-package   (the Pico's JTAG interface uses the libusbK driver)
"""
import socket, struct, sys, time

import libusb_package
import usb.core
import usb.util

VID, PID, INTF, EP_OUT, EP_IN = 0x2E8A, 0x000A, 3, 0x05, 0x86
CMD_XFER = 0x03
FIRST, NEXT = 28, 32                   # TMS/TDI byte pairs per USB packet (64-byte packets, 5-byte header)
MAX_VECTOR = 4096                      # bytes per vector we accept in one shift


class Pico:
    def __init__(self):
        be = libusb_package.get_libusb1_backend()
        self.dev = usb.core.find(idVendor=VID, idProduct=PID, backend=be)
        if self.dev is None: sys.exit("Pico JTAG adapter (2e8a:000a) not found")
        usb.util.claim_interface(self.dev, INTF)
        self.drain()

    def drain(self):
        """Throw away replies left over from an earlier session."""
        n = 0
        while True:
            try: n += len(self.dev.read(EP_IN, 64, timeout=30))
            except usb.core.USBTimeoutError: return n

    def shift(self, nbits, tms, tdi):
        nbytes = (nbits + 7) // 8
        out, i, first = bytearray(), 0, True
        while i < nbytes:
            take = min(FIRST if first else NEXT, nbytes - i)
            pkt = bytearray(struct.pack("<BI", CMD_XFER, nbits)) if first else bytearray()
            for k in range(take):
                pkt += bytes((tms[i + k], tdi[i + k]))
            self.dev.write(EP_OUT, pkt, timeout=1000)
            got = bytes(self.dev.read(EP_IN, 64, timeout=2000))
            if len(got) != take:
                raise IOError(f"reply of {len(got)} bytes, expected {take}")
            out += got
            i += take; first = False
        return bytes(out)


def recv_exact(c, n):
    b = b""
    while len(b) < n:
        d = c.recv(n - len(b))
        if not d: raise ConnectionError("client closed")
        b += d
    return b


def serve(pico, c):
    c.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    while True:
        head = recv_exact(c, 2)
        if head == b"ge":
            recv_exact(c, 6)                               # "tinfo:"
            c.sendall(f"xvcServer_v1.0:{MAX_VECTOR}\n".encode())
        elif head == b"se":
            period = recv_exact(c, 9)[5:]                  # "ttck:" + 4 bytes
            c.sendall(period)                              # fixed TCK; report the request as accepted
        elif head == b"sh":
            recv_exact(c, 4)                               # "ift:"
            nbits = struct.unpack("<I", recv_exact(c, 4))[0]
            nb = (nbits + 7) // 8
            if nb > MAX_VECTOR: raise ValueError(f"vector of {nb} bytes too long")
            data = recv_exact(c, 2 * nb)
            c.sendall(pico.shift(nbits, data[:nb], data[nb:]) if nbits else b"")
        else:
            raise ValueError(f"unknown XVC command {head!r}")


def main():
    pico = Pico()
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("127.0.0.1", 2542)); s.listen(1)
    print("xvcd: Pico JTAG on 127.0.0.1:2542", flush=True)
    while True:
        c, _ = s.accept()
        stale = pico.drain()
        print(f"xvcd: client connected (dropped {stale} stale bytes)", flush=True)
        try:
            serve(pico, c)
        except (ConnectionError, OSError, ValueError, usb.core.USBError) as e:
            print(f"xvcd: session ended: {e}", flush=True)
        finally:
            c.close()


if __name__ == "__main__":
    main()
