#!/usr/bin/env bash
# Run from WSL with the LC II checkout beside MacLC_MiSTer.
set -eu
cd "$(dirname "$0")"
host=../../../../MacLCII_MiSTer/rtl
mkdir -p ../tmp
iverilog -g2012 -s tb_lcii_iie -o ../tmp/lcii_iie.vvp tb_lcii_iie.sv \
    "$host/lcii_iie_binding.sv" "$host"/Apple-IIe-Card/rtl/*.sv
vvp -n ../tmp/lcii_iie.vvp
