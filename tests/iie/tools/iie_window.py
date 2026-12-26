"""WSLg front end for the standalone IIe card simulator."""
from collections import deque
import os
import subprocess
import time
import tkinter as tk
from tkinter import ttk

INK = '#192e2b'
PAPER = '#efece3'
GREEN = '#a6f3a4'
BLACK = '#08130f'
LORES = ('000000', '9d0966', '2a2aa5', 'c734ff', '007b25', '777777', '0d94ff', 'aaaaff',
         '805000', 'ff6600', '999999', 'ff99aa', '1cce32', 'ffff55', '66ffbb', 'ffffff')
BLOCKS = [bytes.fromhex(c) * 7 for c in LORES]
DOTS = [b''.join(bytes.fromhex(GREEN[1:] if b & (1 << i) else BLACK[1:])
                 for i in range(7)) for b in range(256)]
KEYS = {'Left': 8, 'Right': 21, 'Up': 11, 'Down': 10, 'BackSpace': 8,
        'Return': 13, 'KP_Enter': 13, 'Escape': 27, 'Tab': 9, 'Delete': 127}


def row_address(row):
    return row % 8 * 128 + row // 8 * 40


def graphics(ram, page, hires, lines):
    pixels = bytearray()
    for y in range(lines):
        offset = row_address(y // 8)
        if hires:
            offset += 8192 * page + 1024 * (y % 8)
            pixels.extend(b''.join(DOTS[c] for c in ram[offset:offset + 40]))
        else:
            offset += 1024 * page
            shift = 4 if y & 4 else 0
            pixels.extend(b''.join(BLOCKS[c >> shift & 15] for c in ram[offset:offset + 40]))
    return f'P6\n280 {lines}\n255\n'.encode() + pixels


class Display(tk.Canvas):
    def __init__(self, root):
        super().__init__(root, width=560, height=384, bg=BLACK, highlightthickness=0)
        self.previous = None

    def draw(self, ram, switches, ticks):
        page = 2 if switches & 0xc0 == 0x40 else 1
        lines = 0 if switches & 2 else 160 if switches & 32 else 192
        hires = bool(switches & 4)
        flash = ticks // 8125000 % 2
        current = ram, switches, flash
        if current == self.previous:
            return
        self.previous = current
        self.delete('all')
        if lines:
            ppm = graphics(ram, page, hires, lines)
            self.photo = tk.PhotoImage(data=ppm, format='PPM').zoom(2)
            self.create_image(0, 0, anchor='nw', image=self.photo)
        for row in range(lines // 8, 24):
            addr = 1024 * page + row_address(row)
            for col, byte in enumerate(ram[addr:addr + 40]):
                inverse = byte < 64 or (byte < 128 and flash and not switches & 1)
                code = byte & (127 if byte >= 128 else 63)
                if code < 32:
                    code += 64
                x, y = col * 14, row * 16
                if inverse:
                    self.create_rectangle(x, y, x + 14, y + 16, fill=GREEN, outline='')
                if code != 32:
                    self.create_text(x + 7, y + 8, text=chr(code), fill=BLACK if inverse else GREEN,
                                     font=('DejaVu Sans Mono', -15, 'bold'))
        self.blank = not self.find_all()


class Window:
    def __init__(self, root, binary, work, args, suffix):
        self.root, self.binary, self.work = root, binary, work
        self.args, self.suffix = args, suffix
        self.child = None
        self.keys = deque()
        self.pending = self.running = self.saving = False
        self.temp = work / f'window-{os.getpid()}.tmp'
        root.title('Apple IIe Card   /   ' + args.disk.name)
        root.configure(bg=PAPER, padx=20, pady=16)
        root.resizable(False, False)
        root.protocol('WM_DELETE_WINDOW', self.close)
        style = ttk.Style()
        style.theme_use('clam')
        style.configure('TButton', font=('Lato', 11, 'bold'), padding=(9, 7), foreground=INK)
        style.configure('Run.TButton', background=INK, foreground='white')
        style.map('Run.TButton', background=[('active', '#326253')])
        style.configure('TCheckbutton', background=PAPER, foreground=INK, font=('Lato', 11))
        title = tk.Frame(root, bg=PAPER)
        title.pack(fill='x', pady=(0, 13))
        tk.Label(title, text='Apple IIe Card', font=('Lato', 19, 'bold'), fg=INK, bg=PAPER).pack(side='left')
        tk.Label(title, text=args.disk.name, font=('Lato', 12), fg='#51635b', bg=PAPER,
                 width=34, anchor='w').pack(side='left', padx=15)
        self.status = tk.Label(title, font=('DejaVu Sans Mono', 11, 'bold'), fg=INK, bg=PAPER)
        self.status.pack(side='right')
        body = tk.Frame(root, bg=PAPER)
        body.pack(fill='x')
        bezel = tk.Frame(body, bg=BLACK, padx=12, pady=12)
        bezel.pack(side='left')
        self.screen = Display(bezel)
        self.screen.pack()
        self.screen.bind('<Button-1>', lambda e: self.screen.focus_set())
        panel = tk.Frame(body, bg=PAPER)
        panel.pack(side='left', fill='both', padx=(18, 0))

        def label(text, small=False):
            widget = tk.Label(panel, text=text, bg=PAPER, fg='#51635b' if small else INK,
                              font=('Lato', 10, 'bold') if small else ('DejaVu Sans Mono', 11),
                              justify='left', anchor='w')
            widget.pack(fill='x', pady=(0, 5))
            return widget

        label('DRIVE 1', True)
        self.drive = label('')
        label('65C02', True)
        self.cpu = label('')
        label('DISPLAY', True)
        self.video = label('')
        label('CHECKPOINT', True)
        self.states = ttk.Combobox(panel, state='readonly', width=22, takefocus=False)
        self.states.pack(fill='x')
        self.states.bind('<<ComboboxSelected>>', lambda e: self.screen.focus_set())
        buttons = tk.Frame(panel, bg=PAPER)
        buttons.pack(fill='x', pady=6)
        self.save_button = ttk.Button(buttons, text='Save', command=self.save, width=7)
        self.save_button.pack(side='left', expand=True, fill='x')
        self.load_button = ttk.Button(buttons, text='Load', command=self.load, width=7)
        self.load_button.pack(side='left', expand=True, fill='x')
        self.activity = label('', True)
        self.refresh(args.load)
        bar = tk.Frame(root, bg=PAPER)
        bar.pack(fill='x', pady=(14, 10))
        self.play = ttk.Button(bar, style='Run.TButton', width=10, command=self.toggle)
        self.play.pack(side='left')
        self.fast = tk.BooleanVar()
        ttk.Checkbutton(bar, text='Fast-forward', variable=self.fast, command=self.speed).pack(
            side='left', padx=14)
        for text, key in [('Return', 13), ('Space', 32), ('K', 75), ('Ctrl-N', 14), ('Ctrl-C', 3), ('Ctrl-R', 18)]:
            ttk.Button(bar, text=text, width=6, command=lambda k=key: self.send(k)).pack(side='right', padx=2)
        queue = tk.Frame(root, bg=PAPER)
        queue.pack(fill='x', pady=(0, 8))
        self.clear_button = ttk.Button(queue, text='Clear queue  F6', command=self.clear_queue)
        self.clear_button.pack(side='right')
        self.keyboard = tk.Label(queue, bg=PAPER, fg=INK, font=('DejaVu Sans Mono', 11))
        self.keyboard.pack(side='left')
        self.note = tk.Label(root, bg=PAPER, fg=INK, anchor='w', font=('Lato', 11))
        self.note.pack(fill='x')
        root.bind('<KeyPress>', self.key)
        self.start(args.load)

    def refresh(self, name):
        names = sorted(p.name[:-len(self.suffix)] for p in self.work.glob('*' + self.suffix))
        self.states['values'] = names
        self.states.set(name or '')
        self.load_button.configure(state='normal' if names else 'disabled')

    def start(self, name):
        self.stop()
        self.keys.clear()
        self.last_key = ''
        self.pending = self.saving = self.latched = self.sending = False
        self.update_queue()
        self.buffer = bytearray()
        self.fd, writer = os.pipe()
        with (self.work / 'window.log').open('wb') as log:
            self.child = subprocess.Popen(
                [self.binary, '1000', str(int(self.args.writable)), '',
                 name + self.suffix if name else '', self.temp, self.args.break_pc or '-1', str(writer)],
                cwd=self.work, stdin=subprocess.PIPE, stdout=log, stderr=log, pass_fds=(writer,))
        os.close(writer)
        self.root.createfilehandler(self.fd, tk.READABLE, self.receive)
        self.running = False
        self.update_status()
        self.note['text'] = 'Press Run or F5 to start. Type directly in the window to send Apple II keys.'
        self.root.focus_set()
        self.request(0)

    def stop(self):
        if self.child:
            self.root.deletefilehandler(self.fd)
            os.close(self.fd)
            self.child.stdin.close()
            try:
                self.child.wait(timeout=1)
            except subprocess.TimeoutExpired:
                self.child.kill()
                self.child.wait()
            self.child = None

    def close(self):
        self.stop()
        self.temp.unlink(missing_ok=True)
        self.root.destroy()

    def update_status(self):
        self.play['text'] = 'Pause' if self.running else 'Run'
        self.status['text'] = 'Paused' if not self.running else 'Fast-forward' if self.fast.get() else 'Running'

    def toggle(self):
        if not self.child:
            return
        self.running = not self.running
        self.speed()
        if self.running and not self.pending:
            self.advance()

    def speed(self):
        self.update_status()
        self.screen.focus_set()
        self.note['text'] = ('Fast-forward skips tracing and pauses on rapid keyboard polling.' if self.fast.get()
                             else 'F5 pauses or resumes. Save also writes history.txt and ram.out.')

    @staticmethod
    def key_name(key):
        name = {13: 'Return', 27: 'Esc', 32: 'Space', 127: 'Delete'}.get(key)
        return name or ('Ctrl-' + chr(64 + key) if key < 32 else chr(key))

    def update_queue(self):
        text = f'Queued: {len(self.keys)}'
        if self.keys:
            text += '    Next: ' + self.key_name(self.keys[0])
        if self.sending or self.latched:
            text += '    Sent to card: ' + (self.last_key or 'pending')
        elif self.last_key:
            text += '    Last sent: ' + self.last_key
        self.keyboard['text'] = text

    def clear_queue(self):
        count = len(self.keys)
        self.keys.clear()
        self.update_queue()
        self.screen.focus_set()
        self.note['text'] = f'Cleared {count} queued keys.'
        if self.sending or self.latched:
            self.note['text'] += ' One key has already been sent to the card.'

    def send(self, key):
        self.screen.focus_set()
        if not self.child:
            return
        if len(self.keys) >= 16:
            self.note['text'] = 'Keyboard queue full. Press F6 to clear it.'
            return
        self.keys.append(key)
        self.update_queue()
        self.note['text'] = 'Press Run to deliver the key.' if not self.running else 'F6 clears waiting keys.'

    def key(self, e):
        if e.keysym == 'F5':
            self.toggle()
        elif e.keysym == 'F6':
            self.clear_queue()
        elif e.widget == self.screen:
            if e.keysym in KEYS:
                self.send(KEYS[e.keysym])
            elif len(e.char) == 1 and ord(e.char) < 128:
                self.send(ord(e.char.upper()))
            else:
                return
        return 'break'

    def save(self):
        if self.child and not self.saving:
            self.saving = True
            self.save_button.configure(state='disabled')
            self.load_button.configure(state='disabled')
            if not self.pending:
                self.request(0, True)

    def load(self):
        if self.states.get() and not self.saving:
            self.start(self.states.get())

    def advance(self):
        self.request(24 if self.fast.get() else 6)

    def request(self, ms, snapshot=False):
        self.sending = bool(ms and self.keys and not self.latched)
        key = self.keys.popleft() if self.sending else -1
        if self.sending:
            self.last_key = self.key_name(key)
            self.update_queue()
        self.pending = True
        self.snapshot = snapshot
        command = f'{ms} {key} {int(self.fast.get() and ms > 0)} {int(snapshot)}\n'
        try:
            self.child.stdin.write(command.encode())
            self.child.stdin.flush()
        except BrokenPipeError:
            self.failed()

    def failed(self):
        self.stop()
        self.running = self.saving = False
        self.update_status()
        self.status['text'] = 'Stopped'
        self.refresh(self.states.get())
        self.save_button.configure(state='normal')
        self.note['text'] = 'Simulation stopped. See tests/iie/tmp/sim/window.log for details.'

    def receive(self, fd, mask):
        chunk = os.read(fd, 65536)
        if not chunk:
            self.failed()
            return
        self.buffer.extend(chunk)
        end = self.buffer.find(b'\n')
        if end < 0 or len(self.buffer) < end + 1 + 0x6000:
            return
        ticks, pc, a, x, y, s, p, qt, motor, q7, sw, self.latched, hit = map(int, self.buffer[:end].split())
        self.screen.draw(bytes(self.buffer[end + 1:]), sw, ticks)
        self.buffer.clear()
        self.pending = False
        self.sending = False
        self.update_queue()
        mode = 'Text' if sw & 2 else 'Hi-res' if sw & 4 else 'Lo-res'
        page = 2 if sw & 0xc0 == 0x40 else 1
        self.video['text'] = f'{mode}  /  Page {page}' + ('  Mixed' if sw & 32 and not sw & 2 else '')
        self.cpu['text'] = (f'PC  ${pc:04X}   S  ${s:02X}\nA   ${a:02X}     P  ${p:02X}\n'
                            f'X   ${x:02X}     Y  ${y:02X}')
        activity = 'Idle' if not motor else 'Write mode' if q7 else 'Read mode'
        access = 'Volatile writes' if self.args.writable else 'Read-only'
        track = max(0, qt - 2) / 4
        self.drive['text'] = f'{activity}\nTrack {track:.2f}\n{access}\n{ticks / 32500000:.3f} s elapsed'
        self.activity['text'] = 'Blank screen / disk active' if self.screen.blank and motor else ''
        if hit:
            self.running = False
            self.fast.set(False)
            self.update_status()
            self.note['text'] = ('Keyboard polling detected. Press Run to continue.' if hit == 2
                                 else f'Breakpoint at ${pc:04X}')
        if self.snapshot:
            name = time.strftime('%y%m%d-%H%M%S') + f'-{time.time_ns() % 1000000:06d}'
            self.temp.replace(self.work / (name + self.suffix))
            self.refresh(name)
            self.saving = False
            self.save_button.configure(state='normal')
            self.note['text'] = 'Saved ' + name
        if self.saving:
            self.request(0, True)
        elif self.running:
            self.advance()


def show(binary, work, args, suffix):
    root = tk.Tk()
    Window(root, binary, work, args, suffix)
    root.mainloop()
