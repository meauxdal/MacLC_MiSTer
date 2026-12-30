#!/usr/bin/env python3
"""Check mapping provenance and sticky fault reporting."""
import json
from pathlib import Path

from prepare_runtime import ROOT, RTL, WORK, runtime_sources, sha
from check_runtime import linux, run


def main():
    sources = runtime_sources()
    mapping = ROOT / 'tools/tb_runtime_mapping.sv'
    binary = WORK / 'hardware-trace-mapping.vvp'
    run(['iverilog', '-g2012', '-s', 'tb_runtime_mapping', '-o', linux(binary),
         linux(mapping), *map(linux, sources)])
    mapping_result = run(['vvp', linux(binary)])
    binding = RTL / 'maclc_iie_binding.sv'
    run(['verilator', '--lint-only', '-Wall', '-Wno-DECLFILENAME', '-Wno-PINCONNECTEMPTY',
         '-Wno-UNUSEDSIGNAL', '--timescale-override', '1ns/1ps', '--top-module',
         'maclc_iie_binding', linux(binding), *map(linux, sources)])
    record = {'mapping': mapping_result, 'lint': 'pass',
              'scope': 'Simulation of sampled start context, sticky first fault; not a hardware diagnosis',
              'sha256': {str(p): sha(p) for p in [*sources, mapping, binding, Path(__file__)]}}
    (WORK / 'hardware-trace-checks.json').write_text(json.dumps(record, indent=2) + '\n', encoding='ascii')
    print('PASS hardware trace checks')


if __name__ == '__main__':
    main()
