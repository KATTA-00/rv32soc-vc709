#!/usr/bin/env python3
"""rvtool: write C on this machine, run it on the RISC-V core in the FPGA.

  rvcc  prog.c [more.c ...] [-o NAME] [gcc flags]   compile for rvOS -> NAME.bin / NAME.elf
  rvrun prog.c|prog.bin [args...]                     compile (if .c), upload, run, attach console
        --float / --no-float   force float printf/scanf support in or out (default: on if the
                               source mentions float/double/math.h/%f; it costs ~25-40 KB)
        --bg        start it in the background and return
        --no-run    only upload; run it later from the console with 'run [args]'
        --kill      send Ctrl-C first (stops whatever runs in the foreground)
        --replace   kill a still-running earlier upload instead of refusing
  rvterm                                              interactive rvOS console

Console keys: Ctrl-] leaves (the board keeps running), Ctrl-C kills the
running program, Ctrl-D at the start of a line is end-of-file for stdin.
Environment: RVOS_PORT (default: the CP2103 USB-UART), RVOS_GCC (compiler).
"""
import glob
import os
import re
import select
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import zlib

HERE = os.path.dirname(os.path.realpath(__file__))
ROOT = os.path.dirname(HERE)                      # rv32soc/
SDK = os.path.join(ROOT, 'sdk')
SW = os.path.join(ROOT, 'sw')
BAUD = 115200
MAX_IMAGE = 0x10000 - 4096                        # APP_SIZE minus the minimum stack (kernel checks too)
BUILTINS = {'idle', 'sh', 'hello', 'counter', 'spin', 'primes', 'sort', 'bench', 'fault', 'peek', 'illegal'}
ARCH = ['-march=rv32im_zicsr', '-mabi=ilp32']


def die(msg, code=1):
    sys.stderr.write(f"rvtool: {msg}\n")
    sys.exit(code)


# ------------------------------------------------------------------ compile
def find_gcc():
    cands = [os.environ.get('RVOS_GCC', '')]
    cands += sorted(glob.glob(os.path.join(ROOT, '..', 'tools', 'xpack-riscv-none-elf-gcc-*', 'bin',
                                           'riscv-none-elf-gcc')), reverse=True)
    cands += [shutil.which('riscv-none-elf-gcc') or '']
    for c in cands:
        if c and os.access(c, os.X_OK):
            return os.path.realpath(c)
    die("RISC-V compiler not found (expected tools/xpack-riscv-none-elf-gcc-*/bin; or set RVOS_GCC)")


def tool(gcc, name):
    return gcc[:-len('gcc')] + name


def check_instructions(gcc, elf):
    """The core is RV32IM: refuse compressed, floating-point and atomic instructions."""
    out = subprocess.run([tool(gcc, 'objdump'), '-d', '-M', 'no-aliases', elf],
                         capture_output=True, text=True, check=True).stdout
    bad = []
    for m in re.finditer(r'^\s*([0-9a-f]+):\s+([0-9a-f]+)\s+(\S+)', out, re.M):
        addr, raw, op = m.groups()
        if len(raw) != 8 or op.startswith(('c.', 'amo', 'lr.', 'sc.')) or \
                (op.startswith('f') and not op.startswith('fence')):
            bad.append(f"{addr}: {raw} {op}")
    if bad:
        die("binary contains instructions this RV32IM core cannot execute (wrong library variant?):\n  "
            + "\n  ".join(bad[:8]))


FLOAT_RE = re.compile(r'\b(float|double)\b|#\s*include\s*<(math|complex|tgmath)\.h>'
                      r'|"[^"\n]*%[-+ #0-9.*]*l?[eEfFgGaA][^"\n]*"')
SCANF_RE = re.compile(r'\b[vfs]{0,2}scanf\b')


def float_io(sources, mode):
    """(printf_float, scanf_float): newlib-nano leaves them out unless asked; they are big."""
    if mode is not None:
        return mode, mode
    text = ''.join(open(s, errors='replace').read() for s in sources if s.endswith('.c'))
    f = bool(FLOAT_RE.search(text))
    return f, f and bool(SCANF_RE.search(text))


