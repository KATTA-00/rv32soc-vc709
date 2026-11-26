# rvOS firmware, built with clang/lld (LLVM 18). No GNU RISC-V toolchain needed.
CC      := clang
OBJCOPY := llvm-objcopy
ARCH    := --target=riscv32-unknown-elf -march=rv32im_zicsr_zifencei -mabi=ilp32
CFLAGS  := $(ARCH) -mcmodel=medlow -mno-relax -msmall-data-limit=0 -O2 -g \
           -ffreestanding -fno-builtin -fno-pic -fno-asynchronous-unwind-tables \
           -fno-unwind-tables -fno-common -Wall -Wextra -Werror
# Output directory and extra flags; must precede LDFLAGS, which expands $(B) immediately.
B     ?= build
EXTRA ?=
LDFLAGS := $(ARCH) -nostdlib -static -fuse-ld=lld -Wl,-T,link.ld -Wl,--gc-sections -Wl,-Map,$(B)/kernel.map

OBJS := $(B)/start.o $(B)/trap.o $(B)/kernel.o $(B)/lib.o $(B)/user.o

all: $(B)/kernel.hex

$(B)/%.o: %.c hw.h sys.h lib.h | $(B)
	$(CC) $(CFLAGS) $(EXTRA) -ffunction-sections -c $< -o $@
$(B)/%.o: %.S | $(B)
	$(CC) $(CFLAGS) $(EXTRA) -c $< -o $@

$(B)/kernel.elf: $(OBJS) link.ld
	$(CC) $(LDFLAGS) $(OBJS) -o $@

$(B)/kernel.hex: $(B)/kernel.elf
	$(OBJCOPY) -O binary $< $(B)/kernel.bin
	python3 ../tools/elf2hex.py $(B)/kernel.bin $@
	@llvm-size $<

$(B):
	mkdir -p $(B)

clean:
	rm -rf build build-*
