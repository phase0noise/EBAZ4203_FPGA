#!/usr/bin/env python3
"""EBAZ4203 dev loop: serial U-Boot driver + built-in TFTP server.

    python tools/ebaz.py deploy [dist/ebaz_base.bit] [--wait-reset]
    python tools/ebaz.py cmd "md.l f8000170 1" "printenv"
    python tools/ebaz.py tftpd            # just serve dist/ on the board link

Needs: pip install pyserial. Everything it changes on the board lives in RAM or the
FPGA; NAND is never written.
"""
import argparse, array, glob, hashlib, os, re, shlex, shutil, socket, struct, subprocess, sys, threading, time
import urllib.request, zipfile

try:
    import serial
except ImportError:
    sys.exit("pip install pyserial")

HOST_IP, BOARD_IP = "10.42.0.10", "10.42.0.20"
PORT = "COM4"
PROMPT = "zynq-uboot> "
LOAD_ADDR = "0x4000000"
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


# --------------------------------------------------------------------------- TFTP
class Tftpd(threading.Thread):
    """Minimal read-only TFTP server (RFC 1350 + blksize/tsize options)."""

    MAX_UPLOAD = 200 * 1024 * 1024

    def __init__(self, root, bind=HOST_IP, upload_dir=None):
        """Reads are served from `root`. Writes (tftpput) are refused unless `upload_dir` is
        given; then they may only create NEW files there, with a plain-filename allow-list."""
        super().__init__(daemon=True)
        self.root, self.bind = os.path.abspath(root), bind
        self.upload_dir = os.path.abspath(upload_dir) if upload_dir else None
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.bind((bind, 69))
        self.log = []

    def run(self):
        while True:
            try:
                data, peer = self.sock.recvfrom(1024)
            except OSError:
                return
            op = struct.unpack("!H", data[:2])[0] if len(data) > 2 else 0
            if op == 1:
                threading.Thread(target=self.serve, args=(data, peer), daemon=True).start()
            elif op == 2:
                threading.Thread(target=self.serve_put, args=(data, peer), daemon=True).start()

    def serve_put(self, req, peer):
        parts = req[2:].split(b"\0")
        name = parts[0].decode(errors="replace")
        opts = {parts[i].decode().lower(): parts[i + 1].decode() for i in range(2, len(parts) - 1, 2)}
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.bind((self.bind, 0)); s.settimeout(3)

        def err(code, msg):
            s.sendto(struct.pack("!HH", 5, code) + msg.encode() + b"\0", peer)
            self.log.append(f"put refused {name!r}: {msg}")

        if not self.upload_dir: return err(2, "uploads disabled")
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,79}", name): return err(2, "bad filename")
        os.makedirs(self.upload_dir, exist_ok=True)
        path = os.path.join(self.upload_dir, name)
        if os.path.exists(path): return err(6, "file exists")
        blk = min(int(opts.get("blksize", 512)), 1468)
        if opts:
            oack = b"\x00\x06"
            if "blksize" in opts: oack += b"blksize\0" + str(blk).encode() + b"\0"
            if "tsize" in opts: oack += b"tsize\0" + opts["tsize"].encode() + b"\0"
            reply = oack
        else:
            reply = struct.pack("!HH", 4, 0)
        tmp, expect, total, t0 = path + ".part", 1, 0, time.time()
        with open(tmp, "wb") as f:
            while True:
                for _ in range(6):
                    s.sendto(reply, peer)
                    try:
                        d, p = s.recvfrom(2048)
                        if p[0] == peer[0] and len(d) >= 4 and struct.unpack("!H", d[:2])[0] == 3:
                            break
                    except socket.timeout:
                        continue
                else:
                    f.close(); os.remove(tmp); self.log.append(f"put {name} timed out"); return
                num, payload = struct.unpack("!H", d[2:4])[0], d[4:]
                if num == (expect & 0xFFFF):
                    total += len(payload)
                    if total > self.MAX_UPLOAD:
                        f.close(); os.remove(tmp); return err(3, "too large")
                    f.write(payload); expect += 1
                    reply = struct.pack("!HH", 4, num)
                    if len(payload) < blk:
                        s.sendto(reply, peer); break
                else:
                    reply = struct.pack("!HH", 4, (expect - 1) & 0xFFFF)  # duplicate: re-ACK
        os.replace(tmp, path)
        self.log.append(f"received {name} {total} B in {time.time() - t0:.2f}s")

    def serve(self, req, peer):
        parts = req[2:].split(b"\0")
        name = parts[0].decode(errors="replace").lstrip("/\\")
        opts = {parts[i].decode().lower(): parts[i + 1].decode() for i in range(2, len(parts) - 1, 2)}
        path = os.path.abspath(os.path.join(self.root, name))
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.bind((self.bind, 0)); s.settimeout(2)
        if not path.startswith(self.root + os.sep) or not os.path.isfile(path):
            s.sendto(struct.pack("!HH", 5, 1) + b"File not found\0", peer)
            self.log.append(f"404 {name}"); return
        blk = min(int(opts.get("blksize", 512)), 1468)
        size = os.path.getsize(path)
        if opts:
            oack = b"\x00\x06"
            if "blksize" in opts: oack += b"blksize\0" + str(blk).encode() + b"\0"
            if "tsize" in opts: oack += b"tsize\0" + str(size).encode() + b"\0"
            if not self.xfer(s, peer, oack, 0): return
        t0, n = time.time(), 0
        with open(path, "rb") as f:
            seq = 1
            while True:
                chunk = f.read(blk); n += len(chunk)
                if not self.xfer(s, peer, struct.pack("!HH", 3, seq & 0xFFFF) + chunk, seq & 0xFFFF): return
                seq += 1
                if len(chunk) < blk: break
        self.log.append(f"sent {name} {n} B in {time.time() - t0:.2f}s")

    @staticmethod
    def xfer(s, peer, pkt, want):
        for _ in range(8):
            s.sendto(pkt, peer)
            try:
                while True:
                    d, p = s.recvfrom(1024)
                    if p[0] == peer[0] and len(d) >= 4 and struct.unpack("!HH", d[:4]) == (4, want):
                        return True
            except socket.timeout:
                continue
        return False


