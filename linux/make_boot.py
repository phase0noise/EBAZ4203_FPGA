#!/usr/bin/env python3
"""Assemble our network-boot Linux set into dist/:  uImage, ebaz.dtb, initramfs.uimg

    python linux/make_boot.py

 * uImage        the stock kernel, cut out of the verified NAND backup (backup/stock-*/nand-linux.bin).
                 It is the only kernel known to have this board's drivers (Zynq GEM, PS UART, devcfg...).
 * ebaz.dtb      the stock device tree, patched: our bootargs, stock PL nodes removed (the stock
                 UARTLite would hang the kernel on our fabric), our LEDs added as gpio-leds.
 * initramfs.uimg  our own userland (static BusyBox) from linux/make_initramfs.py.

Nothing is written to the board's flash: U-Boot pulls these over TFTP into RAM.
"""
import glob, hashlib, os, struct, sys, time, urllib.request, zlib

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
DIST = os.path.join(ROOT, "dist")
CACHE = os.path.join(ROOT, "dist", "cache")       # downloads and intermediates, regenerable
sys.path.insert(0, HERE)

BUSYBOX = ("https://deb.debian.org/debian/pool/main/b/busybox/busybox-static_1.37.0-6%2Bb9_armhf.deb",
           "8b35210e08d559ecc0ddb660dd96f6f9694f69eb27f1dc608f5eeda56d94509e")
EMIO_BASE = 54  # first EMIO GPIO number on Zynq
LEDS = {"green": EMIO_BASE + 42, "red": EMIO_BASE + 43}  # active low, see platform/ebaz4203.xdc


def mk_uimage(data, name, itype, comp, load=0, ep=0):
    """Legacy U-Boot image: 64-byte header + payload. Linux/ARM."""
    hdr = struct.pack(">IIIIIIIBBBB32s", 0x27051956, 0, int(time.time()), len(data), load, ep,
                      zlib.crc32(data) & 0xFFFFFFFF, 5, 2, itype, comp, name.encode()[:31])
    hdr = hdr[:4] + struct.pack(">I", zlib.crc32(hdr) & 0xFFFFFFFF) + hdr[8:]
    return hdr + data


def kernel():
    src = sorted(glob.glob(os.path.join(ROOT, "backup", "stock-*", "nand-linux.bin")))
    if not src: sys.exit("no NAND backup found: run  python tools/ebaz.py backup  first")
    raw = open(src[-1], "rb").read()
    magic, _, _, size = struct.unpack(">IIII", raw[:16])
    assert magic == 0x27051956, "nand-linux.bin does not start with a uImage header"
    img = raw[:64 + size]
    assert zlib.crc32(img[64:]) & 0xFFFFFFFF == struct.unpack(">I", img[24:28])[0], "kernel CRC mismatch"
    open(os.path.join(DIST, "uImage"), "wb").write(img)
    print(f"uImage          {len(img):>9} B  {img[32:64].rstrip(chr(0).encode()).decode()}  (from {os.path.relpath(src[-1], ROOT)})")


def dtb():
    import fdt
    d = fdt.parse_dtb(open(os.path.join(ROOT, "board", "factory.dtb"), "rb").read())
    root = d.root

    d.get_property("bootargs", "/chosen").data[:] = ["console=ttyPS0,115200 loglevel=7"]
    for n in ("serial2",):  # alias of the stock UARTLite
        if d.exist_property(n, "/aliases"): d.get_node("/aliases").remove_property(n)

    # The stock fabric's PL peripherals do not exist in our bitstream; probing them would hang the bus.
    pl = d.get_node("/amba_pl")
    for sub in [n.name for n in pl.nodes]: pl.remove_subnode(sub)

    d.get_node("/amba/watchdog@f8005000").set_property("status", "disabled")  # nothing feeds it

    gpio = d.get_node("/amba/gpio@e000a000")
    GPIO_PH = 0x10
    gpio.append(fdt.PropWords("phandle", GPIO_PH))
    leds = fdt.Node("leds")
    leds.append(fdt.PropStrings("compatible", "gpio-leds"))
    for color, num in LEDS.items():
        led = fdt.Node(f"led-{color}")
        led.append(fdt.PropStrings("label", f"ebaz:{color}"))
        led.append(fdt.PropWords("gpios", GPIO_PH, num, 1))  # flag 1 = active low
        led.append(fdt.PropStrings("default-state", "off"))
        leds.append(led)
    root.append(leds)

    # Our PL UARTs: AXI UARTLite at 0x42C0_0000 / 0x42C1_0000, IRQ_F2P[0]/[1] = GIC SPI 29/30.
    for port, (base, spi_irq) in enumerate(((0x42C00000, 29), (0x42C10000, 30))):
        u = fdt.Node(f"serial@{base:x}")
        u.append(fdt.PropStrings("compatible", "xlnx,xps-uartlite-1.00.a"))
        u.append(fdt.PropWords("reg", base, 0x10000))
        u.append(fdt.PropWords("interrupt-parent", 3))
        u.append(fdt.PropWords("interrupts", 0, spi_irq, 1))
        u.append(fdt.PropWords("clocks", 1, 15))            # clkc fclk0, the AXI clock
        u.append(fdt.PropStrings("clock-names", "ref_clk"))
        for prop, val in (("current-speed", 115200), ("xlnx,baudrate", 115200), ("xlnx,data-bits", 8),
                          ("xlnx,use-parity", 0), ("xlnx,odd-parity", 0), ("port-number", port)):
            u.append(fdt.PropWords(prop, val))
        pl.append(u)

    # PS I2C1, whose signals our fabric carries to DATA3-15/16 -> /dev/i2c-1
    i2c = d.get_node("/amba/i2c@e0005000")
    i2c.set_property("status", "okay")
    i2c.set_property("clock-frequency", 100000)

    out = d.to_dtb(version=17)
    open(os.path.join(DIST, "ebaz.dtb"), "wb").write(out)
    open(os.path.join(DIST, "ebaz.dts"), "w").write(d.to_dts())
    print(f"ebaz.dtb        {len(out):>9} B  (+ ebaz.dts for reading)")


def busybox_deb():
    os.makedirs(CACHE, exist_ok=True)
    path = os.path.join(CACHE, "busybox-static_armhf.deb")
    if not os.path.isfile(path):
        print("downloading busybox-static (pinned, hash-checked)...")
        urllib.request.urlretrieve(BUSYBOX[0], path)
    if hashlib.sha256(open(path, "rb").read()).hexdigest() != BUSYBOX[1]:
        os.remove(path); sys.exit("busybox deb hash mismatch; deleted")
    return path


def initramfs():
    import make_initramfs
    sys.path.insert(0, os.path.join(ROOT, "tools"))
    import ebaz
    programs = []
    for app in ("ebazctl", "ditherpwm", "webdash", "pkt", "node"):   # baked into /bin
        ebaz.compile_app(app)
        programs.append(os.path.join(DIST, "apps", app))
    tmp = os.path.join(CACHE, "initramfs.cpio.gz")
    make_initramfs.main(busybox_deb(), tmp, programs)
    img = mk_uimage(open(tmp, "rb").read(), "ebaz4203-initramfs", itype=3, comp=1)  # ramdisk, gzip
    open(os.path.join(DIST, "initramfs.uimg"), "wb").write(img)
    print(f"initramfs.uimg  {len(img):>9} B")


if __name__ == "__main__":
    os.makedirs(DIST, exist_ok=True)
    kernel(); dtb(); initramfs()
