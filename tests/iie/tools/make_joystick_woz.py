#!/usr/bin/env python3
"""Build tmp/JoyTest.woz, a bootable Apple II joystick test disk."""
import re
import struct
import zlib

from prepare_runtime import ROOT
from woz_media import TRACK_BLOCKS, build_woz, sectors

OUT = ROOT / 'tmp/JoyTest.woz'
ORIGIN = 0x800

# The box interior is 32 columns (X / 8) by 16 rows (Y / 16).
BOX_ROW, BOX_COL = 6, 4
SCREEN = [
    '        APPLE II JOYSTICK TEST',
    '              NOW    MIN    MAX',
    '    X PDL(0)',
    '    Y PDL(1)',
    '    PB0        PB1        PB2',
    '   +--------------------------------+',
    *['   !                                !'] * 16,
    '   +--------------------------------+',
    '    R: RESET MIN/MAX   + IS CENTER 128',
]
NUMBERS = [(row, col) for col in (14, 21, 28) for row in (2, 3)]
BUTTONS = [(4, 8), (4, 19), (4, 30)]

SOURCE = '''
        .byte SECTORS           ; count for the slot 6 boot ROM
start:  CLD
        LDX $2B                 ; slot * 16
        LDA $C088,X             ; motor off
        STA $C000               ; 80STORE off
        STA $C00C               ; 40 columns
        STA $C00E               ; primary character set
        LDA $C051               ; text
        LDA $C054               ; page 1

; Copy 40 columns per row to leave the screen holes alone.
        LDA #<screen
        STA src
        LDA #>screen
        STA src+1
        LDX #0
draw:   LDA rowlo,X
        STA dst
        LDA rowhi,X
        STA dst+1
        LDY #39
copy:   LDA (src),Y
        STA (dst),Y
        DEY
        BPL copy
        CLC
        LDA src
        ADC #40
        STA src
        BCC next
        INC src+1
next:   INX
        CPX #24
        BNE draw

        LDA #16
        STA col
        LDA #8
        STA row

reset:  LDX #1
clear:  LDA #255
        STA min,X
        LDA #0
        STA max,X
        DEX
        BPL clear

main:   LDX #1
sample: JSR pread
        CMP min,X
        BCS notmin
        STA min,X
notmin: CMP max,X
        BCC notmax
        STA max,X
notmax: DEX
        BPL sample

        LDX #5
number: LDA numlo,X
        STA dst
        LDA numhi,X
        STA dst+1
        LDA now,X
        LDY #$B0
hundred: CMP #100
        BCC tens
        SBC #100
        INY
        BNE hundred
tens:   STY digit
        LDY #$B0
ten:    CMP #10
        BCC ones
        SBC #10
        INY
        BNE ten
ones:   STY digit+1
        ORA #$B0
        LDY #2
        STA (dst),Y
        LDY #$A0                ; blank leading zeros
        LDA digit
        CMP #$B0
        BNE show
        STY digit
        LDA digit+1
        CMP #$B0
        BNE show
        STY digit+1
show:   LDY #1
        LDA digit+1
        STA (dst),Y
        DEY
        LDA digit
        STA (dst),Y
        DEX
        BPL number

        LDX #2
button: LDA btnlo,X
        STA dst
        LDA btnhi,X
        STA dst+1
        LDY #2
        LDA $C061,X
        BMI on
off:    LDA offtext,Y
        STA (dst),Y
        DEY
        BPL off
        BMI pressed
on:     LDA ontext,Y
        STA (dst),Y
        DEY
        BPL on
pressed: DEX
        BPL button

        LDA now
        LSR
        LSR
        LSR
        TAY
        LDA now+1
        LSR
        LSR
        LSR
        LSR
        TAX
        CPX row
        BNE move
        CPY col
        BEQ mark
move:   TXA
        PHA
        TYA
        PHA
        LDX row
        LDY col
        LDA #$A0
        JSR plot
        LDA #$AB                ; restore the center mark
        STA CENTER
        PLA
        TAY
        PLA
        TAX
        STY col
        STX row
mark:   LDA #$2A                ; inverse asterisk
        JSR plot

        LDA $C000
        BPL again
        STA $C010
        AND #$DF
        CMP #$D2
        BNE again
        JMP reset
again:  JMP main

; Store A at box column Y, row X.
plot:   PHA
        LDA boxlo,X
        STA dst
        LDA boxhi,X
        STA dst+1
        PLA
        STA (dst),Y
        RTS

; Read paddle X into A and now,X with the monitor PREAD timing.
; Both timers must be idle first; give up after 3840 cycles.
pread:  LDY #0
idle:   LDA $C064
        ORA $C065
        BPL ready
        DEY
        BNE idle
ready:  PHP
        SEI
        LDA $C070
        LDY #0
        NOP
        NOP
count:  LDA $C064,X             ; 11 cycles per count
        BPL done
        INY
        BNE count
        DEY
done:   PLP
        TYA
        STA now,X
        RTS
countend:
'''

