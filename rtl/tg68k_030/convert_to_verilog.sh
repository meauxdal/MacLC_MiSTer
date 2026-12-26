#!/usr/bin/env bash
# Convert the 68030 kernel and cache to Verilog for Verilator:
#   rtl/tg68k_030/convert_to_verilog.sh <output folder>
# Quartus reads the VHDL. Needs ghdl; run it from WSL.
set -eu
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cd "$WORK"
FLAGS="-fsynopsys -fexplicit --workdir=."
for f in TG68K030_Pack TG68K030_ALU TG68K_PMMU_030 TG68K_Cache_030 TG68K030_Kernel; do
	ghdl -a $FLAGS "$SRC/$f.vhd"
done
for m in TG68K030_Kernel TG68K_Cache_030; do
	ghdl synth $FLAGS --latches --out=verilog $m > $m.v
	cp $m.v "$OUT/"
done
