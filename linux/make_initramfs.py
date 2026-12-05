#!/usr/bin/env python3
"""Build our own initramfs (cpio newc, gzip) from a static armhf BusyBox. No root/cpio needed.

    python linux/make_initramfs.py <busybox-static_armhf.deb> <out.cpio.gz>

The result is a tiny Linux userland: serial shell, network setup, and the tools needed to
poke the FPGA (devmem, /dev/xdevcfg for loading bitstreams, gpio via sysfs).
"""
import gzip, io, lzma, os, struct, sys, tarfile, time

APPLETS = """ash sh cat cp mv rm ln ls mkdir rmdir mknod chmod chown date dd df du echo env false true
grep egrep fgrep head tail hexdump xxd od sed awk sort uniq wc tr cut find xargs sleep usleep touch
mount umount free ps top kill killall dmesg uname hostname id whoami clear reset stty tty vi less more
ifconfig ip route ping ping6 nc netstat telnet telnetd tftp wget udhcpc ntpd arp traceroute nslookup
devmem lsmod insmod rmmod modprobe lspci lsusb halt reboot poweroff init watch tee basename dirname
readlink realpath seq printf test [ [[ expr md5sum sha256sum sha1sum gzip gunzip zcat tar bzip2 unzip
mdev setsid cttyhack getty login passwd adduser nproc stat sync fdisk mkfs.vfat flash_erase nandwrite
nanddump uptime lsof fuser strings timeout bc cmp diff patch crc32 hwclock i2cdetect i2cdump i2cget
i2cset i2ctransfer microcom httpd killall pidof""".split()
APPLETS = list(dict.fromkeys(APPLETS))

INIT = """#!/bin/sh
# EBAZ4203 initramfs init: bring up just enough system for development.
/bin/busybox mount -t proc proc /proc
/bin/busybox mount -t sysfs sysfs /sys
/bin/busybox mount -t devtmpfs devtmpfs /dev 2>/dev/null
mkdir -p /dev/pts /tmp /run
mount -t devpts devpts /dev/pts
mount -t tmpfs tmpfs /tmp
hostname ebaz4203

# Undo any reset vector catch a JTAG debugger left armed (it survives resets and freezes the next one).
for b in 0xF8890 0xF8892; do devmem ${b}FB0 32 0xC5ACCE55; devmem ${b}01C 32 0; done

# Our own network config: static address on the direct link to the dev VM.
ifconfig lo 127.0.0.1 up
ifconfig eth0 10.42.0.20 netmask 255.255.255.0 up

echo
echo "EBAZ4203 own-initramfs Linux $(uname -r)  -  eth0 10.42.0.20"
echo "  dashboard http://10.42.0.20/    tools: ebazctl, ditherpwm, i2cdetect, microcom"
echo

# Optional telnet on the board address only (point-to-point link). Disable by deleting this line.
telnetd -b 10.42.0.20 -l /bin/sh

# Web dashboard, also on the board address only and without authentication.
[ -x /bin/webdash ] && /bin/webdash 10.42.0.20 > /tmp/webdash.log 2>&1 &

# Shell on the serial console, with job control.
exec setsid cttyhack /bin/sh
"""

PASSWD = "root::0:0:root:/:/bin/sh\n"


class Cpio:
    def __init__(self):
        self.buf, self.ino = io.BytesIO(), 1

    def add(self, name, mode, data=b"", nlink=1, rdev=(0, 0)):
        name_b = name.encode() + b"\0"
        hdr = "070701" + "".join("%08X" % v for v in (
            self.ino, mode, 0, 0, nlink, int(time.time()), len(data), 0, 0, rdev[0], rdev[1], len(name_b), 0))
        self.ino += 1
        self.buf.write(hdr.encode() + name_b)
        self.buf.write(b"\0" * (-self.buf.tell() % 4))
        self.buf.write(data)
        self.buf.write(b"\0" * (-self.buf.tell() % 4))

    def dir(self, name): self.add(name, 0o040755, nlink=2)
    def file(self, name, data, mode=0o100755): self.add(name, mode, data)
    def link(self, name, target): self.add(name, 0o120777, target.encode())
    def dev(self, name, major, minor, kind=0o020000): self.add(name, kind | 0o600, rdev=(major, minor))

    def finish(self):
        self.add("TRAILER!!!", 0)
        return self.buf.getvalue()


def busybox_from_deb(path):
    """A .deb is an ar archive; pull data.tar.* out of it and read ./bin/busybox."""
    raw = open(path, "rb").read()
    assert raw[:8] == b"!<arch>\n", "not a .deb"
    pos = 8
    while pos < len(raw):
        name, size = raw[pos:pos + 16].decode().strip().rstrip("/"), int(raw[pos + 48:pos + 58])
        body = raw[pos + 60:pos + 60 + size]
        pos += 60 + size + (size & 1)
        if name.startswith("data.tar"):
            data = lzma.decompress(body) if name.endswith(".xz") else gzip.decompress(body)
            with tarfile.open(fileobj=io.BytesIO(data)) as t:
                for m in t.getmembers():
                    if m.isfile() and m.name.lstrip("./") in ("bin/busybox", "usr/bin/busybox"):
                        return t.extractfile(m).read()
    raise SystemExit("busybox not found in deb")


def main(deb, out, programs=()):
    """programs: paths of extra static ARM executables to place in /bin."""
    bb = busybox_from_deb(deb)
    assert bb[:4] == b"\x7fELF" and bb[18] == 40, "expected an ARM ELF"  # e_machine 40 = ARM
    c = Cpio()
    for d in ("bin", "sbin", "usr", "usr/bin", "usr/sbin", "etc", "proc", "sys", "dev", "tmp", "run", "root", "mnt", "lib"):
        c.dir(d)
    c.file("bin/busybox", bb)
    for a in APPLETS:
        c.link(f"bin/{a}", "busybox")
    for p in programs:
        c.file("bin/" + os.path.basename(p), open(p, "rb").read())
    c.link("sbin/init", "../init")
    c.file("init", INIT.encode())
    c.file("etc/passwd", PASSWD.encode(), 0o100644)
    c.file("etc/profile", b'export PATH=/bin:/sbin:/usr/bin:/usr/sbin\nPS1="ebaz# "\nalias ll="ls -l"\n', 0o100644)
    c.link("etc/mtab", "../proc/mounts")
    c.dev("dev/console", 5, 1)
    c.dev("dev/null", 1, 3)
    data = gzip.compress(c.finish(), 9, mtime=0)
    open(out, "wb").write(data)
    print(f"{out}: {len(data)} bytes (busybox {len(bb)} bytes, {len(APPLETS)} applets)")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