def compile_c(sources, out_base, extra=(), float_mode=None):
    gcc = find_gcc()
    multi = subprocess.run([gcc, *ARCH, '-print-multi-directory'], capture_output=True, text=True).stdout.strip()
    if multi != 'rv32im/ilp32':
        die(f"compiler would use the '{multi}' libraries, not rv32im/ilp32")
    elf, binf = out_base + '.elf', out_base + '.bin'
    cmd = [gcc, *ARCH, '-O2', '-g', '-std=gnu11', '-Wall', '--param=min-pagesize=0', '-ffunction-sections', '-fdata-sections',
           '--specs=nano.specs', '-nostartfiles', '-T', os.path.join(SDK, 'app.ld'),
           '-I', SDK, '-I', SW, os.path.join(SDK, 'crt0.S'), os.path.join(SDK, 'rvos.c'),
           *sources, *extra, '-Wl,--gc-sections', '-Wl,--no-warn-rwx-segments']
    pf, sf = float_io(sources, float_mode)
    cmd += (['-u', '_printf_float'] if pf else []) + (['-u', '_scanf_float'] if sf else [])
    cmd += ['-lm', '-o', elf]
    r = subprocess.run(cmd)
    if r.returncode:
        die("compilation failed", r.returncode)
    check_instructions(gcc, elf)
    subprocess.run([tool(gcc, 'objcopy'), '-O', 'binary', elf, binf], check=True)
    sz = subprocess.run([tool(gcc, 'size'), elf], capture_output=True, text=True).stdout.split('\n')[1].split()
    text, data, bss = (int(x) for x in sz[:3])
    used = text + 2 * data + bss
    sys.stderr.write(f"rvcc: {os.path.basename(binf)}: image {os.path.getsize(binf)} B "
                     f"(code+rodata {text}, data {data}, bss {bss}); "
                     f"{65536 - used} B left for heap+stack of 65536; float I/O: "
                     f"{'printf+scanf' if sf else 'printf' if pf else 'off (--float to add)'}\n")
    return binf


# ------------------------------------------------------------------ serial
def find_port():
    if os.environ.get('RVOS_PORT'):
        return os.environ['RVOS_PORT']
    try:
        from serial.tools import list_ports
        for p in list_ports.comports():
            if p.vid == 0x10C4 and p.pid == 0xEA60:          # Silicon Labs CP210x (board USB-UART)
                return p.device
    except Exception:
        pass
    return '/dev/ttyUSB0'


class Console:
    def __init__(self):
        import serial
        self.port = find_port()
        try:
            self.ser = serial.Serial(self.port, BAUD, timeout=0, exclusive=True)
        except serial.SerialException as e:
            if 'lock' in str(e).lower() or 'busy' in str(e).lower():
                die(f"{self.port} is in use by another rvterm/rvrun (or picocom/screen); close it first")
            die(f"cannot open {self.port}: {e}")
        self.buf = bytearray()
        self.lock = threading.Lock()
        self.echo = False                  # copy received bytes to stdout
        self.alive = True
        self.t = threading.Thread(target=self._reader, daemon=True)
        self.t.start()

    def _reader(self):
        while self.alive:
            try:
                r, _, _ = select.select([self.ser.fileno()], [], [], 0.05)
                d = self.ser.read(self.ser.in_waiting or 1) if r else b''
            except Exception:
                break
            if d:
                with self.lock:
                    self.buf += d
                    if self.echo:
                        os.write(sys.stdout.fileno(), d)

    def start_echo(self, start):
        """Print what arrived since `start`, then everything that follows (nothing lost or doubled)."""
        with self.lock:
            os.write(sys.stdout.fileno(), bytes(self.buf[start:]))
            self.echo = True

    def note(self, msg):
        """Print a local message without interleaving it with board output."""
        with self.lock:
            os.write(sys.stdout.fileno(), msg.encode())

    def at_prompt(self):
        return self.text(max(0, self.mark() - 2)) == '$ '

    def idle_for(self, quiet, limit):
        """Wait until nothing has arrived for `quiet` seconds (at most `limit`)."""
        end, last, n = time.time() + limit, time.time(), self.mark()
        while time.time() < end:
            time.sleep(0.05)
            if self.mark() != n:
                n, last = self.mark(), time.time()
            elif time.time() - last >= quiet:
                return

    def mark(self):
        with self.lock:
            return len(self.buf)

    def text(self, start=0):
        with self.lock:
            return self.buf[start:].decode('latin-1')

    def wait(self, patterns, start, timeout):
        """Wait until one of the regexes matches after `start`; returns (index, match) or (None, None)."""
        rx = [re.compile(p) for p in patterns]
        end = time.time() + timeout
        while True:                          # always look at least once (timeout 0 = poll)
            t = self.text(start)
            for i, r in enumerate(rx):
                m = r.search(t)
                if m:
                    return i, m
            if time.time() >= end:
                return None, None
            time.sleep(0.01)

    def send(self, data):
        self.ser.write(data if isinstance(data, bytes) else data.encode())
        self.ser.flush()

    def close(self):
        self.alive = False
        self.t.join(timeout=1)
        self.ser.close()


