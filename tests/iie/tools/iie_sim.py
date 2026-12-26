#!/usr/bin/env python3
"""Build and run the standalone card in WSL. See --help for examples."""
import argparse
import hashlib
import re
import struct
import zlib
from pathlib import Path
import subprocess

from check_disk_boot import boot_memory
from prepare_runtime import CARD_QIP, ROOT, card_sources, sha
from woz_media import build_woz

WORK = ROOT / 'tmp/sim'
OBJ = WORK / 'obj'


def runtime_memory():
    memory = boot_memory()
    decoded = ROOT / 'local/experiments/firmware-memory/decoded'
    # Install the Startup interrupt receiver and vectors, retaining the slot 6 reset entry.
    for resource, offset, size in ((2607, 0x5000, 102), (2611, 0x7ffa, 6)):
        data = (decoded / f'Monx_{resource}.decoded.bin').read_bytes()
        if len(data) != size + 6 or struct.unpack_from('<HH', data, 2) != (offset, size):
            raise ValueError(f'unexpected Monx {resource} layout')
        memory[0x20000 + offset:0x20000 + offset + size] = data[6:]
    memory[0x27ffc:0x27ffe] = memory[0x23ffc:0x23ffe]
    return memory


def convert(image):
    if len(image) != 143360:
        raise ValueError('expected a 140 KiB DOS-order disk')
    file_sector = (0, 7, 14, 6, 13, 5, 12, 4, 11, 3, 10, 2, 9, 1, 8, 15)

    def sector(track, number):
        start = (16 * track + file_sector[number]) * 256
        return image[start:start + 256]

    return build_woz(sectors=sector)


def disk_image(path):
    image = path.read_bytes()
    if path.suffix.lower() != '.woz':
        return convert(image)
    # The simulated SD device holds 458 blocks. Ignore only trailing metadata.
    size = 234496
    if image[:8] != b'WOZ2\xff\x0a\x0d\x0a' or image[12:16] != b'INFO' or image[21:22] != b'\x01':
        raise ValueError('expected a 5.25-inch WOZ2 disk')
    crc = int.from_bytes(image[8:12], 'little')
    if crc and crc != zlib.crc32(image[12:]):
        raise ValueError('WOZ checksum mismatch')
    offset = 12
    tracks_end = None
    while offset < len(image):
        tag = image[offset:offset + 4]
        end = offset + 8 + int.from_bytes(image[offset + 4:offset + 8], 'little')
        if end > len(image) or (end > size and (tag != b'META' or offset < size)):
            raise ValueError('truncated WOZ or image exceeds simulator capacity')
        if tag == b'TRKS':
            tracks_end = end
        offset = end
    if tracks_end != size:
        raise ValueError('expected a WOZ2 track area ending at byte 234496')
    return image[:size]


def hires(memory, page):
    """Monochrome main RAM HGR page for debugging, independent of video mode."""
    def chunk(tag, data):
        return struct.pack('>I', len(data)) + tag + data + struct.pack('>I', zlib.crc32(tag + data))

    pixels = bytearray()
    for y in range(192):
        offset = page + (y % 8) * 1024 + (y // 8 % 8) * 128 + (y // 64) * 40
        pixels.append(0)
        for b in memory[offset:offset + 40]:
            pixels.extend(255 * ((b >> bit) & 1) for bit in range(7))
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', 280, 192, 8, 0, 0, 0, 0)) +
            chunk(b'IDAT', zlib.compress(pixels)) + chunk(b'IEND', b''))