# --------------------------------------------------------------------------- U-Boot console
# A JTAG debugger (hw_server) arms "reset vector catch" on both A9 cores; it survives every reset except
# power-on and freezes the board at the next reset. The CPUs can clear it themselves (memory-mapped
# debug registers), so our Linux does that at boot and right before any reboot we ask for.
CLEAR_VECTOR_CATCH = ("for b in 0xF8890 0xF8892; do devmem ${b}FB0 32 0xC5ACCE55; devmem ${b}01C 32 0; done")


def reboot_own_linux():
    """If OUR Linux is up (open telnet on the board link), ask it to reset. No button needed."""
    try:
        s = socket.create_connection((BOARD_IP, 23), 2)
    except OSError:
        return False
    with s:
        time.sleep(0.7)
        s.sendall(CLEAR_VECTOR_CATCH.encode() + b"; sync; reboot -f\n"); time.sleep(0.7)
    return True


def jtag_reset_start():
    """Start pressing RESET over JTAG (Pico XVC + xsdb) in the background. None if not possible."""
    if os.environ.get("EBAZ_NO_JTAG"): return None
    try:
        return subprocess.Popen(["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File",
                                 os.path.join(ROOT, "tools", "jtag.ps1"), "reset"],
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    except OSError:
        return None


class Console:
    def __init__(self, port=PORT):
        self.ser = serial.Serial(port, 115200, timeout=0.2)

    def read(self, secs):
        end, buf = time.time() + secs, b""
        while time.time() < end:
            d = self.ser.read(4096)
            if d: buf += d
        return buf.decode(errors="replace")

    def expect(self, text, timeout):
        buf, end = "", time.time() + timeout
        while time.time() < end:
            d = self.ser.read(4096)
            if d:
                buf += d.decode(errors="replace")
                if text in buf: return buf
        return None

    def run(self, cmd, timeout=10):
        """Send one command; return its output. Waits for a prompt that comes AFTER the command's
        echo, so a stale prompt from an earlier command can never end the wait early."""
        self.read(0.15)  # drain anything still in flight from the previous command
        self.ser.reset_input_buffer()
        self.ser.write((cmd + "\r\n").encode())
        buf, end = "", time.time() + timeout
        while time.time() < end:
            d = self.ser.read(4096)
            if not d: continue
            buf += d.decode(errors="replace")
            i = buf.find(cmd)
            if i >= 0 and PROMPT in buf[i + len(cmd):]:
                body = buf[i + len(cmd):].replace("\r", "")
                return body[:body.rindex(PROMPT)].replace(PROMPT, "").strip()
        raise RuntimeError(f"no U-Boot prompt after: {cmd}")

    def to_uboot(self, wait_reset=False):
        """Get to the U-Boot prompt, stopping autoboot when the board is (re)starting."""
        self.ser.write(b"\x03\r\n")  # Ctrl-C cancels any command left running (ping, tftp, ...)
        buf = self.read(1.0)
        if PROMPT in buf: return
        rebooting = reboot_own_linux()
        jtag = None
        if rebooting:
            print("rebooting our Linux into U-Boot...", flush=True)
        else:
            # Factory Linux, a hang, or anything else: press RESET over JTAG. It runs in the background
            # because the autoboot countdown is only a few seconds and must be watched meanwhile.
            jtag = jtag_reset_start()
            if jtag: print("resetting the board over JTAG...", flush=True)
            elif "login:" in buf or "Password" in buf or wait_reset:
                print("Board is running Linux/unknown state. Press the board RESET button now...", flush=True)
        end = time.time() + (600 if wait_reset or "login:" in buf else 90 if jtag else 40 if rebooting else 15)
        while time.time() < end:
            d = self.ser.read(4096).decode(errors="replace")
            buf = (buf + d)[-2000:]
            if jtag and jtag.poll() is not None:
                ok = "JTAG reset done" in (jtag.stdout.read() or "")
                jtag = None
                if not ok:
                    print("JTAG reset failed. Press the board RESET button now...", flush=True)
                    end = max(end, time.time() + 600)
            if "autoboot" in buf or "Hit 'd'" in buf or "U-Boot" in buf:
                self.ser.write(b"d")  # keep poking until it takes
            if PROMPT in buf:
                self.ser.write(b"\r\n"); self.read(0.3); return
        raise RuntimeError("could not reach U-Boot (is another program holding COM4?)")


def board_network(con):
    con.run(f"setenv ipaddr {BOARD_IP}"); con.run(f"setenv serverip {HOST_IP}")


def tftp_get(con, name, addr=LOAD_ADDR, timeout=60):
    """Fetch a file into RAM; returns its size or None. Also our proof that the link is up."""
    try:
        out = con.run(f"tftpboot {addr} {name}", timeout)
    except RuntimeError:  # no link / no PL: U-Boot keeps retrying; cancel it
        con.ser.write(b"\x03\r\n"); con.read(1.0)
        return None
    m = re.search(r"Bytes transferred = (\d+)", out)
    return int(m.group(1)) if m else None


def stock_fabric(con):
    """Cold PL (power-up, or a failed load) means no Ethernet in U-Boot. The stock bitstream in NAND
    brings it up (the same commands the factory boot uses); our own fabric then replaces it over TFTP."""
    print("no network: loading the stock fabric from NAND to bring Ethernet up first", flush=True)
    out = con.run("nand read 0x100000 0x2220000 0x300000", 60)
    if "OK" not in out: sys.exit("NAND read of stock fabric failed:\n" + out)
    con.run("fpga loadb 0 0x100000 0x300000", 30)
    time.sleep(3)


def cmd_deploy(a):
    # U-Boot 2015.07 rejects Vivado 2025.2 .bit headers, so load the raw .bin with `fpga load`.
    path = os.path.abspath(a.bitfile)
    if path.endswith(".bit"): path = path[:-4] + ".bin"
    if not os.path.isfile(path): sys.exit(f"missing {path} (run tools\\build.ps1)")
    srv = Tftpd(os.path.dirname(path)); srv.start()
    con = Console(); con.to_uboot(a.wait_reset)
    board_network(con)
    return 0 if load_fabric(con, srv, path) else 2


def load_fabric(con, srv, path):
    name = os.path.basename(path)
    print(f"tftp {name} ...", flush=True)
    size = tftp_get(con, name, timeout=25)
    if not size:
        stock_fabric(con); board_network(con)
        size = tftp_get(con, name)
    if not size: sys.exit("TFTP failed; server log: " + str(srv.log))
    print(f"  {size} bytes; {srv.log[-1] if srv.log else ''}")
    out = con.run(f"fpga load 0 {LOAD_ADDR} {size}", 30)
    print("  " + (out.replace("\n", " | ") or "(no output)"))
    if re.search(r"error|fail|not recogni|invalid|timeout", out, re.I):
        sys.exit("FPGA load failed")
    # Make every EMIO GPIO an input before anything else touches the pins.
    for r in ("e000a284", "e000a2c4", "e000a288", "e000a2c8"): con.run(f"mw.l {r} 0 1")
    print("fabric configured; EMIO GPIO all inputs")
    # Our fabric replaced the stock one, so a TFTP fetch now proves OUR Ethernet path.
    time.sleep(3)  # PHY relinks after reconfiguration
    ok = any(tftp_get(con, name, "0x6000000", 30) == size for _ in range(3))
    print("ethernet through our fabric:", "UP (TFTP round trip ok)" if ok else "NO RESPONSE")
    return ok


def cmd_boot(a):
    """Load our fabric, then boot our own Linux (kernel + dtb + initramfs) from RAM over TFTP."""
    dist = os.path.join(ROOT, "dist")
    for f in ("ebaz_base.bin", "uImage", "ebaz.dtb", "initramfs.uimg"):
        if not os.path.isfile(os.path.join(dist, f)): sys.exit(f"missing dist\\{f} (tools\\build.ps1, linux\\make_boot.py)")
    srv = Tftpd(dist); srv.start()
    con = Console(); con.to_uboot(a.wait_reset); board_network(con)
    if not a.no_fabric and not load_fabric(con, srv, os.path.join(dist, "ebaz_base.bin")): return 2
    for name, addr in (("uImage", "0x2080000"), ("initramfs.uimg", "0x4000000"), ("ebaz.dtb", "0x2000000")):
        size = tftp_get(con, name, addr)
        if not size: sys.exit(f"TFTP of {name} failed")
        print(f"  {name:15} {size:>8} B -> {addr}")
    os.makedirs(os.path.join(ROOT, "dist", "logs"), exist_ok=True)
    logf = os.path.join(ROOT, "dist", "logs", "boot-" + time.strftime("%Y%m%d-%H%M%S") + ".log")
    con.ser.reset_input_buffer()
    con.ser.write(b"bootm 0x2080000 0x4000000 0x2000000\r\n")
    print("booting... (console log -> " + os.path.relpath(logf, ROOT) + ")", flush=True)
    buf, end = "", time.time() + a.timeout
    with open(logf, "w") as lf:
        while time.time() < end:
            d = con.ser.read(4096).decode(errors="replace")
            if d: buf += d; lf.write(d); lf.flush()
            if "own-initramfs" in buf or "Kernel panic" in buf or "Unhandled fault" in buf:
                buf += con.read(2.0); lf.write(buf[-2000:]); break
    print("---- last console lines ----")
    print("\n".join(buf.replace("\r", "").splitlines()[-25:]))
    return 0 if "own-initramfs" in buf else 3


NAND_PARTS = [  # from the stock device tree; read-only, nothing here is ever written back
    ("nand-fsbl-uboot", 0x000000, 0x300000),
    ("nand-linux", 0x300000, 0x500000),
    ("nand-device-tree", 0x800000, 0x020000),
    ("nand-rootfs", 0x820000, 0xA00000),
    ("nand-jffs2", 0x1220000, 0x1000000),
    ("nand-bitstream-head", 0x2220000, 0x400000),
]


def cmd_backup(a):
    """Read stock NAND partitions into RAM and pull them to backup/<tag>/ over TFTP, CRC-checked."""
    import zlib
    outdir = os.path.join(ROOT, "backup", a.tag)
    srv = Tftpd(os.path.join(ROOT, "dist"), upload_dir=outdir); srv.start()
    con = Console(); con.to_uboot(a.wait_reset); board_network(con)
    bad = 0
    for name, off, size in NAND_PARTS:
        out = con.run(f"nand read 0x8000000 0x{off:x} 0x{size:x}", 120)
        if "OK" not in out: print(f"{name}: NAND read failed: {out}"); bad += 1; continue
        m = re.search(r"==> ([0-9a-fA-F]{8})\s*$", con.run(f"crc32 0x8000000 0x{size:x}", 60))
        f = os.path.join(outdir, name + ".bin")
        if not os.path.isfile(f):  # existing files are re-verified against a fresh NAND read, never overwritten
            con.run(f"tftpput 0x8000000 0x{size:x} {name}.bin", 180)
        if not os.path.isfile(f): print(f"{name}: upload missing; log {srv.log[-2:]}"); bad += 1; continue
        mine = "%08x" % (zlib.crc32(open(f, "rb").read()) & 0xFFFFFFFF)
        ok = m and m.group(1).lower() == mine and os.path.getsize(f) == size
        print(f"{name:22} {size:>9} B  crc {mine}  {'OK' if ok else 'MISMATCH (board ' + str(m and m.group(1)) + ')'}")
        bad += 0 if ok else 1
    print(f"backup in {outdir}: {'all verified' if not bad else str(bad) + ' problem(s)'}")
    return 1 if bad else 0


def cmd_cmd(a):
    con = Console(); con.to_uboot(a.wait_reset)
    for c in a.commands: print(f"> {c}\n{con.run(c)}")


class LinuxShell:
    """Command runner for the board's Linux: telnet (fast) if reachable, else the paced serial console."""

    def __init__(self, timeout=15, serial_only=False):
        self.timeout, self.sock, self.ser = timeout, None, None
        try:
            if serial_only: raise OSError("serial requested")
            self.sock = socket.create_connection((BOARD_IP, 23), 3); self.sock.settimeout(0.3)
            self.transport = "telnet"
        except OSError:
            self.ser = serial.Serial(PORT, 115200, timeout=0.2); self.transport = "serial"
        self.send("\n"); self.recv(0.5)

    def send(self, text):
        data = text.encode()
        if self.sock: self.sock.sendall(data); return
        for i in range(0, len(data), 32):  # the Pico UART bridge drops bytes unless paced
            self.ser.write(data[i:i + 32]); time.sleep(0.01)

    def recv(self, secs):
        end, out = time.time() + secs, b""
        while time.time() < end:
            if self.sock:
                try: d = self.sock.recv(4096)
                except socket.timeout: continue
                except OSError: break
                if d and b"\xff" in d:  # refuse every telnet option so the session stays plain
                    clean, i = b"", 0
                    while i < len(d):
                        if d[i] == 255 and i + 2 < len(d) + 0 and d[i + 1] in (251, 252, 253, 254):
                            self.sock.sendall(bytes([255, 252 if d[i + 1] in (253, 254) else 254, d[i + 2]])); i += 3
                        else: clean += d[i:i + 1]; i += 1
                    d = clean
            else:
                d = self.ser.read(4096)
            out += d
        return out.decode(errors="replace")

    def run(self, cmd):
        # The marker is computed by the shell ($((1+1))), so the echoed command line can't match it.
        self.send(f"{cmd}\necho __EBAZ_$((1+1))_$?__\n")
        buf, end = "", time.time() + self.timeout
        while time.time() < end and not re.search(r"__EBAZ_2_(\d+)__", buf):
            buf += self.recv(0.3)
        m = re.search(r"__EBAZ_2_(\d+)__", buf)
        body = buf[:m.start()].replace("\r", "") if m else buf.replace("\r", "")
        lines = [l for l in body.splitlines()[1:] if l.strip() and "__EBAZ_$((1+1))" not in l]
        return "\n".join(lines), (int(m.group(1)) if m else None)


def cmd_sh(a):
    sh = LinuxShell(a.timeout, a.serial)
    print(f"[{sh.transport}]")
    for c in a.commands:
        out, rc = sh.run(c)
        print(f"# {c}" + (f"   (exit {rc})" if rc else "") + ("\n" + out if out else ""))


def cmd_xbin(a):
    """dist/X.bin (Vivado, for U-Boot) -> dist/X.bit.bin (32-bit words byte-swapped, for /dev/xdevcfg)."""
    for src in a.files or glob.glob(os.path.join(ROOT, "dist", "*.bin")):
        if src.endswith(".bit.bin"): continue
        raw = open(src, "rb").read(); raw += b"\0" * (-len(raw) % 4)
        words = array.array("I"); words.frombytes(raw); words.byteswap()
        out = src[:-4] + ".bit.bin"
        open(out, "wb").write(words.tobytes()); print(f"{os.path.basename(out)}  {len(raw)} B")


ZIG_VER = "0.17.1"
ZIG_URL = f"https://ziglang.org/download/{ZIG_VER}/zig-x86_64-windows-{ZIG_VER}.zip"
ZIG_SHA256 = "b03f477a1943673e02aca0f570e8030dffd536ce1f45cbc4d3326ec31159562e"
LOCAL = os.path.join(os.environ.get("LOCALAPPDATA", ROOT), "EBAZ4203")


def zig():
    """The ARM cross compiler: a pinned, hash-checked Zig unpacked on the local disk (no install)."""
    base = os.path.join(LOCAL, "toolchain")
    exe = os.path.join(base, "zig", f"zig-x86_64-windows-{ZIG_VER}", "zig.exe")
    if os.path.isfile(exe): return exe
    os.makedirs(base, exist_ok=True)
    archive = os.path.join(base, os.path.basename(ZIG_URL))
    if not os.path.isfile(archive):
        print(f"downloading Zig {ZIG_VER} (~100 MB)...", flush=True)
        urllib.request.urlretrieve(ZIG_URL, archive)
    with open(archive, "rb") as f:
        if hashlib.sha256(f.read()).hexdigest() != ZIG_SHA256:
            os.remove(archive); sys.exit("Zig download hash mismatch; deleted")
    with zipfile.ZipFile(archive) as z: z.extractall(os.path.join(base, "zig"))
    return exe


def compile_app(name):
    """apps/<name>.c -> dist/apps/<name>: static ARM binary (musl), runs on the board's old kernel."""
    src = os.path.join(ROOT, "apps", name + ".c")
    if not os.path.isfile(src): sys.exit(f"no such app: {src}")
    work = os.path.join(LOCAL, "apps-build"); os.makedirs(work, exist_ok=True)
    tmp = os.path.join(work, name)
    page = os.path.join(ROOT, "apps", name + ".html")
    if os.path.isfile(page):  # embed a web page as PAGE[] in <name>_html.h
        data = open(page, "rb").read() + b"\0"
        with open(os.path.join(work, name + "_html.h"), "w") as f:
            f.write("static const char PAGE[] = {" + ",".join(str(b if b < 128 else b - 256) for b in data) + "};\n")
    r = subprocess.run([zig(), "cc", "-target", "arm-linux-musleabihf", "-mcpu=cortex_a9", "-O2", "-s",
                        "-static", "-Wall", "-I", work, "-o", tmp, src, "-lm"])
    if r.returncode: sys.exit(f"compile failed: {name}")
    os.makedirs(os.path.join(ROOT, "dist", "apps"), exist_ok=True)
    out = os.path.join(ROOT, "dist", "apps", name)
    shutil.copyfile(tmp, out)
    print(f"built dist/apps/{name} ({os.path.getsize(out)} bytes)", flush=True)


def cmd_build(a):
    for n in a.apps or [os.path.splitext(os.path.basename(p))[0] for p in glob.glob(os.path.join(ROOT, "apps", "*.c"))]:
        compile_app(n)


def cmd_run(a):
    """Compile an app, send it to the running board over TFTP and run it."""
    compile_app(a.app)
    Tftpd(os.path.join(ROOT, "dist")).start()
    sh = LinuxShell(a.timeout)
    if sh.transport != "telnet": sys.exit("board Linux not reachable over telnet (python tools\\ebaz.py boot)")
    args = " ".join(shlex.quote(x) for x in a.args)
    out, rc = sh.run(f"tftp -g -r apps/{a.app} -l /tmp/{a.app} {HOST_IP} 2>/dev/null && "
                     f"chmod +x /tmp/{a.app} && /tmp/{a.app} {args}")
    print(out)
    if rc is None: print(f"(no exit status within {a.timeout}s)")
    return 1 if rc is None else rc


def cmd_tftpd(a):
    srv = Tftpd(os.path.join(ROOT, "dist")); srv.start()
    print(f"serving {srv.root} on {HOST_IP}:69 (Ctrl-C to stop)")
    while True:
        time.sleep(1)
        while srv.log: print(srv.log.pop(0), flush=True)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    sub = p.add_subparsers(dest="verb", required=True)
    d = sub.add_parser("deploy"); d.set_defaults(fn=cmd_deploy)
    d.add_argument("bitfile", nargs="?", default=os.path.join(ROOT, "dist", "ebaz_base.bit"))
    d.add_argument("--wait-reset", action="store_true", help="wait for you to press RESET")
    c = sub.add_parser("cmd"); c.set_defaults(fn=cmd_cmd); c.add_argument("commands", nargs="+")
    c.add_argument("--wait-reset", action="store_true")
    t = sub.add_parser("tftpd"); t.set_defaults(fn=cmd_tftpd)
    s = sub.add_parser("sh", help="run commands in the board's Linux shell"); s.set_defaults(fn=cmd_sh)
    s.add_argument("commands", nargs="+"); s.add_argument("--timeout", type=int, default=15)
    s.add_argument("--serial", action="store_true", help="use the serial console even if telnet works")
    x = sub.add_parser("xbin", help="make byte-swapped .bit.bin for /dev/xdevcfg"); x.set_defaults(fn=cmd_xbin)
    x.add_argument("files", nargs="*")
    k = sub.add_parser("build", help="cross-compile apps/*.c for the board"); k.set_defaults(fn=cmd_build)
    k.add_argument("apps", nargs="*")
    r = sub.add_parser("run", help="compile apps/<app>.c, upload, run on the board"); r.set_defaults(fn=cmd_run)
    r.add_argument("--timeout", type=int, default=120)
    r.add_argument("app"); r.add_argument("args", nargs=argparse.REMAINDER)
    o = sub.add_parser("boot", help="load our fabric and boot our own Linux over TFTP"); o.set_defaults(fn=cmd_boot)
    o.add_argument("--no-fabric", action="store_true"); o.add_argument("--wait-reset", action="store_true")
    o.add_argument("--timeout", type=int, default=120)
    b = sub.add_parser("backup", help="read-only dump of stock NAND to backup/<tag>/"); b.set_defaults(fn=cmd_backup)
    b.add_argument("--tag", default="stock-" + time.strftime("%Y%m%d"))
    b.add_argument("--wait-reset", action="store_true")
    a = p.parse_args(); sys.exit(a.fn(a) or 0)
