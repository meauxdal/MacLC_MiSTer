#!/usr/bin/env python3
"""Run the IIe card on the LC II's 68030. Needs Verilator, so run it in WSL.

check_card_030.py [LC II ROM]
"""
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[3]
rom_path = Path(sys.argv[1]) if len(sys.argv) > 1 else root.parent / 'MacLCII_MiSTer/releases/boot0.rom'
rom = rom_path.read_bytes()
PROBE = 0x4BF08
if rom[:4].hex() != '35c28f5f' or rom[PROBE:PROBE + 6].hex() != '48e7e03c7001':
    sys.exit(f'{rom_path} is not the LC II ROM')

image = bytearray(len(rom))
image[PROBE:PROBE + 0x5E] = rom[PROBE:PROBE + 0x5E]
image[0:8] = struct.pack('>II', 0x2000, 0xA00800)
image[0x500:0x506] = bytes.fromhex('54af00024e73')      # A-line trap: skip it
image[0x600:0x602] = image[0x700:0x702] = bytes.fromhex('60fe')

code, labels, branches = bytearray(), {}, []


def emit(text):
    code.extend(bytes.fromhex(text.replace(' ', '')))


def label(name):
    labels[name] = len(code)


def branch(opcode, name):                               # Bcc.W, BSR.W, DBcc
    emit(opcode)
    branches.append((len(code), name))
    emit('0000')


def step(number):
    emit(f'31fc {number:04x} 2000')                     # move.w #n,$2000.w


emit('21fc 00a00500 0028')                              # A-line vector
emit('203c 00003111 4e7b 0002')                         # both caches on
for pad in range(8):                                    # vary the alignment
    step(0x100 + pad)
    emit('4e71' * pad + f'4eb9 {0xA00000 + PROBE:08x}')
    branch('6600', 'fail')

step(0x200)                                             # declaration ROM
emit('41f9 feffff50 43f8 3000 303c 00af 12d8 51c8 fffc')
emit('41f9 feffff50 43f8 3100 303c 002b 22d8 51c8 fffc')
emit('41f9 ff000000 43f8 32b0 303c 00af 1320 51c8 fffc')

