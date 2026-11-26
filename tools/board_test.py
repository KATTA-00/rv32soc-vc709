#!/usr/bin/env python3
"""Drive and log the rvOS shell over the board's USB-UART, then check the output.

Opens the serial port first (so nothing is missed), optionally runs a command
that programs the FPGA over JTAG, waits for the boot banner and the "$ "
prompt, sends each shell command and waits for the next prompt, and finally
checks the transcript against the expected results. Every received byte is
logged with a host timestamp.

  python3 tools/board_test.py --port /dev/ttyUSB0 --logdir out/serial \\
      --program "vivado -mode batch -nojournal -source program.tcl" [--extended]

Outputs in --logdir: serial_raw.log (timestamped RX/TX chunks), transcript.txt
(everything received, CR removed), program.log, checks.txt.
Never sends "halt" (on the board it stops the system until CPU_RESET).
"""
import argparse
import os
import re
import subprocess
import sys
import threading
import time

import serial

SPEC_CMDS = ["help", "hello fpga", "primes 2000", "bench", "counter A &", "counter B &",
             "ps", "sleep 50", "fault", "peek", "illegal", "sort 2", "spin 2 &", "spin 2 &",
             "ps", "uptime"]


def reference_values():
    """Independent Python references, same algorithms as tests/check_os.sh."""
    x, spins = 1, []
    for _ in range(3):
        for _ in range(200000):
            x = (x * 1103515245 + 12345) & 0xffffffff
        spins.append('%08x' % x)

    def primes(n):
        return [k for k in range(2, n + 1) if all(k % d for d in range(2, int(k ** 0.5) + 1))]
    p2, p3 = primes(2000), primes(3000)
    seed, sums = 12345, []
    for _ in range(4):
        a = []
        for _ in range(256):
            seed = (seed * 1664525 + 1013904223) & 0xffffffff
            a.append(seed >> 8)
        s = 0
        for v in sorted(a):
            s = (s * 31 + v) & 0xffffffff
        sums.append('%08x' % s)
    return dict(spin=spins, p2000=(len(p2), p2[-1]), p3000=(len(p3), p3[-1]), sort=sums)


class Console:
    def __init__(self, port, baud, logdir):
        self.ser = serial.Serial(port, baud, bytesize=serial.EIGHTBITS, parity=serial.PARITY_NONE,
                                 stopbits=serial.STOPBITS_ONE, timeout=0.05,
                                 xonxoff=False, rtscts=False, dsrdtr=False)
        self.ser.reset_input_buffer()
        self.t0 = time.monotonic()
        self.buf = bytearray()
        self.marks = []                     # (host time, offset of first byte of chunk)
        self.lock = threading.Lock()
        self.raw = open(os.path.join(logdir, 'serial_raw.log'), 'w', buffering=1)
        self.log(f"opened {port} {baud} 8N1, no flow control")
        self.running = True
        self.reader = threading.Thread(target=self._read_loop, daemon=True)
        self.reader.start()

    def now(self):
        return time.monotonic() - self.t0

    def log(self, msg):
        self.raw.write(f"{self.now():10.4f} -- {msg}\n")

    def _read_loop(self):
        while self.running:
            try:
                d = self.ser.read(self.ser.in_waiting or 1)
            except serial.SerialException as e:
                self.log(f"serial error: {e}")
                break
            if d:
                t = self.now()
                with self.lock:
                    self.marks.append((t, len(self.buf)))
                    self.buf += d
                self.raw.write(f"{t:10.4f} RX {bytes(d)!r}\n")

    def size(self):
        with self.lock:
            return len(self.buf)

    def text(self, start=0, end=None):
        with self.lock:
            return bytes(self.buf[start:end]).decode('latin-1')

    def time_of(self, offset):
        with self.lock:
            t = None
            for mt, mo in self.marks:
                if mo > offset:
                    break
                t = mt
            return t

    def wait_for(self, pattern, start, timeout):
        rx = re.compile(pattern)
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            m = rx.search(self.text(start))
            if m:
                return start + m.start(), start + m.end()
            time.sleep(0.005)
        return None

    def send(self, s):
        self.raw.write(f"{self.now():10.4f} TX {s!r}\n")
        self.ser.write(s.encode())
        self.ser.flush()

    def close(self):
        self.running = False
        self.reader.join(timeout=2)
        self.ser.close()
        self.log("port closed")
        self.raw.close()


