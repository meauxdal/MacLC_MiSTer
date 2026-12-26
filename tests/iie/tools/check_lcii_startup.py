#!/usr/bin/env python3
"""Boot MAME's LC II with a scripted IIe card and see if Startup accepts it.

Without a declaration ROM the LC II lists the card in slot 0 and Startup shows
"You must have an Apple IIe Card" (message 5). With rtl/iie_declrom.hex it finds
the card in slot $E and runs its setup. Uses the private test disk in local/.
"""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

here = Path(__file__).resolve().parent
root = here.parents[2]
local = here.parent / 'local'
baseline = local / 'experiments/system-baseline'
SYSTEM = '/System 7.1.2'
# These make the Finder crash on MAME's LC II.
EXTENSIONS = ('2020Patch', 'Bomb Shelter', 'Caps Lock', 'Clipping Extension', 'Dragging Enabler', 'EtherTalk Phase 2',
              'File Sharing Extension', 'FixFindFile 1.1', 'Forward Delete', 'Macintosh Drag and Drop',
              'Network Extension', 'Option-Tab Program Switcher', 'OptionPageUp', 'PPP', 'QuickTime\u2122',
              'QuickTime\u2122 Musical Instruments', 'Record Button', 'Sound Manager 68K', 'Stack6000', 'StickyClick',
              'Thread Manager 2.1', 'Today\u2019s the Day')
PANELS = ('TidyMenus', 'WindowShade', 'Config PPP', 'QuickTime\u2122 Settings', 'Easy Access')
LANES = ('341-0476_ue2-hh.bin', '341-0475_ud2-mh.bin', '341-0474_uc2-ml.bin', '341-0473_ub2-ll.bin')


def tool(*command):
    subprocess.run([str(c) for c in command], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--mame', type=Path, default=root.parent / 'mame0289b_x64')
    parser.add_argument('--rom', type=Path, default=root.parent / 'MacLCII_MiSTer/releases/boot0.rom')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as work:
        work = Path(work)
        shutil.copytree(baseline / 'roms/egret', work / 'roms/egret')
        (work / 'roms/maclc2').mkdir()
        rom = args.rom.read_bytes()
        for lane, name in enumerate(LANES):
            (work / 'roms/maclc2' / name).write_bytes(rom[lane::4])
        (work / 'declrom.bin').write_bytes(bytes.fromhex((root / 'rtl/iie_declrom.hex').read_text()))
        (work / 'debug.cmd').write_text('g\n')

        rb, source, disk = baseline / 'rb/rb-cli.exe', local / 'hardfiles/Apple-II_100MB.hda', work / 'disk.hda'
        shutil.copyfile(source, disk)
        tool(rb, 'cp', source, '/IIe Startup', disk, f'{SYSTEM}/Startup Items/IIe Startup')
        for folder, names in (('Extensions', EXTENSIONS), ('Control Panels', PANELS)):
            for name in names:
                tool(rb, 'rm', disk, f'{SYSTEM}/{folder}/{name}')
        tool(args.mame / 'chdman.exe', 'createhd', '-i', disk, '-o', work / 'disk.chd', '-c', 'none',
             '-chs', '6403,1,32', '-ss', '512')

        runs = {}
        for name, declrom in (('without', ''), ('with', str(work / 'declrom.bin'))):
            run = work / name
            run.mkdir()
            shutil.copyfile(work / 'disk.chd', run / 'disk.chd')
            command = [args.mame / 'mame.exe', 'maclc2', '-rompath', work / 'roms', '-hard', run / 'disk.chd',
                       '-ramsize', '4M', '-video', 'none', '-sound', 'none', '-nothrottle', '-seconds_to_run', '60',
                       '-skip_gameinfo', '-noreadconfig', '-nowriteconfig', '-cfg_directory', run / 'cfg',
                       '-nvram_directory', run / 'nvram', '-snapshot_directory', run, '-debug', '-debugger', 'none',
                       '-debugscript', work / 'debug.cmd', '-autoboot_script', here / 'lcii_startup.lua',
                       '-autoboot_delay', '0']
            runs[name] = subprocess.Popen([str(c) for c in command], env={**os.environ, 'RUN': str(run), 'DECLROM': declrom},
                                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        logs = {name: process.communicate(timeout=100)[0] for name, process in runs.items()}
    expected = {
        'without': ('BOOT slot=00', 'STARTUP machine=25', 'STARTUP slot=00', 'STARTUP message=5'),
        'with': ('BOOT slot=0E', 'STARTUP machine=25', 'STARTUP slot=0E', 'STARTUP base=50FC0000',
                 'DIAGNOSTIC transactions=787650 index=4000'),
    }
    failed = False
    for name, wanted in expected.items():
        lines = [line for line in logs[name].splitlines() if line.startswith(('BOOT', 'STARTUP', 'DIAG', 'UNMOD'))]
        good = lines == [w for w in lines if w in wanted] and all(w in lines for w in wanted)
        failed |= not good
        print(f"{'PASS' if good else 'FAIL'} {name} declaration ROM: {'; '.join(lines)}")
    return failed


if __name__ == '__main__':
    raise SystemExit(main())