def sync_prompt(con, kill=False):
    """Get a fresh shell prompt: clear any half-typed line, then Enter."""
    if kill:
        con.send(b'\x03')
        time.sleep(0.2)
    m = con.mark()
    con.send(b'\x7f' * 64 + b'\r')
    i, _ = con.wait([r'\$ $'], m, 2.0)
    if i is None:
        die("the rvOS shell is not answering. Is a program running in the foreground? "
            "Try 'rvrun --kill ...' or look with rvterm. If the board was power-cycled, "
            "reprogram it (fpga/vc709/program.tcl).")


def upload(con, name, image, replace=False):
    for attempt in range(2):
        m = con.mark()
        con.send(f"load {name}\r")
        i, _ = con.wait([r'load: ready for', r'still running'], m, 5.0)
        if i == 0:
            break
        if i == 1 and replace and attempt == 0:
            m = con.mark()
            con.send("ps\r")
            con.wait([r'\n\$ $'], m, 3.0)
            for pid, nm in re.findall(r'^\s*(\d+)\s+\w+\s+\d+\s+(\S+)', con.text(m), re.M):
                if nm not in BUILTINS:
                    con.send(f"kill {pid}\r")
                    time.sleep(0.3)
            sync_prompt(con)
            continue
        die("an earlier program is still running on the board; kill it (rvterm, 'ps' and 'kill <pid>') "
            "or use --replace" if i == 1 else "board did not answer 'load'")
    con.send(f"B{len(image):08x}{zlib.crc32(image):08x}")     # binary mode: raw bytes follow
    t0 = time.time()
    for k in range(0, len(image), 1024):
        con.send(image[k:k + 1024])
        if sys.stderr.isatty():
            sys.stderr.write(f"\rrvrun: uploading {name}: {min(k + 1024, len(image)) * 100 // len(image):3d}%")
            sys.stderr.flush()
    i, mm = con.wait([r'load: \S+: (\d+) bytes, crc ([0-9a-f]{8}) OK', r'load: error: (.*)'], m,
                     5 + len(image) * 10 / BAUD * 1.5)
    if sys.stderr.isatty():
        sys.stderr.write("\r" + " " * 40 + "\r")
    if i != 0:
        die(f"upload failed: {mm.group(1).strip() if mm else 'no reply'}")
    sys.stderr.write(f"rvrun: uploaded {name}: {len(image)} bytes in {time.time() - t0:.1f} s, CRC verified\n")
    con.wait([r'\$ $'], m, 2.0)


# ------------------------------------------------------------------ terminal
class RawTerminal:
    def __enter__(self):
        import termios
        import tty
        self.fd = sys.stdin.fileno()
        self.tty = os.isatty(self.fd)
        if self.tty:
            self.old = termios.tcgetattr(self.fd)
            tty.setraw(self.fd)
        return self

    def __exit__(self, *a):
        if self.tty:
            import termios
            termios.tcsetattr(self.fd, termios.TCSADRAIN, self.old)


HOST_CMDS = {'rvrun', 'rvcc', 'rvterm', 'ls', 'cd', 'pwd', 'cat', 'less', 'cp', 'mv', 'rm', 'mkdir',
             'vi', 'vim', 'nano', 'emacs', 'code', 'gcc', 'cc', 'make', 'python', 'python3', 'sudo',
             'clear', 'ssh', 'scp', 'git', 'top', 'htop', 'man'}
EXIT_CMDS = {'exit', 'logout', 'quit'}