def nocr(s):
    """The console sends CR LF; checks match on LF-only text."""
    return s.replace('\r', '')


def run_commands(con, cmds, results, default_timeout):
    """Send each command, wait for the next prompt. Returns False if one timed out."""
    for cmd in cmds:
        m = re.match(r'sleep (\d+)$', cmd)
        timeout = default_timeout + (int(m.group(1)) / 100.0 if m else 0)
        start = con.size()
        t_send = con.now()
        con.send(cmd + "\r")                 # a terminal's Enter key sends CR
        hit = con.wait_for(r'\$ ', start, timeout)
        if not hit:
            results.append(dict(cmd=cmd, start=start, end=con.size(), t_send=t_send,
                                t_prompt=None, text=nocr(con.text(start))))
            con.log(f"TIMEOUT waiting for prompt after {cmd!r}")
            return False
        t_prompt = con.time_of(hit[0])
        results.append(dict(cmd=cmd, start=start, end=hit[1], t_send=t_send, t_prompt=t_prompt,
                            text=nocr(con.text(start, hit[1]))))
    return True


class Checks:
    def __init__(self):
        self.rows = []

    def add(self, group, name, ok, detail=""):
        self.rows.append((group, name, bool(ok), detail))

    def report(self):
        lines = []
        for group, name, ok, detail in self.rows:
            lines.append(f"{'PASS' if ok else 'FAIL'}  [{group}] {name}" + (f"   ({detail})" if detail else ""))
        n_ok = sum(r[2] for r in self.rows)
        lines.append(f"---- {n_ok}/{len(self.rows)} checks passed")
        return "\n".join(lines)


def seg(results, cmd, nth=0):
    hits = [r for r in results if r['cmd'] == cmd]
    return hits[nth] if len(hits) > nth else None