for n, window in enumerate((0xFE000000, 0x00E00000, 0xFEE00000)):
    emit(f'267c {window:08x}')                          # movea.l #window,a3
    for call in ('fill', 'check'):
        for bank in (0, 8):
            step(0x300 + n * 0x10 + (call == 'check') * 2 + bank // 8)
            emit(f'7e{bank:02x} 3c3c {0x1234 + n * 0x2222 + bank * 0x111:04x}')
            branch('6100', call)
step(0x380)                                             # BFINS keeps to one byte
emit('177c 0008 000d 377c 1234 001c 7002 efeb 0182 000d 0c2b 000a 000d')
branch('6600', 'fail')
emit('0c6b 1234 001c')                                  # index not touched
branch('6600', 'fail')
emit('422b 000d 4ef9 00a00600')

label('fail')
emit('31c1 2002 31c2 2004 4ef9 00a00700')


def start(count):                                       # bank, index 0, seed
    emit(f'1747 000d 377c 0000 001c 3206 303c {count - 1:04x}')


def loop(name, body, mismatch=True):
    label(name)
    emit(body)
    if mismatch:
        branch('6600', 'fail')
    emit('0641 1357')                                   # addi.w #$1357,d1
    branch('51c8', name)


label('fill')
start(256)
loop('fill words', '3741 0010', False)
emit('4e75')
label('check')
start(256)
loop('words', '342b 0010 b441')
emit('0c6b 0100 001c')                                  # index advanced 256
branch('6600', 'fail')
start(256)
loop('high bytes', '142b 0010 3601 e04b b403')
start(256)
loop('low bytes', '142b 0011 b401')
emit('4e75')
for at, name in branches:
    code[at:at + 2] = struct.pack('>h', labels[name] - at)
image[0x800:0x800 + len(code)] = code

# Apple's own code against the card: Startup's self-test (Conf 1000, its memory
# fills shortened) and its scan for SmartPort drives (ODEV $1200 at $E3C),
# which loads and starts a small 65C02 program (ASM2 $1200).
startup = Path('experiments/startup-protocol/app221/IIe Startup.rsrc')
private = root / 'tests/iie/local' / startup
if not private.is_file():
    private = root.parents[1] / 'Artifacts/MacLC_MiSTer/iie-local' / startup
fork = private.read_bytes()


def resource(kind, number):
    data, table = struct.unpack('>II', fork[:8])
    types = table + struct.unpack('>H', fork[table + 24:table + 26])[0]
    for i in range(struct.unpack('>H', fork[types:types + 2])[0] + 1):
        name, count, refs = struct.unpack('>4sHH', fork[types + 2 + 8 * i:types + 10 + 8 * i])
        for ref in range(types + refs, types + refs + 12 * (count + 1), 12):
            if name == kind and struct.unpack('>H', fork[ref:ref + 2])[0] == number:
                start = data + (struct.unpack('>I', fork[ref + 4:ref + 8])[0] & 0xFFFFFF)
                return fork[start + 4:start + 4 + struct.unpack('>I', fork[start:start + 4])[0]]
    sys.exit(f'{kind} {number} is missing from {private}')


code.clear()
labels.clear()
branches.clear()
apple = bytearray(image)
handles = [resource(b'Conf', n) for n in range(1001, 1005)] + [resource(b'ASM2', 0x1200)]
for n, data in enumerate(handles):
    where = 0x20000 + n * 0x1000
    apple[where:where + len(data)] = data
    apple[0x720 + 4 * n:0x724 + 4 * n] = struct.pack('>I', 0xA00000 + where)
conf = resource(b'Conf', 1000).replace(bytes.fromhex('223c00007fff'), bytes.fromhex('223c0000003f'))
apple[0x10000:0x10000 + len(conf)] = conf
odev = resource(b'ODEV', 0x1200)
apple[0x18000:0x18000 + len(odev)] = odev

# A-line traps: GetResource, GetHandleSize (ASM2's) and ReleaseResource.
emit('48e78080 206f000a 3010 54af000a 0c40a9a0')
branch('6700', 'get')
emit('0c40a025')
branch('6700', 'size')
emit('0c40a9a3')
branch('6700', 'free')
emit('4cdf0101 4e73')
label('size')
emit(f'4cdf0101 203c {len(handles[4]):08x} 4e73')
label('get')
emit('302f0010 0c401200 6604 303c03ed 044003e9 e548 41f900a00720 d0c0 2f480016')
emit('2f6f000c0012 2f6f0008000e 4cdf0101 5c8f 4e73')
label('free')
emit('2f6f000c0010 2f6f0008000c 4cdf0101 588f 4e73')
for at, name in branches:
    code[at:at + 2] = struct.pack('>h', labels[name] - at)
apple[0x500:0x500 + len(code)] = code


def apple_program(body):
    code.clear()
    labels.clear()
    branches.clear()
    emit('21fc 00a00500 0028 203c 00003111 4e7b 0002')
    body()
    emit('4ef9 00a00600')
    label('fail')
    emit('31c1 2002 31c2 2004 4ef9 00a00700')
    for at, name in branches:
        code[at:at + 2] = struct.pack('>h', labels[name] - at)
    program = bytearray(apple)
    program[0x800:0x800 + len(code)] = code
    return program


def self_test(window, number):
    step(number)
    emit(f'4267 2f3c {window:08x} 4eb9 00a10000 321f')
    branch('6600', 'fail')


def self_tests():
    for n, window in enumerate((0x00E00000, 0xFE000000, 0x00E00000)):
        self_test(window, 0x400 + n)


def drive_scan():
    self_test(0x00E00000, 0x500)
    step(0x501)
    emit('287c 00e00000 4eb9 00a18e3c 3200')          # number of drives in D0
    branch('6600', 'fail')
    self_test(0x00E00000, 0x502)                      # and it can start again


rtl = root / 'rtl'
cpu = [rtl / f'cpu/mc68030/mc68030_{n}.sv' for n in
       ('pkg', 'ucode_rom', 'pipe_au', 'regfile', 'eu', 'pmmu', 'cache_biu', 'top')]
card = sorted((rtl / 'Apple-IIe-Card/rtl').glob('*.sv')) + sorted((rtl / 'Apple-IIe-Card/rtl/woz').glob('*.*v'))
sources = cpu + [rtl / 'cpu/mc68030_lcii.sv', rtl / 'iie_declrom.sv', rtl / 'maclc_iie_binding.sv'] + card
with tempfile.TemporaryDirectory() as work:
    subprocess.run(['verilator', '--binary', '--timing', '-j', '0', '-O3', '-CFLAGS', '-O1', '-Wno-fatal', '-Wno-lint',
                    '-Wno-style', '-Wno-TIMESCALEMOD', '-Wno-MULTIDRIVEN', '-Wno-UNOPTFLAT', '--top-module', 'tb_card_030',
                    '--Mdir', work + '/obj', *map(str, sources), str(Path(__file__).with_name('tb_card_030.sv'))],
                   check=True, stdout=subprocess.DEVNULL)
    runs = {}
    for name, data, extra in (('bus', image, []), ('self-test', apple_program(self_tests), ['+NOROM']),
                              ('drive scan', apple_program(drive_scan), ['+NOROM'])):
        program = Path(work) / f'{name}.hex'
        program.write_text('\n'.join(data[i:i + 2].hex() for i in range(0, len(data), 2)))
        runs[name] = subprocess.Popen([work + '/obj/Vtb_card_030', f'+PROGRAM={program}', *extra], cwd=root / 'verilator',
                                      stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    outputs = {name: run.communicate()[0] for name, run in runs.items()}
for name, output in outputs.items():
    print(name + ':', '\n'.join(l for l in output.splitlines() if not l.startswith('- ')))
sys.exit(not all('PASS' in output for output in outputs.values()))