SYMBOLS = {'src': 0x06, 'dst': 0x08, 'digit': 0x19, 'col': 0x1B, 'row': 0x1C,
           'now': 0x300, 'min': 0x302, 'max': 0x304}

IMPLIED = {'CLD': 0xD8, 'CLC': 0x18, 'SEI': 0x78, 'PHP': 0x08, 'PLP': 0x28, 'PHA': 0x48, 'PLA': 0x68,
           'TAX': 0xAA, 'TAY': 0xA8, 'TXA': 0x8A, 'TYA': 0x98, 'INX': 0xE8, 'INY': 0xC8, 'DEX': 0xCA,
           'DEY': 0x88, 'NOP': 0xEA, 'RTS': 0x60, 'LSR': 0x4A}
BRANCH = {'BPL': 0x10, 'BMI': 0x30, 'BCC': 0x90, 'BCS': 0xB0, 'BNE': 0xD0, 'BEQ': 0xF0}
# Opcodes by mode: immediate, zero page, absolute, absolute X, absolute Y,
# indirect Y.
MODES = ('imm', 'zp', 'abs', 'abx', 'aby', 'iny')
OPCODES = {
    'LDA': (0xA9, 0xA5, 0xAD, 0xBD, 0xB9, 0xB1), 'STA': (None, 0x85, 0x8D, 0x9D, 0x99, 0x91),
    'LDX': (0xA2, 0xA6, 0xAE, None, 0xBE, None), 'STX': (None, 0x86, 0x8E, None, None, None),
    'LDY': (0xA0, 0xA4, 0xAC, 0xBC, None, None), 'STY': (None, 0x84, 0x8C, None, None, None),
    'CMP': (0xC9, 0xC5, 0xCD, 0xDD, 0xD9, 0xD1), 'CPX': (0xE0, 0xE4, 0xEC, None, None, None),
    'CPY': (0xC0, 0xC4, 0xCC, None, None, None), 'ADC': (0x69, 0x65, 0x6D, 0x7D, 0x79, 0x71),
    'SBC': (0xE9, 0xE5, 0xED, 0xFD, 0xF9, 0xF1), 'AND': (0x29, 0x25, 0x2D, 0x3D, 0x39, 0x31),
    'ORA': (0x09, 0x05, 0x0D, 0x1D, 0x19, 0x11), 'INC': (None, 0xE6, 0xEE, 0xFE, None, None),
    'JMP': (None, None, 0x4C, None, None, None), 'JSR': (None, None, 0x20, None, None, None)}