def passthrough(con, stop_patterns=(), start=None, shell_help=False):
    """Keyboard -> board, board -> screen. Returns ('detach'|'stop'|'eof', match).
    shell_help (rvterm): at the board's prompt, 'exit'/'logout'/'quit' or Ctrl-D on an empty
    line leave, and server commands typed by habit get an explanation."""
    if start is None:
        start = con.mark()
    con.start_echo(start)
    esc = 0                                  # drop terminal escape sequences (arrow keys etc.)
    stdin_open = True
    line, line_at_prompt, hint = '', False, None
    with RawTerminal() as term:
        shell_help = shell_help and term.tty
        while True:
            if stop_patterns:
                i, m = con.wait(stop_patterns, start, 0)
                if i is not None:
                    return 'stop', m
            if hint and (con.text(hint[1]).endswith('$ ') or time.time() - hint[2] > 1.0):
                con.note(f"\r\n  (rvterm) '{hint[0]}' runs on the server, not in the board's rvOS shell.\r\n"
                         "  Type 'exit' (or press Ctrl-]) to go back to the server, then run it there.\r\n")
                con.send(b'\r')
                hint = None
            r, _, _ = select.select([sys.stdin.fileno()] if stdin_open else [], [], [], 0.05)
            if not r:
                continue
            data = os.read(sys.stdin.fileno(), 256)
            if not data:                     # stdin closed (piped input ended): send end-of-file
                stdin_open = False
                con.send(b'\x04')
                if not stop_patterns:
                    return 'eof', None
                continue
            out = bytearray()
            for b in data:
                if b == 0x1D:                # Ctrl-]
                    return 'detach', None
                if esc == 1:
                    esc = 2 if b in (0x5B, 0x4F) else 0
                    continue
                if esc == 2:
                    if 0x40 <= b <= 0x7E:
                        esc = 0
                    continue
                if b == 0x1B:
                    esc = 1
                    continue
                if not term.tty and b == 0x0A:
                    b = 0x0D
                if shell_help:
                    if b == 0x04 and not line and con.at_prompt():
                        con.send(bytes(out))
                        return 'detach', None    # Ctrl-D on an empty prompt line: leave, like a shell
                    if b in (0x0D, 0x0A):
                        word = (line.split() or [''])[0]
                        if line_at_prompt and word in EXIT_CMDS:
                            con.send(bytes(out) + b'\x7f' * len(line))   # take it back off the board's line
                            return 'detach', None
                        if line_at_prompt and word in HOST_CMDS:
                            hint = (word, con.mark(), time.time())
                        line = ''
                    elif b in (0x7F, 0x08):
                        line = line[:-1]
                    elif 32 <= b < 127:
                        if not line:
                            line_at_prompt = con.at_prompt()
                        line += chr(b)
                out.append(b)
            if term.tty:
                con.send(bytes(out))
            else:                            # piped input: pace it so the board's 64-byte buffer keeps up
                for b in out:
                    con.send(bytes([b]))
                    time.sleep(0.002)


def cmd_term(argv):
    con = Console()
    sys.stderr.write(f"rvterm: you are now in the rvOS shell on the FPGA ({con.port}). Type 'help' for its commands.\r\n"
                     "        Server commands (rvrun, ls, vim, ...) do not exist here: type 'exit' or press Ctrl-]\r\n"
                     "        to go back. Ctrl-C stops a program running on the board.\r\n")
    m = con.mark()
    con.send(b'\r')
    try:
        how, _ = passthrough(con, start=m, shell_help=True)
        if how == 'eof':                     # piped commands: let the replies arrive
            con.idle_for(1.0, 30.0)
    finally:
        con.close()
        sys.stderr.write("\r\nrvterm: back on the server (the board keeps running)\r\n")


def check_files(paths):
    for f in paths:
        if not os.path.isfile(f):
            die(f"{f}: no such file (in {os.getcwd()}).\n"
                f"  Write your program first, e.g. start from an example:\n"
                f"    cp {SDK}/examples/hello.c {os.path.basename(f) if f.endswith('.c') else 'prog.c'}\n"
                f"  or run one directly:  rvrun {SDK}/examples/hello.c")


