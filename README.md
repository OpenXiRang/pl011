# pl011

ARM PrimeCell PL011 UART IP (`RegIf` APB4 slave).

## Features

- Full PL011 register map (`UARTDR`, `UARTRSR`, `UARTFR`, `UARTILPR`, `UARTIBRD`, `UARTFBRD`, `UARTLCR_H`, `UARTCR` with `LBE` loopback, `UARTIFLS`, `UARTIMSC`, `UARTRIS`, `UARTMIS`, `UARTICR`, optional `UARTDMACR`).
- Authentic ARM PrimeCell IDs at `0xFE0..0xFFC` (`0x11, 0x10, 0x14, 0x00` and `0x0D, 0xF0, 0x05, 0xB1`).
