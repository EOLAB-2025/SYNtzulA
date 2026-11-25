# Firmware del processore serv.
#
#   applications/  le due applicazioni (sEMG, IEEG): main.c e constants.h
#   common/        codice comune (avvio, timer, registri, linker script) e, in
#                  common/bootloader/, il sorgente del bootloader in ROM (non compilato qui)
#   scripts/       conversione del binario nei formati letti dal testbench
#   build/         risultati della compilazione (non tracciati da git)
#
# Uso:  make compile app=sEMG      oppure      make compile app=IEEG
# Produce build/exe.elf, build/exe.hex e build/exe_ROM.txt (un byte per riga: e'
# l'immagine che il testbench carica nel chip).
# Le simulazioni del Makefile principale lo chiamano da sole con l'applicazione scelta.

TOOLCHAIN_PREFIX = riscv32-unknown-elf-
APPS  = sEMG IEEG
BUILD = build

APPDIR = applications/$(app)

CFLAGS = -march=rv32i_zicsr -mabi=ilp32 -O3 -Icommon -I$(APPDIR)

.PHONY: all compile clean

all:
	@echo "Uso: make compile app=<$(APPS)>"

# Ricompila sempre: cambiando applicazione i file oggetto vecchi non sono validi.
compile:
	@if [ -z "$(app)" ] || [ ! -f "$(APPDIR)/main.c" ]; then \
		echo "Uso: make compile app=<applicazione>   (disponibili: $(APPS))"; \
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
