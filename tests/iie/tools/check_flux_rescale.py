#!/usr/bin/env python3
"""Check that flux_drive keeps the spindle angle across track loads."""
from check_runtime import linux, run
from prepare_runtime import CARD_RTL, ROOT, WORK


def main():
    WORK.mkdir(parents=True, exist_ok=True)
    binary = WORK / 'tb_flux_rescale.vvp'
    run(['iverilog', '-g2012', '-s', 'tb_flux_rescale', '-o', linux(binary),
         linux(ROOT / 'tools/tb_flux_rescale.sv'),
         linux(CARD_RTL / 'woz/flux_drive.v'), linux(CARD_RTL / 'woz/woz_cell525.sv')])
    if 'PASS flux rescale' not in run(['vvp', '-n', linux(binary)]):
        raise SystemExit('FAIL flux rescale')


if __name__ == '__main__':
    main()
