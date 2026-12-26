#!/usr/bin/env python3
"""gen_iie_declrom.py - declaration ROM for the Apple IIe Card on the LC II.

This is a stand-in, not Apple's data: no dump of a real card's ROM is known.
The card's sResource (type, name and word $80) is copied from the one the LC
and LC II ROMs carry for it. The rest is the least the Slot Manager needs.

Writes the last 256 bytes of slot $E ($FEFFFF00-$FEFFFFFF) as 128 words.
Run from the repo root: python scripts/gen_iie_declrom.py
"""
import struct

BOARD_ID = 0x0000   # placeholder: the real card's ID is unknown
TEST_PATTERN = 0x5A932BC7


def build():
    img, refs, labels = bytearray(), [], {}

    def label(name):
        labels[name] = len(img)

    def offset(entry, name):
        refs.append((len(img), name))
        img.extend(bytes([entry, 0, 0, 0]))

    def word(entry, value):
        img.extend(struct.pack(">BBH", entry, 0, value))

    def end():
        img.extend(b"\xff\0\0\0")

    def text(name, value):
        label(name)
        img.extend(value.encode("ascii") + b"\0")
        if len(img) & 1:
            img.append(0)

    label("directory")
    offset(0x01, "board")
    offset(0x80, "card")
    end()
    label("board")
    offset(0x01, "board type")
    offset(0x02, "board name")
    word(0x20, BOARD_ID)
    offset(0x24, "vendor")
    end()
    label("vendor")
    offset(0x01, "vendor name")
    end()
    label("card")
    offset(0x01, "card type")
    offset(0x02, "card name")
    word(0x80, 0x8007)          # bit 0: the card wants the 560x384 mode
    end()
    label("board type")
    img.extend(struct.pack(">4H", 1, 0, 0, 0))
    label("card type")
    img.extend(struct.pack(">4H", 0x000A, 0x0015, 1, 1))
    text("board name", "Apple IIe Card")
    text("vendor name", "MiSTer stand-in, not an Apple ROM")
    text("card name", "CPU_AppleII_AppleIIe_FeatureCard")
    while len(img) & 3:
        img.append(0)

    # Format block. It ends the ROM: revision 1, Apple format, all byte lanes.
    refs.append((len(img), "directory"))
    img.extend(bytes(4))
    length = len(img) + 16
    img.extend(struct.pack(">II2BI2B", length, 0, 1, 1, TEST_PATTERN, 0, 0x0F))
    for at, name in refs:
        img[at + 1:at + 4] = ((labels[name] - at) & 0xFFFFFF).to_bytes(3, "big")

    # The checksum counts its own field as zero.
    crc = 0
    for byte in img:
        crc = (((crc << 1) | (crc >> 31)) + byte) & 0xFFFFFFFF
    img[-12:-8] = struct.pack(">I", crc)
    return bytes(img)


if __name__ == "__main__":
    rom = build()
    window = bytes([0xFF]) * (256 - len(rom)) + rom
    with open("rtl/iie_declrom.hex", "w", newline="\n") as f:
        for i in range(0, 256, 2):
            f.write(window[i:i + 2].hex() + "\n")
    print(f"wrote rtl/iie_declrom.hex: {len(rom)} bytes used")