def check_spec(c, ref, full, boot_off, banner_t, results, end_of_spec):
    G = "spec"
    text = nocr(full[boot_off:end_of_spec])
    c.add(G, "boot banner 'rvOS booting on rv32soc'", 'rvOS booting on rv32soc' in text)
    m = re.search(r'user rx region \[00000000, ([0-9a-f]{8})\)', text)
    uro_end = m.group(1) if m else None
    c.add(G, "banner shows user rx region", uro_end, f"end={uro_end}")
    c.add(G, "shell prompt '$ ' after boot", re.search(r"rvOS shell\. Type 'help'\.\n\$ ", text))
    for r in results:
        if r['t_prompt'] is None:
            c.add(G, f"prompt returned after '{r['cmd']}'", False, "timeout")

    s = seg(results, "help")
    progs = ["hello", "counter", "spin", "primes", "sort", "bench", "fault", "peek", "illegal"]
    c.add(G, "help lists builtins and 9 programs",
          s and 'builtins: help ps kill <pid> uptime sleep <ticks> echo <text> halt' in s['text']
          and all(re.search(rf'^  {p} +\S', s['text'], re.M) for p in progs))

    s = seg(results, "hello fpga")
    c.add(G, "hello fpga: greeting from user mode with arg",
          s and re.search(r'Hello from user mode! I am pid \d+, arg: fpga', s['text']))

    n, last = ref['p2000']
    s = seg(results, "primes 2000")
    c.add(G, f"primes 2000: '{n} primes <= 2000, largest {last}'",
          s and re.search(rf'^{n} primes <= 2000, largest {last} \(\d+ ticks\)', s['text'], re.M))

    s = seg(results, "bench")
    cpi = re.findall(r'^  (primes|sort) +(\d+) cycles +(\d+) instrs  CPI (\d+\.\d{3})', s['text'], re.M) if s else []
    c.add(G, "bench prints 2 CPI lines", len(cpi) == 2,
          "; ".join(f"{k} {cy} cycles {ins} instrs CPI {v}" for k, cy, ins, v in cpi))
    c.add(G, "bench: primes result and sort round 1 checksum",
          s and re.search(rf'^{n} primes <= 2000, largest {last} ', s['text'], re.M)
          and re.search(rf'round 1 sorted checksum={ref["sort"][0]}', s['text']))

    a = seg(results, "counter A &")
    after = nocr(full[a['start']:end_of_spec]) if a else ""
    lines = re.findall(r'\[([AB])/pid (\d+)\] ([1-5]) at tick (\d+)', after)
    labs = [l[0] for l in lines]
    seqA = [int(l[2]) for l in lines if l[0] == 'A']
    seqB = [int(l[2]) for l in lines if l[0] == 'B']
    c.add(G, "counters: five lines each, counting 1..5",
          seqA == [1, 2, 3, 4, 5] and seqB == [1, 2, 3, 4, 5], f"A={seqA} B={seqB}")
    inter = 'A' in labs and 'B' in labs and labs.index('B') < len(labs) - 1 - labs[::-1].index('A')
    c.add(G, "counters interleave", inter, "order " + "".join(labs))

    s = seg(results, "ps", 0)
    c.add(G, "ps shows both background counters",
          s and len(re.findall(r'^ +\d+ +\w+ +\d+  counter &$', s['text'], re.M)) == 2)

    s = seg(results, "sleep 50")
    dt = (s['t_prompt'] - s['t_send']) if s and s['t_prompt'] else None
    c.add(G, "sleep 50 returns after ~0.5 s", dt is not None and 0.45 <= dt <= 0.80,
          f"{dt:.3f} s host time" if dt is not None else "")

    nxt = {"fault": "peek", "peek": "illegal", "illegal": "sort 2"}
    s = seg(results, "fault")
    c.add(G, "fault killed: store access fault, mtval=10000000",
          s and re.search(r'killed: store access fault at pc=[0-9a-f]{8}, mtval=10000000', s['text'])
          and re.search(r'\[pid \d+ exited with -1\]', s['text']))
    s = seg(results, "peek")
    c.add(G, f"peek killed: load access fault, mtval={uro_end} (banner rx-region end)",
          s and uro_end and re.search(rf'killed: load access fault at pc=[0-9a-f]{{8}}, mtval={uro_end}', s['text'])
          and re.search(r'\[pid \d+ exited with -1\]', s['text']))
    s = seg(results, "illegal")
    c.add(G, "illegal killed: illegal instruction (csrr mstatus)",
          s and re.search(r'killed: illegal instruction at pc=[0-9a-f]{8}, mtval=30002[0-9a-f]{3}', s['text'])
          and re.search(r'\[pid \d+ exited with -1\]', s['text']))
    for k, v in nxt.items():
        sk, sv = seg(results, k), seg(results, v)
        c.add(G, f"shell keeps working after {k} (prompt, then '{v}' runs)",
              sk and sk['t_prompt'] and sv and sv['t_prompt'] and 'unknown command' not in sv['text'])

    s = seg(results, "sort 2")
    c.add(G, f"sort 2: checksums {ref['sort'][0]} then {ref['sort'][1]}, both sorted",
          s and re.search(rf'round 1 sorted checksum={ref["sort"][0]}.*round 2 sorted checksum={ref["sort"][1]}',
                          s['text'], re.S) and 'NOT SORTED' not in s['text'])

    sp = seg(results, "spin 2 &", 0)
    after = nocr(full[sp['start']:end_of_spec]) if sp else ""
    for rnd, val in ((1, ref['spin'][0]), (2, ref['spin'][1])):
        pids = re.findall(rf'\[spin/pid (\d+)\] round {rnd} done, \d+ ticks, x=([0-9a-f]{{8}})', after)
        good = sorted(p for p, x in pids if x == val)
        c.add(G, f"each spin task: round {rnd} x={val}", len(pids) == 2 and len(set(good)) == 2,
              ", ".join(f"pid {p}: x={x}" for p, x in pids))
    c.add(G, "two spins started in background",
          len(re.findall(r'^\[\d+\] spin started in background', after, re.M)) == 2)
    s = seg(results, "ps", 1)
    c.add(G, "second ps shows both spin tasks",
          s and len(re.findall(r'^ +\d+ +\w+ +\d+  spin &$', s['text'], re.M)) == 2)

    s = seg(results, "uptime")
    m = s and re.search(r'up (\d+)\.(\d\d) s \((\d+) ticks\)', s['text'])
    if m and banner_t is not None:
        ticks = int(m.group(3))
        host = s['t_prompt'] - banner_t
        c.add(G, "uptime agrees with host time since boot banner",
              abs(ticks / 100.0 - host) <= 0.1 + 0.02 * host, f"{ticks} ticks vs {host:.2f} s host")
    else:
        c.add(G, "uptime prints 'up N.NN s (T ticks)'", False)

    c.add(G, "no PANIC / unknown command / NOT SORTED",
          not re.search(r'PANIC|unknown command|NOT SORTED', text))
    bad = [ch for ch in text if not (32 <= ord(ch) < 127 or ch in '\r\n\b')]
    c.add(G, "no garbage characters after boot (baud / framing OK)", not bad,
          f"{len(bad)} unexpected bytes" if bad else "")


