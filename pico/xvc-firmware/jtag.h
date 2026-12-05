/*
  Copyright (c) 2017 Jean THOMAS.

  Permission is hereby granted, free of charge, to any person obtaining
  a copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the Software
  is furnished to do so, subject to the following conditions:
  The above copyright notice and this permission notice shall be included in
  all copies or substantial portions of the Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
  EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES
  OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
  IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY
  CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
  TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE
  OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
*/

/**
 * @brief Handle a DirtyJTAG command
 *
 * @param usbd_dev USB device
 * @param transfer Received packet
 * @return Command needs to send data back to host
 */
void cmd_handle(uint8_t* rxbuf, uint32_t count, uint8_t* tx_buf);

// EBAZ4203 wiring (soldered): GP6 TMS, GP7 TCK, GP8 TDO, GP9 TDI. Upstream xvc-pico uses GP16-19.
static int tdi_gpio = 9;
static int tdo_gpio = 8;
static int tck_gpio = 7;
static int tms_gpio = 6;

#define JTAG_ITF     1

#define LED_PIN      25

// How does this 'feature' even work? Perhaps the 'slew rate' on Raspberry Pi
// GPIO pins (not Pico?) is slow enough to require these delays? Or the "GPIO
// engine" on Raspberry Pi is slow to register GPIO actions?
// EBAZ4203: 3 was too fast for flying wires (TDO read ~24 ns after the falling edge, DAP ACK errors).
// 40 gives roughly 1 MHz TCK with clean half-periods on both edges.
#define jtag_delay   40
// #define jtag_delay   5
// #define jtag_delay   50