def screen_address(row, col=0):
    return 0x400 + (row % 8) * 128 + (row // 8) * 40 + col


def assemble(source, origin, symbols):
    """Two-pass 6502 assembler for the subset above; returns (code, symbols)."""
    symbols = dict(symbols)

    def value(text, final):
        part = text[0] if text[0] in '<>' else ''
        name, _, offset = text[len(part):].partition('+')
        if name[0] == '$':
            number = int(name[1:], 16)
        elif name.isdigit():
            number = int(name)
        elif name in symbols or final:
            number = symbols[name]
        else:
            number = 0xFFFF
        number += int(offset or 0)
        return number & 255 if part == '<' else number >> 8 if part == '>' else number

    for final in (False, True):
        code = bytearray()
        for line in source.splitlines():
            label, text = re.fullmatch(r'(?:(\w+):)?\s*(.*?)\s*', line.split(';')[0]).groups()
            pc = origin + len(code)
            if label:
                if not final and label in symbols:
                    raise ValueError(f'duplicate label {label}')
                symbols[label] = pc
            if not text:
                continue
            op, _, arg = text.partition(' ')
            arg = arg.strip()
            if op == '.byte':
                code.append(value(arg, final))
            elif op in IMPLIED:
                code.append(IMPLIED[op])
            elif op in BRANCH:
                offset = value(arg, final) - pc - 2
                if final and not -128 <= offset < 128:
                    raise ValueError(f'branch range: {line}')
                code += bytes((BRANCH[op], offset & 255))
            else:
                if arg[0] == '#':
                    mode, number = 'imm', value(arg[1:], final)
                elif arg[0] == '(':
                    mode, number = 'iny', value(arg[1:-3], final)
                elif arg[-2:] in (',X', ',Y'):
                    mode, number = 'ab' + arg[-1].lower(), value(arg[:-2], final)
                else:
                    number = value(arg, final)
                    mode = 'zp' if number < 256 else 'abs'
                opcode = OPCODES[op][MODES.index(mode)]
                if opcode is None or (mode in ('imm', 'zp', 'iny') and number > 255):
                    if final or opcode is None:
                        raise ValueError(f'bad operand: {line}')
                code.append(opcode)
                code += struct.pack('<H', number) if mode[:2] == 'ab' else bytes((number & 255,))
    return bytes(code), symbols


def program():
    """Return the boot program padded to whole sectors, and its symbols."""
    def text(string):
        return bytes(ord(c) | 0x80 for c in string)

    data = {}
    for name, places in (('row', [(r, 0) for r in range(24)]), ('num', NUMBERS), ('btn', BUTTONS),
                         ('box', [(BOX_ROW + r, BOX_COL) for r in range(16)])):
        addresses = [screen_address(*p) for p in places]
        data[name + 'lo'] = bytes(a & 255 for a in addresses)
        data[name + 'hi'] = bytes(a >> 8 for a in addresses)
    data['offtext'] = text('OFF')
    data['ontext'] = b'\x0f\x0e\x20'  # inverse
    screen = [list(line.ljust(40)) for line in SCREEN]
    screen[BOX_ROW + 8][BOX_COL + 16] = '+'
    assert len(screen) == 24 and all(len(line) == 40 for line in screen)
    data['screen'] = b''.join(text(line) for line in screen)

    tables = b''
    size = len(assemble(SOURCE, ORIGIN, {**SYMBOLS, 'CENTER': 0x400, **dict.fromkeys(data, 0xFFFF),
                                         'SECTORS': 1})[0])
    symbols = {**SYMBOLS, 'CENTER': screen_address(BOX_ROW + 8, BOX_COL + 16)}
    for name, content in data.items():
        symbols[name] = ORIGIN + size + len(tables)
        tables += content
    count = (size + len(tables) + 255) // 256
    assert count <= 16
    code, symbols = assemble(SOURCE, ORIGIN, {**symbols, 'SECTORS': count})
    assert len(code) == size
    # A taken branch across a page would add a cycle per count.
    if symbols['count'] >> 8 != symbols['countend'] - 1 >> 8:
        raise ValueError('paddle loop crosses a page')
    return (code + tables).ljust(count * 256, b'\0'), symbols


def build():
    boot, _ = program()

    # The boot ROM loads consecutive physical sectors of track 0 from $0800.
    def sector(track, number):
        start = number * 256
        return (boot[start:start + 256] if track == 0 else b'').ljust(256, b'\0')

    image = bytearray(build_woz(sectors=sector))
    image[22] = 1  # write protected
    image[25:57] = b'MacLC JoyTest'.ljust(32)
    image[8:12] = struct.pack('<I', zlib.crc32(image[12:]))
    return bytes(image), sector


def check(image, sector):
    """Decode every sector back from the image bit streams."""
    assert image[:8] == b'WOZ2\xff\x0a\x0d\x0a' and image[12:16] == b'INFO'
    assert struct.unpack('<I', image[8:12])[0] == zlib.crc32(image[12:])
    assert image[20:23] == b'\x02\x01\x01'
    for track in range(35):
        entry = 256 + 8 * image[88 + 4 * track]
        start, blocks, bits = struct.unpack('<HHI', image[entry:entry + 8])
        assert blocks == TRACK_BLOCKS
        packed = image[start * 512:(start + blocks) * 512]
        stream, shift = bytearray(), 0
        for i in range(bits):
            shift = (shift << 1 | packed[i >> 3] >> (7 - (i & 7)) & 1) & 255
            if shift & 128:
                stream.append(shift)
                shift = 0
        found = sectors(bytes(stream))
        assert found == {(track, s): sector(track, s) for s in range(16)}, f'track {track}'


def main():
    image, sector = build()
    check(image, sector)
    boot, symbols = program()
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_bytes(image)
    print(f'{OUT}: {len(image)} bytes, {len(boot) // 256} boot sectors, '
          f'paddle loop at ${symbols["count"]:04X}; 560 sectors decoded back')


if __name__ == '__main__':
    main()