def cmd_cc(argv):
    srcs, extra, out, fm = [], [], None, None
    i = 0
    while i < len(argv):
        a = argv[i]
        if a in ('--float', '--no-float'):
            fm = a == '--float'
            i += 1
            continue
        if a == '-o':
            out = argv[i + 1]
            i += 2
            continue
        (srcs if a.endswith(('.c', '.S', '.s')) and not a.startswith('-') else extra).append(a)
        i += 1
    if not srcs:
        die("usage: rvcc prog.c [more.c ...] [-o NAME] [gcc flags]")
    check_files(srcs)
    out = out or os.path.splitext(srcs[0])[0]
    out = re.sub(r'\.(bin|elf)$', '', out)
    print(compile_c(srcs, out, extra, fm))


def cmd_run(argv):
    flags = {'--bg': False, '--no-run': False, '--kill': False, '--replace': False,
             '--float': False, '--no-float': False}
    while argv and argv[0] in flags:
        flags[argv.pop(0)] = True
    if not argv:
        die("usage: rvrun [--bg] [--no-run] [--kill] [--replace] [--float|--no-float] prog.c|prog.bin [args...]")
    prog, args = argv[0], argv[1:]
    srcs = [prog]
    while args and args[0].endswith('.c'):   # rvrun main.c util.c -- args
        srcs.append(args.pop(0))
    if args and args[0] == '--':
        args.pop(0)
    check_files(srcs)
    name = re.sub(r'[^A-Za-z0-9_-]', '', os.path.splitext(os.path.basename(prog))[0])[:11] or 'prog'
    tmp = None
    if prog.endswith('.c'):
        tmp = tempfile.mkdtemp(prefix='rvrun-')
        fm = True if flags['--float'] else False if flags['--no-float'] else None
        binf = compile_c(srcs, os.path.join(tmp, name), float_mode=fm)
    elif prog.endswith('.elf'):
        tmp = tempfile.mkdtemp(prefix='rvrun-')
        binf = os.path.join(tmp, name + '.bin')
        subprocess.run([tool(find_gcc(), 'objcopy'), '-O', 'binary', prog, binf], check=True)
    else:
        binf = prog
    image = open(binf, 'rb').read()
    if tmp:
        shutil.rmtree(tmp, ignore_errors=True)
    if not 0 < len(image) <= MAX_IMAGE:
        die(f"image is {len(image)} bytes; the limit is {MAX_IMAGE}")
    argline = ' '.join(args)
    if len(argline) > 50:
        die("arguments too long (the shell line is 63 characters)")

    con = Console()
    status = 0
    try:
        sync_prompt(con, kill=flags['--kill'])
        upload(con, name, image, replace=flags['--replace'])
        if flags['--no-run']:
            sys.stderr.write(f"rvrun: loaded; on the console type 'run [args]' or '{name} [args]'\n")
            return
        m = con.mark()
        con.send(f"run {argline}{' &' if flags['--bg'] else ''}".replace('  ', ' ').strip() + "\r")
        if flags['--bg']:
            i, mm = con.wait([r'\[(\d+)\] run started in background', r'run: .*'], m, 3.0)
            sys.stdout.write(con.text(m))
            sys.stdout.flush()
            status = 0 if i == 0 else 1
            return
        # Echo of the command line, then the program; it is over when the shell prompts again.
        how, mm = passthrough(con, [r'\n\$ $'], m)
        if how == 'detach':
            sys.stderr.write("\r\nrvrun: detached; the program keeps running (rvterm to reattach)\r\n")
            return
        out = con.text(m)
        e = re.search(r'\[pid \d+ exited with (-?\d+)\]', out)
        status = (int(e.group(1)) & 0xFF) if e else 0
    finally:
        con.close()
    sys.exit(status)


def main():
    prog = os.path.basename(sys.argv[0])
    argv = sys.argv[1:]
    cmd = {'rvcc': 'cc', 'rvrun': 'run', 'rvterm': 'term'}.get(prog)
    if not cmd:
        if not argv or argv[0] not in ('cc', 'run', 'term'):
            print(__doc__)
            sys.exit(2)
        cmd, argv = argv[0], argv[1:]
    if argv and argv[0] in ('-h', '--help'):
        print(__doc__)
        return
    {'cc': cmd_cc, 'run': cmd_run, 'term': cmd_term}[cmd](argv)


if __name__ == '__main__':
    main()
