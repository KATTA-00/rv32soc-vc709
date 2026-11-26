#!/usr/bin/env python3
"""Random RV32IM program generator for differential testing (RTL vs QEMU).

The program initialises x1..x30, runs N random instructions, then stores
x1..x31 and a 256-byte data buffer as a signature. Register choice is biased
toward x1..x6 to create dense RAW hazards (forwarding, load-use), operands
include corner values (0, -1, INT_MIN, INT_MAX), branches and jumps only go
forward so every program terminates. x31 holds the buffer base and is never
written, so every load/store is aligned and inside the buffer.
"""
import random, sys

CORNERS = [0, 1, 2, 0xFFFFFFFF, 0x80000000, 0x7FFFFFFF, 0xFFFFFFFE, 0x80000001, 0x0000FFFF, 0xFFFF0000]
R_ALU = ["add", "sub", "sll", "slt", "sltu", "xor", "srl", "sra", "or", "and"]
I_ALU = ["addi", "slti", "sltiu", "xori", "ori", "andi"]
SHI   = ["slli", "srli", "srai"]
MEXT  = ["mul", "mulh", "mulhsu", "mulhu", "div", "divu", "rem", "remu"]
LOADS = [("lb", 1), ("lbu", 1), ("lh", 2), ("lhu", 2), ("lw", 4)]
STORES = [("sb", 1), ("sh", 2), ("sw", 4)]
BR    = ["beq", "bne", "blt", "bge", "bltu", "bgeu"]

def reg(r):   # biased register pick
    return f"x{r.randint(1, 6) if r.random() < 0.7 else r.randint(1, 30)}"

def rd(r):    # destination: never x31 (buffer base); x0 occasionally
    return "x0" if r.random() < 0.03 else reg(r)

def gen(seed, n):
    r = random.Random(seed)
    body, labels = [], {}
    for i in range(n):
        k = r.random()
        if k < 0.25:   body.append(f"{r.choice(R_ALU)} {rd(r)}, {reg(r)}, {reg(r)}")
        elif k < 0.40: body.append(f"{r.choice(I_ALU)} {rd(r)}, {reg(r)}, {r.randint(-2048, 2047)}")
        elif k < 0.45: body.append(f"{r.choice(SHI)} {rd(r)}, {reg(r)}, {r.randint(0, 31)}")
        elif k < 0.62: body.append(f"{r.choice(MEXT)} {rd(r)}, {reg(r)}, {reg(r)}")
        elif k < 0.72:
            op, sz = r.choice(LOADS); body.append(f"{op} {rd(r)}, {r.randrange(0, 256, sz)}(x31)")
        elif k < 0.80:
            op, sz = r.choice(STORES); body.append(f"{op} {reg(r)}, {r.randrange(0, 256, sz)}(x31)")
        elif k < 0.88:
            t = min(i + r.randint(1, 4), n); labels[t] = True
            body.append(f"{r.choice(BR)} {reg(r)}, {reg(r)}, L{t}")
        elif k < 0.91:
            t = min(i + r.randint(1, 4), n); labels[t] = True
            body.append(f"jal {rd(r)}, L{t}")
        elif k < 0.93:
            t = min(i + r.randint(1, 4), n); labels[t] = True
            tmp = reg(r)       # la tmp, L; jalr rd, 0(tmp)
            body.append(f"la {tmp}, L{t}\n    jalr {rd(r)}, 0({tmp})")
        elif k < 0.95: body.append(f"lui {rd(r)}, {r.randint(0, 0xFFFFF)}")
        elif k < 0.97: body.append(f"auipc {rd(r)}, {r.randint(0, 0xFFFFF)}")
        else:          body.append(f"li {reg(r)}, {r.choice(CORNERS)}")
    out = ["    .section .text.main, \"ax\"", "    .globl _start", "_start:",
           "    la x31, buffer"]
    for x in range(1, 31):
        v = r.choice(CORNERS) if r.random() < 0.3 else r.getrandbits(32)
        out.append(f"    li x{x}, {v}")
    for i, ins in enumerate(body):
        if i in labels: out.append(f"L{i}:")
        out.append(f"    {ins}")
    out.append(f"L{n}:")
    out.append("    la x31, sig")                    # x31 (buffer base) itself is constant
    for x in range(1, 31):
        out.append(f"    sw x{x}, {4 * x}(x31)")
    out.append("    j finish")
    out.append("    .section .data.buf, \"aw\"\n    .p2align 2\nbuffer:")
    for _ in range(64):
        out.append(f"    .word {r.getrandbits(32)}")
    return "\n".join(out) + "\n"

def gen_corners():
    """Every M-extension op on every pair of corner operands (800 ops). Each
    result is folded into x10 with rotate-xor (no M ops in the hash) and the
    last 64 results are also stored, so any wrong result changes the signature."""
    out = ["    .section .text.main, \"ax\"", "    .globl _start", "_start:",
           "    la x31, buffer", "    li x10, 0x12345678"]
    n = 0
    for op in MEXT:
        for a in CORNERS:
            for b in CORNERS:
                out += [f"    li x1, {a}", f"    li x2, {b}", f"    {op} x3, x1, x2",
                        "    slli x4, x10, 5", "    srli x5, x10, 27", "    or x10, x4, x5",
                        "    xor x10, x10, x3", f"    sw x3, {4 * (n % 64)}(x31)"]
                n += 1
    out.append("    la x31, sig")
    for x in range(1, 31):
        out.append(f"    sw x{x}, {4 * x}(x31)")
    out.append("    j finish")
    out.append("    .section .data.buf, \"aw\"\n    .p2align 2\nbuffer:\n    .zero 256")
    return "\n".join(out) + "\n"

if __name__ == "__main__":
    if sys.argv[1] == "corners":
        sys.stdout.write(gen_corners())
    else:
        sys.stdout.write(gen(int(sys.argv[1]), int(sys.argv[2])))
