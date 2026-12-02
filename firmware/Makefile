# Firmware of the serv processor.
#
#   applications/  the two applications (sEMG, IEEG): main.c and constants.h
#                  (IEEG/irq_entry_reference.c is the interrupt routine in C, for reading only: not compiled)
#   common/        shared code (startup, timer, registers, linker script) and, in
#                  common/bootloader/, the source of the bootloader in ROM (not compiled here)
#   scripts/       conversion of the binary into the formats read by the testbench
#   build/         build results (not tracked by git)
#
# Usage:  make compile app=sEMG      or      make compile app=IEEG
# It produces build/exe.elf, build/exe.hex and build/exe_ROM.txt (one byte per line: it is
# the image that the testbench loads into the chip).
# The simulations of the main Makefile call it by themselves with the selected application.

TOOLCHAIN_PREFIX = riscv32-unknown-elf-
APPS  = sEMG IEEG
BUILD = build

APPDIR = applications/$(app)

CFLAGS = -march=rv32i_zicsr -mabi=ilp32 -O3 -Icommon -I$(APPDIR)

.PHONY: all compile clean

all:
	@echo "Usage: make compile app=<$(APPS)>"

# Always recompiles: when the application changes the old object files are not valid.
compile:
	@if [ -z "$(app)" ] || [ ! -f "$(APPDIR)/main.c" ]; then \
		echo "Usage: make compile app=<application>   (available: $(APPS))"; \
		exit 1; \
	fi
	mkdir -p $(BUILD)
	$(TOOLCHAIN_PREFIX)gcc $(CFLAGS) -c $(APPDIR)/main.c    -o $(BUILD)/main.o
	$(TOOLCHAIN_PREFIX)gcc $(CFLAGS) -c common/startup.c   -o $(BUILD)/startup.o
	$(TOOLCHAIN_PREFIX)gcc $(CFLAGS) -c common/timer.c     -o $(BUILD)/timer.o
	$(TOOLCHAIN_PREFIX)gcc -nostartfiles -march=rv32i_zicsr -mabi=ilp32 \
	    $(BUILD)/main.o $(BUILD)/startup.o $(BUILD)/timer.o -o $(BUILD)/exe.elf -T common/linker.lds
	$(TOOLCHAIN_PREFIX)objcopy -O binary $(BUILD)/exe.elf $(BUILD)/exe.bin
	python3 scripts/makehex.py $(BUILD)/exe.bin > $(BUILD)/exe.hex
	python3 scripts/formatta_exa_for_ROM.py $(BUILD)/exe.hex $(BUILD)/exe_ROM.txt
	rm -f $(BUILD)/*.o $(BUILD)/exe.bin

clean:
	rm -rf $(BUILD)
