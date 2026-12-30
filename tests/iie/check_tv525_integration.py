"""Check the 480i integration: timing constraints, source list and core routes."""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT=Path(__file__).resolve().parents[2]

subprocess.run([sys.executable, ROOT/"verilator"/"check_tv_sdc.py"], check=True)

sources = (ROOT/'files.qip').read_text()
for name in ('pll_tv.v', 'TV525/tv525.qip'):
    assert sources.count('rtl/'+name) == 1, name

with tempfile.TemporaryDirectory() as folder:
    Path(folder, 'build_id.v').write_text('`define BUILD_DATE "000000"\n')
    for enabled in (False, True):
        command = ['verilator', '-E', '-I'+folder]
        if enabled:
            command.append('-DMAC_TV525')
        command.append('MacLC.sv')
        source = subprocess.check_output(command, cwd=ROOT, text=True)
        source = re.sub(r'//[^\n]*|/\*.*?\*/', '', source, flags=re.S)
        source = re.sub(r'\s+', '', source)
        assert '.native_frame_start(v8_native_frame)' in source
        assert '.native_line_start(v8_native_line)' in source
        if enabled:
            for route in ('assignCLK_VIDEO=clk_tv525;', "assignCE_PIXEL=1'b1;",
                          'assignVGA_F1=tv_field;', 'assignDDRAM_CLK=clk_mem;',
                          'tv525_pipeline#(.FILTER_ENABLE(1))crt_tv(', '.source_rgb(native_rgb)',
                          'P1O[2:1],Deflicker,Strong,Mild,Off;', '.filter_mode(tv_filter_sync)',
                          '.waitrequest(DDRAM_BUSY)', '.readdatavalid(DDRAM_DOUT_READY)'):
                assert route in source, route
        else:
            assert 'assignCLK_VIDEO=clk_vid;' in source
            assert 'assignCE_PIXEL=v8_ce_pix;' in source
            assert 'tv525_pipeline' not in source
            assert 'Deflicker' not in source
        print('PASS core routes:', '480i' if enabled else 'native')
