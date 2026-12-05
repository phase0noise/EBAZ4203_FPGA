xvc-pico firmware (https://github.com/kholia/xvc-pico, branch ng, MIT licence) adapted for this board:
  * JTAG on GP6 TMS, GP7 TCK, GP8 TDO, GP9 TDI (jtag.h)
  * console UART bridge unchanged: GP0 TX -> board RX, GP1 RX <- board TX, 115200 (COM port)
  * opening the COM port at 1200 baud reboots into the USB bootloader (xvcPico.c)
Build and flash:  powershell -File pico\build-firmware.ps1 [-Flash]
