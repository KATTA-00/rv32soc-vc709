# Running your own C programs on the FPGA

The RISC-V core on the board runs rvOS. You write C on the machine the board's
USB-UART is plugged into (the "host"), and three commands compile it, send it to
the board and run it there, with your keyboard and screen attached.

```
source env.sh              # from the repo root, once per shell: puts host/bin on PATH

rvrun hello.c world 42     # compile, upload, run; returns when the program exits
rvterm                     # the rvOS shell on the board (like logging in); 'exit' to come back
rvcc  hello.c -o hello     # just compile -> hello.bin / hello.elf
```

There are two shells. On the **host** you edit files and run `rvrun`, `rvcc`,
`ls`, `vim`, ... Inside `rvterm` you are in the **board's** tiny rvOS shell
(`$ `), which only knows `help ps kill uptime sleep echo run` and the built-in
programs; `exit` (or Ctrl-D, or Ctrl-]) takes you back to the host.

From another computer, over SSH, in one step:

```
ssh -t <host> <repo>/host/bin/rvterm
scp prog.c <host>:~ && ssh -t <host> <repo>/host/bin/rvrun prog.c
```

(`-t` is needed for the interactive console. Use the full path, or put the
`source <repo>/env.sh` line at the *top* of `~/.bashrc`: Ubuntu's `.bashrc`
stops early for non-interactive `ssh host command` sessions.)

`rvterm` also takes commands on stdin, for scripts:
`printf 'ps\nuptime\n' | rvterm`.

## Setup (once)

* **Board:** program `fpga/vc709/out/rv32soc_vc709.bit` (build it, or download
  it from the GitHub release) over JTAG: `cd fpga/vc709 && vivado -mode batch
  -source program.tcl [-tclargs <bitfile>]`. JTAG programming is volatile: a
  power cycle loads the board's flash image again.
* **Compiler:** [xPack GNU RISC-V Embedded GCC](https://github.com/xpack-dev-tools/riscv-none-elf-gcc-xpack/releases)
  (tested with 15.2.0-1; it ships newlib-nano with an `rv32im/ilp32` multilib).
  Unpack it and either put its `bin/` on `PATH`, set
  `RVOS_GCC=/path/to/riscv-none-elf-gcc`, or unpack it into `../tools/` next
  to this repository, where `rvcc` looks automatically.
* **Python:** the host tools use the system `/usr/bin/python3` with
  `pyserial` (`sudo apt install python3-serial` or `pip install pyserial`).
* **Serial port:** the CP2103 USB-UART (USB ID `10c4:ea60`) is found
  automatically; set `RVOS_PORT=/dev/ttyUSBn` to override. Your user needs
  access to it (on Ubuntu, membership of the `dialout` group).

## What works

Ordinary C with the standard library (newlib-nano): `printf`/`scanf`,
`fgets`, `malloc`/`free`, `string.h`, `stdlib.h`, `math.h`, `float` and
`double` (done in software: the core has no FPU), `rand`, `time`/`clock`
(time since boot). Programs get `int main(int argc, char **argv)`.

Keyboard input works like a terminal: what you type is echoed, Backspace
edits, Enter ends the line, Ctrl-D at the start of a line is end-of-file.
Ctrl-C kills the running program. Ctrl-] leaves `rvrun`/`rvterm` without
stopping the program.

`rvos.h` adds board-specific calls: `rvos_cycles()`, `rvos_instret()` (for
benchmarking), `rvos_time_us()`, `rvos_sleep_ms()`, `rvos_uptime_ms()`,
`rvos_getc()` (one key, no echo), `rvos_spawn()` (run a built-in program).

Examples are in `examples/`: `hello.c`, `mathdemo.c` (floating point),
`guess.c` (interactive input), `matmul.c` (cycle counts and CPI),
`ticker.c` (runs until Ctrl-C), `isolation.c` (memory protection in action).

## Limits (it is a 128 KiB microcontroller-class system, not a Raspberry Pi)

* **64 KiB** for your program's code, data, heap and stack together. `rvcc`
  prints how much is left. A program that uses floating-point `printf` costs
  ~25 KB of library code; `scanf` with floats another ~15 KB. They are linked
  only when your source mentions `float`/`double`/`math.h`/`%f`
  (`--float` / `--no-float` override).
* `printf` has no `%lld`/`%llu` (newlib-nano). Print 64-bit values as
  `(unsigned long)` or `(double)`.
* One uploaded program at a time. Uploading a new one replaces it; it stays
  until the next upload or a reset, and can be rerun from the console with
  `run [args]` (or its name, unless that is a built-in program's name).
* No files (`fopen` fails), no network, no threads. stdout is the console.
* Arguments are split on spaces; the rvOS shell has no quoting, and a whole
  command line is at most 63 characters.
* Ctrl-] leaves the program running in the *foreground*: the shell stays busy
  until it ends. Reattach with `rvterm` and press Ctrl-C, or use
  `rvrun --kill ...` next time. Start long-running programs with `--bg`.
* Isolation: your program cannot touch the kernel, other tasks or the
  hardware registers; doing so kills it with a message ("store access
  fault ..."). Reading through a NULL pointer does *not* fault (address 0 is
  readable kernel code); writing through it does.
* Upload speed is the UART's: about 10 KB/s (a 35 KB program takes ~3.5 s).
* Only one console session at a time: `rvrun`/`rvterm` refuse to start while
  another one has the port open.

## When something is wrong

* "the rvOS shell is not answering": a program may be running in the
  foreground (`rvrun --kill ...` stops it), or the FPGA was power-cycled and
  lost its configuration: program it again (see Setup).
* "is in use by another rvterm/rvrun": close the other session.
* "an earlier program is still running": it was started with `&`; use
  `rvrun --replace ...`, or `rvterm`, `ps`, `kill <pid>`.

## How it works

`rvcc` builds with GCC for `rv32im`/`ilp32`, links `crt0.S` + `rvos.c` + your
code at 0x10000 with `app.ld`, and refuses the binary if it contains any
instruction this core cannot execute. `rvrun` sends the shell command
`load <name>`, then the image in binary with its length and CRC-32; the kernel
stores it in the program slot (0x10000-0x1FFFF) and checks the CRC. `run`
starts it in user mode with PMP entry 2 granting it that slot
(read/write/execute) and nothing else beyond its own 4 KiB region and the
shared read-only code. See `sw/kernel.c` (`sys_load`, `app_spawn`) and
`tests/check_loader.sh`.