def main():
    parser = argparse.ArgumentParser(description=__doc__, epilog=
        'Example: python3 tests/iie/tools/iie_sim.py tests/iie/tmp/sim/wolf.dsk --ms 3000')
    parser.add_argument('disk', type=Path, help='140 KiB DOS-order .dsk/.do or 458-block WOZ2')
    parser.add_argument('--session', help='isolate build, saves and output in tmp/sim-<name>')
    parser.add_argument('--ms', type=int, default=1000, help='simulated milliseconds')
    parser.add_argument('--writable', action='store_true', help='volatile track writes only')
    parser.add_argument('--keys', default='', help='timed ASCII hex keys, e.g. 1500:4e,2000:0d')
    parser.add_argument('--save', help='checkpoint name')
    parser.add_argument('--load', help='restore checkpoint; times relative to resume')
    parser.add_argument('--break-pc', help='stop on hex instruction address')
    parser.add_argument('--gui', action='store_true', help='open the live display and controls')
    args = parser.parse_args()
    if args.gui and (args.keys or args.save):
        parser.error('use the window to send keys and save checkpoints in GUI mode')
    if args.ms <= 0 or args.disk.suffix.lower() not in ('.dsk', '.do', '.woz'):
        parser.error('provide a DSK, DO or WOZ disk and positive duration')
    if args.break_pc and not re.fullmatch('[0-9A-Fa-f]{1,4}', args.break_pc):
        parser.error('expected hexadecimal PC, e.g. 3700')
    last = 0
    for key in args.keys.split(',') if args.keys else []:
        if not re.fullmatch('[0-9]+:[0-7]?[0-9a-fA-F]', key):
            parser.error('expected time:ASCII keys, e.g. 0:0e,100:4b')
        when = int(key.split(':')[0])
        if not last <= when < args.ms:
            parser.error('key times must be ordered and within the run')
        last = when
    if args.session is not None and not re.fullmatch('[A-Za-z0-9_-]+', args.session):
        parser.error('use letters, numbers, underscores or hyphens for session names')
    work = WORK.with_name(f'sim-{args.session}') if args.session else WORK
    obj = work / 'obj'
    try:
        image = disk_image(args.disk)
    except ValueError as exc:
        parser.error(str(exc))
    work.mkdir(parents=True, exist_ok=True)
    (work / 'ram.bin').write_bytes(runtime_memory())
    (work / 'disk.bin').write_bytes(image)
    print(f'{args.disk} sha256={sha(args.disk)} output={work}', flush=True)
    cpp = ROOT / 'tools/iie_sim.cpp'
    sources = [ROOT / 'tools/iie_sim.sv', *card_sources()]
    binary = obj / 'Viie_sim'
    if not binary.exists() or any(p.stat().st_mtime > binary.stat().st_mtime
                                  for p in [*sources, cpp, CARD_QIP]):
        with (work / 'build.log').open('w') as log:
            subprocess.run(['verilator', '--cc', '--savable', '-Wno-fatal', '--top-module',
                            'iie_sim', '--Mdir', obj, *sources, '--exe', cpp, '--build', '-j', '6',
                            '-MAKEFLAGS', 'OPT_FAST=-O3'],
                           stdout=log, stderr=subprocess.STDOUT, check=True)
    identity = hashlib.sha256(''.join(sha(p) for p in
                              (binary, work / 'ram.bin', work / 'disk.bin')).encode()).hexdigest()[:16]

    suffix = f'-{identity}-{int(args.writable)}.state'

    def state(name):
        if not name:
            return ''
        if not re.fullmatch(r'[A-Za-z0-9_-]+', name):
            parser.error('use letters, numbers, underscores or hyphens for checkpoint names')
        return name + suffix

    if args.load and not (work / state(args.load)).exists():
        parser.error('no matching checkpoint for this build, disk, firmware and write mode')
    if args.gui:
        from iie_window import show
        show(binary, work, args, suffix)
        return
    subprocess.run([binary, str(args.ms), str(int(args.writable)), args.keys,
                    state(args.load), state(args.save), args.break_pc or '-1'], cwd=work, check=True)
    memory = (work / 'ram.out').read_bytes()
    for page in (1, 2):
        (work / f'hgr{page}.png').write_bytes(hires(memory, page * 8192))


if __name__ == '__main__':
    main()
