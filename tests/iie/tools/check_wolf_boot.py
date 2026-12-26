#!/usr/bin/env python3
"""Boot Castle Wolfenstein (4am crack).dsk through DOS to the first @INIT fetch."""
import argparse
from pathlib import Path
import subprocess
import sys

from iie_sim import WORK
from prepare_runtime import sha


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('disk', type=Path)
    parser.add_argument('--load', help='resume an earlier boot checkpoint')
    args = parser.parse_args()
    if sha(args.disk) != '55d1c8c3bb9606c46b4f068701cf333be58384903d7103bcf343da8d56f074ae':
        parser.error('expected the original 4am crack, not the 061984 variant')
    runner = Path(__file__).with_name('iie_sim.py')
    subprocess.run([sys.executable, runner, args.disk, '--ms', '12000', '--break-pc', '0880',
                    '--save', 'wolfentry', *(['--load', args.load] if args.load else [])], check=True)

    # This disk's @INIT track/sector list starts at T11 S10.
    image = args.disk.read_bytes()
    sectors = image[0xba0c:0xbb00]
    program = bytearray()
    for track, sector in zip(sectors[::2], sectors[1::2]):
        if not track:
            break
        offset = (16 * track + sector) * 256
        program.extend(image[offset:offset + 256])
    size = int.from_bytes(program[2:4], 'little')
    memory = (WORK / 'ram.out').read_bytes()
    trace = (WORK / 'history.txt').read_text().splitlines()
    if not trace or trace[-1].split()[1:3] != ['0880', '20']:
        raise SystemExit('FAIL: did not fetch @INIT at $0880')
    if memory[0x880:0x880 + size] != program[4:4 + size]:
        raise SystemExit('FAIL: @INIT differs from the disk')
    print(f'PASS: DOS loaded {size} bytes of @INIT and fetched its first instruction')


if __name__ == '__main__':
    main()
