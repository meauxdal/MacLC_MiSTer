"""Exercise the live window with a keyboard polling loop and no game assets."""
from argparse import Namespace
from pathlib import Path
import tempfile
import time
import tkinter as tk

from iie_sim import OBJ, WORK, runtime_memory
from iie_window import Window


def main():
    binary = OBJ / 'Viie_sim'
    if not binary.exists():
        raise SystemExit('Build with iie_sim.py first')
    with tempfile.TemporaryDirectory(dir=WORK) as tmp:
        work = Path(tmp)
        ram = runtime_memory()
        # Poll, call service 6 with Z set only for K, store returned A and P, clear the strobe.
        code = bytes.fromhex('2c 51 c0 ad 00 c0 10 fb c9 cb 02 06 '
                             '8d 00 04 08 68 8d 01 04 2c 10 c0 4c 03 c6')
        ram[0x2c600:0x2c600 + len(code)] = code
        (work / 'ram.bin').write_bytes(ram)
        (work / 'disk.bin').write_bytes(bytes(234496))
        args = Namespace(disk=Path('Keyboard test'), load=None, writable=False, break_pc=None)
        root = tk.Tk()
        root.withdraw()
        window = Window(root, binary, work, args, '-test.state')

        def wait():
            deadline = time.monotonic() + 5
            while window.pending or window.running:
                root.update()
                assert time.monotonic() < deadline, 'window timeout'
            assert window.child is not None, window.note['text']

        def type_key(key):
            window.send(ord(key))
            window.fast.set(True)
            window.toggle()
            wait()
            assert 'polling' in window.note['text']
            memory, switches, _ = window.screen.previous
            expected = 0x88 if key == '\x7f' else ord(key) | 128
            assert switches & 2 and memory[0x400] == expected
            assert bool(memory[0x401] & 2) == (key == '\x15')

        try:
            wait()
            window.key(Namespace(widget=root, keysym='a', char='a'))
            assert not window.keys
            for key in range(17):
                window.send(key)
            assert len(window.keys) == 16
            window.clear_button.invoke()
            assert not window.keys and not window.running
            window.send(ord('B'))
            window.send(ord('C'))
            window.key(Namespace(widget=window.screen, keysym='F6'))
            assert not window.keys and 'Queued: 0' in window.keyboard['text']
            type_key('K')
            before = window.screen.previous, window.cpu['text']
            window.save()
            wait()
            type_key('A')
            window.load()
            wait()
            assert before == (window.screen.previous, window.cpu['text'])
            window.send(ord('X'))
            window.send(ord('Y'))
            window.fast.set(True)
            window.toggle()
            assert window.sending and list(window.keys) == [ord('Y')]
            window.clear_button.invoke()
            assert not window.keys and window.running
            wait()
            assert window.screen.previous[0][0x400] == ord('X') | 128
            type_key('\x15')
            type_key('\x7f')
            for mode in (0, 4, 0x24, 0x64, 0xc4):
                window.screen.draw(bytes(range(256)) * 96, mode, 0)
            child = window.child
        finally:
            window.close()
        assert child.returncode == 0
        print('PASS keyboard, queue clearing, polling stop, checkpoint restore, display modes and shutdown')


if __name__ == '__main__':
    main()
