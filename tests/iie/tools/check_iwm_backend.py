#!/usr/bin/env python3
"""Check the IIe card 5.25 drive backend: WOZ mount, reads, stepping, holdover, write and write-back."""
import json
import subprocess
import sys

from prepare_runtime import ROOT, WORK, CARD_RTL, card_sources, sha
from check_runtime import linux
import woz_media

SOURCES = [p for p in card_sources() if p.name == 'card_iwm_backend.sv' or p.parent == CARD_RTL / 'woz']
BENCH = ROOT / 'tools/tb_iwm_backend.sv'
SALT = 100


def main():
    # --drive2 runs the sequence on drive 2 and then reads drive 1 back.
    drive2 = '--drive2' in sys.argv
    # --short=N makes the SD model answer at most N blocks per read request.
    short = next((int(a.split('=', 1)[1]) for a in sys.argv if a.startswith('--short=')), 0)
    # --woz1 uses a WOZ 1.0 image, whose tracks straddle block boundaries.
    woz1 = '--woz1' in sys.argv
    assert not (woz1 and drive2)
    track_blocks = 14 if woz1 else 13
    WORK.mkdir(parents=True, exist_ok=True)
    image = woz_media.build_woz1() if woz1 else woz_media.build_woz()
    hex_path = WORK / 'iwm-backend.hex'
    hex_path.write_text('\n'.join(f'{b:02x}' for b in image) + '\n', encoding='ascii')
    # CPU cycles at 1.0205 MHz to 32.5 MHz clocks.
    write_path = WORK / 'iwm-backend-write.txt'
    write_path.write_text(''.join(f'{b:02x} {round(c * 32.5 / 1.0205)}\n'
                                  for b, c in woz_media.write_schedule(2, SALT)), encoding='ascii')
    binary = WORK / 'tb_iwm_backend.vvp'
    out = WORK / 'iwm-backend-capture.txt'
    final = WORK / 'iwm-backend-final.hex'
    subprocess.run(['iverilog', '-g2012', '-s', 'tb_iwm_backend', '-o', linux(binary), linux(BENCH),
                    *map(linux, SOURCES)], check=True)
    result = subprocess.run(['vvp', '-n', linux(binary), f'+image={linux(hex_path)}', f'+out={linux(out)}',
                             f'+write={linux(write_path)}', f'+final={linux(final)}', *(['+drive2'] if drive2 else []),
                             *([f'+short={short}'] if short else [])], capture_output=True, text=True, timeout=7200)
    if result.returncode or 'DONE' not in result.stdout:
        print(result.stdout[-4000:], result.stderr[-2000:])
        raise SystemExit('FAIL simulation')

    streams, current, summary, other, requests = {}, None, '', '', ''
    for line in out.read_text(encoding='ascii').split('\n'):
        if line.startswith('BLOCKS'):
            summary = line
        elif line.startswith('REQUESTS'):
            requests = line
        elif line.startswith('OTHER'):
            other = line
        elif line[:1] in ('T', 'W', 'O'):
            current = line
            streams[current] = bytearray()
        elif line:
            streams[current].append(int(line, 16))
    record = {'summary': summary, 'tracks': {}}
    for name, stream in streams.items():
        track = int(name[1:])
        salt = SALT if name[0] == 'W' else 0
        found = woz_media.sectors(bytes(stream))
        wrong_track = sorted({t for t, _ in found} - {track})
        sectors = sorted(s for t, s in found if t == track)
        bad = [s for s in sectors if found[(track, s)] != woz_media.sector_data(track + salt, s)]
        record['tracks'][name] = {'nibbles': len(stream), 'sectors': sectors, 'bad': bad,
                                  'other_tracks': wrong_track}
        print(f'{name}: {len(sectors)} sectors decoded, bad={bad}, other tracks={wrong_track}')
        if len(sectors) != 16 or bad or wrong_track:
            raise SystemExit(f'FAIL {name}')
    print(summary)
    fields = summary.split()
    written, reloaded = int(fields[2]), int(fields[-1])
    # A remount scans 3 header blocks, or 1 in a WOZ 1.0 image, then the track.
    if written != track_blocks or reloaded < track_blocks + (1 if woz1 else 3):
        raise SystemExit('FAIL write-back or reload block counts')
    # A 5.25 WOZ track is 13 blocks, or 14 in a WOZ 1.0 image; it should arrive in one request, or in
    # pieces of the --short size when the SD model answers short.
    print(requests)
    record['requests'] = requests
    max_blocks = int(requests.split()[3])
    if max_blocks != (min(short, track_blocks) if short else track_blocks):
        raise SystemExit('FAIL multi-block track reads')
    if woz1:
        # Track 2 was written. Its bitstream is the only part that may change.
        lines = final.read_text(encoding='ascii').splitlines()
        after = bytes(int(v, 16) if 'x' not in v else 0
                      for line in lines if line[:1] not in ('/', '@') for v in line.split())
        start = woz_media.WOZ1_TRKS + 2 * woz_media.WOZ1_TRACK
        stray = [i for i, b in enumerate(image) if after[i] != b and
                 not start <= i < start + woz_media.WOZ1_BITSTREAM]
        print(f'bytes changed outside track 2: {len(stray)}')
        if stray:
            raise SystemExit(f'FAIL write-back damaged the image from offset {stray[0]}')
    if drive2:
        print(other)
        record['other'] = other
        if 'O0' not in streams or other.split()[2] != '0':
            raise SystemExit('FAIL drive 1 readback or drive 1 writes')
    record['sha256'] = {str(p): sha(p) for p in [*SOURCES, BENCH, ROOT / 'tools/woz_media.py']}
    name = ('iwm-backend-drive2' if drive2 else 'iwm-backend') + (f'-short{short}' if short else '') + ('-woz1' if woz1 else '') + '.json'
    (WORK / name).write_text(json.dumps(record, indent=2) + '\n', encoding='ascii')
    if drive2:
        print('PASS IWM backend drive 2: same sequence on drive 2 with both drives mounted; drive 1 '
              'wrote nothing, its head stayed on track 0 and it still reads track 0')
    else:
        print('PASS IWM backend: WOZ mount, 16 sectors on tracks 0 and 2, stepping, holdover, track write, '
              'write-back and reload from the image')


if __name__ == '__main__':
    main()
