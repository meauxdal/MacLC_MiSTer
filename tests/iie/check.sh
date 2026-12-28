#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -f "$tmp/card.f" "$tmp/sim"; rmdir "$tmp"' EXIT
card=rtl/Apple-IIe-Card
sed -n 's/.*qip_path) \([^]]*\)\].*/rtl\/Apple-IIe-Card\/\1/p' "$card/Apple-IIe-Card.qip" > "$tmp/card.f"
for bench in tb_lc_pds tb_joystick tb_adb_capslock tb_adb_mouse tb_iie_led_overlay tb_y_cable; do
    iverilog -g2012 -s "$bench" -o "$tmp/sim" -f "$tmp/card.f" \
        rtl/maclc_iie_binding.sv rtl/adb_device.sv rtl/iie_led_overlay.sv tests/iie/*/"$bench.sv"
    vvp "$tmp/sim"
done
