#!/usr/bin/env python3
"""Check that the VC709 user LEDs count seconds in binary, without looking at them.

Reads `uptime` over the USB-UART, samples the LED pins over JTAG boundary scan
(bscan_sample.tcl, SAMPLE instruction only: non-intrusive), reads `uptime`
again, and compares each sampled LED value with the seconds-since-boot implied
by the two uptime readings. Cell numbers come from Vivado's BSDL file.

  python3 fpga/vc709/led_check.py [--port /dev/ttyUSB0] [--samples 12] [--interval-ms 500]
"""
import argparse
import os
import re
import subprocess
import sys
import time

import serial

HERE = os.path.dirname(os.path.abspath(__file__))
BSDL = os.path.join(os.environ.get('XILINX_VIVADO', '/tools/Xilinx/Vivado/2024.2'),
                    'data/parts/xilinx/virtex7/public/bsdl/xc7vx690t_ffg1761.bsd')
LEDS = ['AM39', 'AN39', 'AR37', 'AT37', 'AR35', 'AP41', 'AP42', 'AU39']   # led[0..7], vc709.xdc
REF = {'uart_txd': 'AU36', 'uart_rxd': 'AU33', 'cpu_reset': 'AV40'}


def bsdl_cells(pins):
    """pin -> dict(ctrl=, out=, inp=) boundary-register cell numbers."""
    text = open(BSDL).read()
    cells = {}
    for num, port, func, rest in re.findall(r'"\s*(\d+) \(BC_\d+, (\S+), (\w+), ([^)]*)\)', text):
        m = re.match(r'IO_([A-Z]+\d+)$', port)
        if not m or m.group(1) not in pins:
            continue
        c = cells.setdefault(m.group(1), {})
        if func == 'output3':
            c['out'] = int(num)
            c['ctrl'] = int(rest.split(',')[1])
            c['disable'] = int(rest.split(',')[2])
        elif func == 'input':
            c['inp'] = int(num)
    return cells


def uptime(ser):
    ser.reset_input_buffer()
    ser.write(b'uptime\r')
    buf, deadline = b'', time.time() + 5
    while time.time() < deadline:
        buf += ser.read(ser.in_waiting or 1)
        m = re.search(rb'up \d+\.\d\d s \((\d+) ticks\)', buf)
        if m and b'$ ' in buf[m.end():]:
            return int(m.group(1)), time.time(), buf.decode('latin-1')
    sys.exit(f"no uptime reply: {buf!r}")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--port', default='/dev/ttyUSB0')
    ap.add_argument('--samples', type=int, default=12)
    ap.add_argument('--interval-ms', type=int, default=500)
    ap.add_argument('--log', default=os.path.join(HERE, 'out', 'led_check.log'))
    args = ap.parse_args()
    cells = bsdl_cells(set(LEDS) | set(REF.values()))
    log = open(args.log, 'w')
    log.write(f"BSDL {BSDL}\ncells {cells}\n")

    ser = serial.Serial(args.port, 115200, timeout=0.05)
    t1, h1, r1 = uptime(ser)
    out = subprocess.run(['xsdb', os.path.join(HERE, 'bscan_sample.tcl'), str(args.samples), str(args.interval_ms)],
                         capture_output=True, text=True, timeout=300)
    t2, h2, r2 = uptime(ser)
    ser.close()
    log.write(f"uptime1 {t1} ticks at {h1:.3f}\nuptime2 {t2} ticks at {h2:.3f}\n{out.stdout}\n{out.stderr}\n")
    samples = [l.split() for l in out.stdout.splitlines() if l.startswith('SAMPLE')]
    if out.returncode != 0 or not samples:
        sys.exit(f"xsdb failed (exit {out.returncode}): {out.stderr or out.stdout}")
    print(re.search(r'TARGET.*', out.stdout).group(0) if 'TARGET' in out.stdout else '')

    rate = (t2 - t1) / (h2 - h1)        # ticks per host second over the whole window
    ok, rows = True, []
    for _, ms, ir, bits in samples:
        hs = int(ms) / 1000.0
        if len(bits) != 3389:
            sys.exit(f"bad sample length {len(bits)}")
        b = lambda n: int(bits[n])
        driven = all(b(cells[p]['ctrl']) != cells[p]['disable'] for p in LEDS)
        core = sum(b(cells[p]['out']) << i for i, p in enumerate(LEDS))
        pad = sum(b(cells[p]['inp']) << i for i, p in enumerate(LEDS))
        exp_ticks = t1 + (hs - h1) * rate
        exp = int(exp_ticks // 100) % 256
        frac = (exp_ticks / 100) % 1                        # near a second boundary: allow +-1
        good = driven and core == pad and (core == exp or (min(frac, 1 - frac) < 0.05 and abs(core - exp) % 256 in (1, 255)))
        refs = {k: b(cells[v]['inp']) for k, v in REF.items()}
        good = good and refs == {'uart_txd': 1, 'uart_rxd': 1, 'cpu_reset': 0}
        ok &= good
        rows.append(f"{'ok ' if good else 'BAD'} t={hs - h1:6.3f}s IR={ir} driven={int(driven)} "
                    f"core={core:3d} ({core:08b}) pad={pad:3d} expected={exp:3d} refs={refs}")
    vals = [int(r.split('core=')[1].split()[0]) for r in rows]
    steps = [((b - a) % 256) for a, b in zip(vals, vals[1:])]
    counting = all(s in (0, 1) for s in steps) and sum(steps) >= 2
    report = "\n".join(rows) + (f"\nuptime {t1} -> {t2} ticks over {h2 - h1:.3f} s ({rate:.2f} ticks/s)"
                                f"\nLED values seen: {sorted(set(vals))}; steps between samples: {steps}"
                                f"\nRESULT: {'PASS' if ok and counting else 'FAIL'} "
                                f"(LEDs are driven, pads follow the core, value = seconds since boot mod 256, counting by 1)")
    print(report)
    log.write(report + "\n")
    sys.exit(0 if ok and counting else 1)


if __name__ == '__main__':
    main()