EXT_CMDS = ["echo hello-from-the-host", "primes 3000", "sort 4", "spin 3 &", "spin 3 &", "sort 4",
            "sleep 200", "ps", "spin 1000 &", "ps"]


def run_extended(con, results, c, ref, default_timeout, clock_wait):
    G = "extended"
    start_ext = con.size()
    ok = run_commands(con, EXT_CMDS, results, default_timeout)
    if ok:
        s = seg(results, "ps", 3)
        m = s and re.search(r'^ +(\d+) +\w+ +\d+  spin &$', s['text'], re.M)
        pid = m.group(1) if m else None
        c.add(G, "spin 1000 & visible in ps", pid, f"pid {pid}")
        if pid:
            ok = run_commands(con, [f"kill {pid}", "ps", "kill 1", "nosuchprog"], results, default_timeout)
    if ok:
        ok = run_commands(con, ["uptime"], results, default_timeout)
        con.log(f"clock-rate check: idling {clock_wait} s")
        time.sleep(clock_wait)
        ok = ok and run_commands(con, ["uptime"], results, default_timeout)
    time.sleep(1.0)
    text = nocr(con.text(start_ext))

    s = seg(results, "echo hello-from-the-host")
    c.add(G, "echo builtin", s and '\nhello-from-the-host\n' in s['text'])
    n, last = ref['p3000']
    s = seg(results, "primes 3000")
    c.add(G, f"primes 3000: {n} primes, largest {last}",
          s and re.search(rf'^{n} primes <= 3000, largest {last} ', s['text'], re.M))
    for i in range(2):
        s = seg(results, "sort 4", i)
        ok4 = s and all(re.search(rf'round {r + 1} sorted checksum={ref["sort"][r]}', s['text']) for r in range(4))
        c.add(G, f"sort 4 (run {i + 1}{', with 2 spins competing' if i else ''}): 4 checksums match Python",
              ok4 and 'NOT SORTED' not in s['text'])
    sp = seg(results, "spin 3 &", 0)
    s1000 = seg(results, "spin 1000 &")      # its rounds print the same x values: stop before it
    after = nocr(con.text(sp['start'], s1000['start'] if s1000 else None)) if sp else ""
    for rnd in range(3):
        pids = re.findall(rf'\[spin/pid (\d+)\] round {rnd + 1} done, \d+ ticks, x=([0-9a-f]{{8}})', after)
        good = [p for p, x in pids if x == ref['spin'][rnd]]
        c.add(G, f"spin 3 x2: round {rnd + 1} x={ref['spin'][rnd]} in both tasks",
              len(good) == 2 and len(set(good)) == 2)
    s = [r for r in results if r['cmd'].startswith('kill ') and r['cmd'] != 'kill 1']
    c.add(G, "kill <pid> kills a running background task",
          s and re.search(r'\[kernel\] killed pid \d+ \(spin\)', nocr(con.text(s[0]['start']))))
    s = seg(results, "ps", 4)
    c.add(G, "killed task gone from ps", s and 'spin &' not in s['text'])
    s = seg(results, "kill 1")
    c.add(G, "shell (pid 1) is protected from kill", s and 'kill: no such pid (or protected)' in s['text'])
    s = seg(results, "nosuchprog")
    c.add(G, "unknown command reported", s and 'nosuchprog: unknown command' in s['text'])
    ups = [r for r in results if r['cmd'] == 'uptime'][1:]
    if len(ups) == 2 and all(u['t_prompt'] for u in ups):
        t = [int(re.search(r'\((\d+) ticks\)', u['text']).group(1)) for u in ups]
        host = ups[1]['t_prompt'] - ups[0]['t_prompt']
        rate = (t[1] - t[0]) / host
        c.add(G, "timer tick rate = 100 Hz vs host clock (50 MHz core clock)", abs(rate - 100) <= 0.5,
              f"{t[1] - t[0]} ticks in {host:.3f} s = {rate:.2f} Hz")
    else:
        c.add(G, "timer tick rate check", False, "uptime missing")
    c.add(G, "no PANIC / NOT SORTED / garbage", not re.search(r'PANIC|NOT SORTED', text)
          and all(32 <= ord(ch) < 127 or ch in '\r\n\b' for ch in text))
    return ok


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--port', default='/dev/ttyUSB0')
    ap.add_argument('--baud', type=int, default=115200)
    ap.add_argument('--logdir', required=True)
    ap.add_argument('--program', help='shell command that programs the FPGA (run after the port is open)')
    ap.add_argument('--boot-timeout', type=float, default=60.0)
    ap.add_argument('--cmd-timeout', type=float, default=30.0)
    ap.add_argument('--settle', type=float, default=3.0, help='seconds to keep logging after the last command')
    ap.add_argument('--extended', action='store_true', help='also run extra OS tests after the spec list')
    ap.add_argument('--clock-wait', type=float, default=30.0)
    args = ap.parse_args()
    os.makedirs(args.logdir, exist_ok=True)

    ref = reference_values()
    con = Console(args.port, args.baud, args.logdir)
    results, c = [], Checks()
    status = 0
    try:
        if args.program:
            con.log(f"programming: {args.program}")
            with open(os.path.join(args.logdir, 'program.log'), 'w') as pl:
                rc = subprocess.run(args.program, shell=True, stdout=pl, stderr=subprocess.STDOUT).returncode
            con.log(f"programming finished, exit code {rc}")
            if rc != 0:
                print(f"programming failed (exit {rc}); see {args.logdir}/program.log")
                status = 3
                return
        else:
            print("waiting for boot banner: press CPU_RESET on the board")
        hit = con.wait_for(r'rvOS booting on rv32soc', 0, args.boot_timeout)
        if not hit:
            print(f"no boot banner within {args.boot_timeout} s; received {con.size()} bytes: {con.text()[:200]!r}")
            status = 2
            return
        boot_off = max(0, hit[0] - 1)
        banner_t = con.time_of(hit[0])
        if not con.wait_for(r'\$ ', hit[1], 10):
            print("banner seen but no prompt")
            status = 2
            return
        ok = run_commands(con, SPEC_CMDS, results, args.cmd_timeout)
        time.sleep(args.settle)
        end_of_spec = con.size()
        check_spec(c, ref, con.text(), boot_off, banner_t, results, end_of_spec)
        if ok and args.extended:
            ok = run_extended(con, results, c, ref, args.cmd_timeout, args.clock_wait)
        if not ok:
            status = 4
        time.sleep(0.5)
    finally:
        full = con.text()
        con.close()
        with open(os.path.join(args.logdir, 'transcript.txt'), 'w') as f:
            f.write(full.replace('\r', ''))
        rep = c.report()
        with open(os.path.join(args.logdir, 'checks.txt'), 'w') as f:
            f.write(rep + "\n")
        print(rep)
    if status == 0 and not all(r[2] for r in c.rows):
        status = 1
    sys.exit(status)


if __name__ == '__main__':
    main()
