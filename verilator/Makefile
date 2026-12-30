V = verilator
COSIM = n

TOP = --top-module emu
RTL = ../rtl
V_INC = +incdir+$(RTL)

V_DEFINE = +define+debug=1 +define+SIMULATION=1 +define+USE_ASC_AUDIO=1  -CFLAGS "-I../sim/imgui -I../sim/vinc -I../sim/ -g "  --timescale-override 1ps/1ps -Wno-TIMESCALEMOD \
	-I$(RTL) \
	-I$(RTL)/tg68k \
	-I$(RTL)/uart \
	-I$(RTL)/egret \
        --timing
# Suppress common warnings that don't affect simulation correctness
V_DEFINE += -Wno-WIDTH -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-IMPLICIT -Wno-PINMISSING -Wno-UNUSEDSIGNAL -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE -Wno-UNSIGNED -Wno-CMPCONST -Wno-LATCH -Wno-UNDRIVEN -Wno-MISINDENT -Wno-COMBDLY -Wno-INITIALDLY -Wno-SYNCASYNCNET -Wno-BLKLOOPINIT -Wno-MULTIDRIVEN -Wno-GENUNNAMED
#V_DEFINE += --threads 8  # this slows it way down
V_DEFINE += --trace-fst
# Uncomment to enable verbose per-instruction/per-cycle debug traces (HC05, TG68, VIA, PVIA, etc.)
# V_DEFINE += +define+VERBOSE_TRACE=1
# Uncomment for a FOCUSED HC05 stuck-loop trace (no flood) - prints the Egret PC +
# BYTEACK/TIP/TREQ every ~32k fetches. Use to pinpoint the byte-4 SR/BYTEACK hang.
# V_DEFINE += +define+EGRET_SRDEBUG=1
V_DEFINE +=

UNAME_S := $(shell uname -s)

ifeq ($(UNAME_S), Darwin) #APPLE
	ECHO_MESSAGE = "Mac OS X"
	LIBS += -framework OpenGL -framework Cocoa -framework IOKit -framework CoreVideo `sdl2-config --libs`
	LIBS += -L/usr/local/lib -L/opt/local/lib

	CXXFLAGS += `sdl2-config --cflags` -Iimgui
	CXXFLAGS += `sdl2-config --cflags | sed 's|include/SDL2|include/|'`
	CXXFLAGS += -I/usr/local/include -I/opt/local/include
	CFLAGS = $(CXXFLAGS) -Iimgui
endif

ifeq ($(UNAME_S), Linux) #LINUX
	ECHO_MESSAGE = "Linux"
	LIBS += -lGL -ldl `sdl2-config --libs`

	CXXFLAGS += `sdl2-config --cflags` -Iimgui
	CFLAGS = $(CXXFLAGS)
endif

ifeq ($(findstring MINGW,$(UNAME_S)),MINGW)
	ECHO_MESSAGE = "MinGW"
	LIBS += -lgdi32 -lopengl32 -limm32 `pkg-config --static --libs sdl2`

	CXXFLAGS += `pkg-config --cflags sdl2`
	CFLAGS = $(CXXFLAGS)
endif

CFLAGS += $(CC_OPT) $(CC_DEFINE) -Iimgui
LDFLAGS = $(LIBS)
EXE = ./obj_dir/Vemu
#V_OPT = -O3 --x-assign fast --x-initial fast --noassert
V_OPT =  --x-assign fast --x-initial fast --noassert
#CC_OPT = -O
CC_OPT =

# make MACLCII=1 builds the LC II. Add TG68K=1 for its first 68030, which has
# to be converted first, from WSL:
#   rtl/tg68k_030/convert_to_verilog.sh verilator/obj_cpu030
CPU030 ?= obj_cpu030
TG68K030_SRC = $(CPU030)/TG68K030_Kernel.v $(CPU030)/TG68K_Cache_030.v $(RTL)/tg68k_030/tg68k_030.v
MC68030_SRC = $(addprefix $(RTL)/cpu/mc68030/mc68030_,pkg.sv ucode_rom.sv pipe_au.sv regfile.sv eu.sv pmmu.sv cache_biu.sv top.sv) $(RTL)/cpu/mc68030_lcii.sv
ifneq ($(filter classic-startup,$(MAKECMDGOALS)),)
MACLCII = 1
endif
ifdef MACLCII
V_DEFINE += +define+MACLCII=1 -CFLAGS -DMACLCII
ifdef TG68K
V_DEFINE += +define+MACLCII_TG68K=1
CPU_SRC = $(TG68K030_SRC)
else
CPU_SRC = $(MC68030_SRC)
endif
else
CPU_SRC = \
	$(RTL)/tg68k/TG68K_ALU.v \
	$(RTL)/tg68k/TG68K_Pack.sv \
	$(RTL)/tg68k/TG68KdotC_Kernel.v \
	$(RTL)/tg68k/tg68k.v
endif

# MacLC RTL source files
V_SRC = \
	sim.v \
	sim_ram.v \
	sim_ddr3.v \
	$(RTL)/pds/pds_enet.sv \
	$(CPU_SRC) \
	$(RTL)/addrController_top.v \
	$(RTL)/addrDecoder.v \
	$(RTL)/dataController_top.sv \
	$(RTL)/maclc_v8_video.sv \
	$(RTL)/eagle_video.sv \
	$(RTL)/vram_bram.sv \
	$(RTL)/fetch_cache.sv \
	$(RTL)/ariel_ramdac.sv \
	$(RTL)/pseudovia.sv \
	$(RTL)/via6522.sv \
	$(RTL)/adb_device.sv \
	$(RTL)/asc.sv \
	$(RTL)/v8_clocks.sv \
	$(RTL)/swim.v \
	$(RTL)/floppy.v \
	$(RTL)/floppy_moof.v \
	$(RTL)/floppy_track_encoder.v \
	$(RTL)/floppy_track_decoder.v \
	$(RTL)/floppy_sd.v \
	$(RTL)/mfm_write_decoder.v \
	$(RTL)/dc42_header.v \
	$(RTL)/mfm_track_encoder.v \
	$(RTL)/scsi.v \
	$(RTL)/cd_audio.sv \
	$(RTL)/ncr5380.sv \
	$(RTL)/scc.v \
	$(RTL)/pll/pll_0002.v \
	$(RTL)/egret/egret_wrapper.sv \
	$(RTL)/egret/m68hc05_core.sv \
	$(RTL)/egret/m68hc05_alu.sv \
	$(RTL)/uart/txuart.v \
	$(RTL)/uart/rxuart.v


C_SRC = \
	sim_main.cpp  \
	sim/sim_bus.cpp sim/sim_blkdevice.cpp sim/sim_clock.cpp sim/sim_console.cpp sim/sim_video.cpp sim/sim_console.cpp sim/sim_input.cpp  sim/sim_audio.cpp sim/sim_serial.cpp \
	sim/m68kdasm.c sim/m68k_dasm_stubs.cpp \
	sim/imgui/imgui_impl_sdl.cpp sim/imgui/imgui_impl_opengl2.cpp sim/imgui/imgui_draw.cpp sim/imgui/imgui_widgets.cpp sim/imgui/imgui_tables.cpp sim/imgui/imgui.cpp sim/imgui/ImGuiFileDialog.cpp sim/imgui/implot.cpp sim/imgui/implot_items.cpp

VOUT = obj_dir/Vemu.cpp

all: $(EXE)

.PHONY: classic-startup
classic-startup:
	$(V) --binary --timing -j 6 --top-module classic_startup --Mdir obj_dir_classic \
		$(filter +define+% -W% -I%,$(V_DEFINE)) --timescale-override 1ps/1ps \
		$(V_INC) $(V_SRC) classic_startup.sv

$(VOUT): $(V_SRC)  Makefile
	$V -cc $(V_OPT) -LDFLAGS "$(LDFLAGS) " -exe --trace --Mdir ./obj_dir $(V_DEFINE) $(V_INC) $(TOP) -CFLAGS $(CFLAGS) $(V_SRC) $(C_SRC)

$(EXE): $(VOUT) $(C_SRC)
#	(cd obj_dir; make OPT="-fauto-inc-dec -fdce -fdefer-pop -fdse -ftree-ccp -ftree-ch -ftree-fre -ftree-dce -ftree-dse" -f Vemu.mk)
	(cd obj_dir; make -f Vemu.mk)

fast:
	(cd obj_dir; rm -f *.o ; make OPT="-fcompare-elim -fcprop-registers -fguess-branch-probability -fauto-inc-dec -fif-conversion2 -fif-conversion -fipa-pure-const -fdce -fipa-profile -fipa-reference -fmerge-constants -fsplit-wide-types -fdefer-pop -fdse -ftree-ccp -ftree-ch -ftree-fre -ftree-dce -ftree-dse -ftree-builtin-call-dce -ftree-copyrename -ftree-dominator-opts -ftree-forwprop -ftree-phiprop -ftree-sra -ftree-pta -ftree-ter -funit-at-a-time -ftree-bit-ccp -falign-functions  -falign-jumps -falign-loops  -falign-labels -fcaller-saves -fcrossjumping -fcse-follow-jumps -fcse-skip-blocks -fdelete-null-pointer-checks -fdevirtualize -fexpensive-optimizations -fgcse  -fgcse-lm -finline-small-functions -findirect-inlining -fipa-sra -foptimize-sibling-calls -fpartial-inlining -fpeephole2 -fregmove -freorder-blocks  -freorder-functions -frerun-cse-after-loop -fsched-interblock  -fsched-spec -fschedule-insns -fschedule-insns2 -fstrict-aliasing -fstrict-overflow -ftree-switch-conversion -ftree-pre -ftree-vrp" -f Vemu.mk)

clean:
	rm -f obj_dir/*

# The LC II's 68030 through the ROM's MMU turn-on. MMU_ROM is a boot ROM image
# that enters the ROM's routine at $A416A8 with its page tables in place.
# TG68K=1 runs the first 68030 instead.
.PHONY: tb_cpu030_mmu
tb_cpu030_mmu:
	mkdir -p obj_dir_tb_cpu030_mmu
	xxd -p -c2 $(MMU_ROM) > obj_dir_tb_cpu030_mmu/rom.hex
	$V --binary --timing -j 0 -O1 --output-split 20000 -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD -Wno-MULTIDRIVEN -Wno-UNOPTFLAT --top-module tb_cpu030_mmu --Mdir ./obj_dir_tb_cpu030_mmu $(if $(TG68K),+define+MACLCII_TG68K=1 $(TG68K030_SRC),$(MC68030_SRC)) tb_cpu030_mmu.v
	./obj_dir_tb_cpu030_mmu/Vtb_cpu030_mmu +ROM=obj_dir_tb_cpu030_mmu/rom.hex +CLKS=4000 +STOP=00a0010e | grep -E "PASS|FAIL|END"

# Independent 27 MHz raster/pattern verification; no FPGA build or hardware.
TV525_RTL = $(RTL)/TV525/rtl/tv525_video.sv $(RTL)/TV525/rtl/tv525_timing.sv
TV_FRAME_RTL = $(RTL)/TV525/rtl/tv_buffered_canvas.sv $(RTL)/TV525/rtl/tv_frame_store.sv $(RTL)/TV525/rtl/tv_video_capture.sv $(RTL)/TV525/rtl/tv_capture_fifo.sv $(RTL)/tv_ddr_arbiter.sv $(RTL)/TV525/rtl/tv_deflicker.sv $(RTL)/TV525/rtl/tv_ddram_bridge.sv
TV_FRAME_FILTER ?= -1
.PHONY: tb_tv_deflicker
tb_tv_deflicker:
	$V --cc --exe --build -j 4 --Wall -Wno-PINCONNECTEMPTY --top-module tv_deflicker_capture --Mdir ./obj_dir_tb_tv_deflicker -o tb_tv_deflicker -CFLAGS "-std=c++17 -O2" tv_deflicker_capture.sv $(RTL)/TV525/rtl/tv_deflicker.sv $(RTL)/TV525/rtl/tv_video_capture.sv tb_tv_deflicker.cpp
	./obj_dir_tb_tv_deflicker/tb_tv_deflicker
.PHONY: tb_tv_frame
tb_tv_frame:
	$V --lint-only --Wall -Wno-PINCONNECTEMPTY -GFILTER_MODE=$(TV_FRAME_FILTER) --top-module tv_frame_pipeline tv_frame_pipeline.sv $(TV525_RTL) $(TV_FRAME_RTL)
	$V --cc --exe --build -j 4 --Wall -Wno-PINCONNECTEMPTY -GFILTER_MODE=$(TV_FRAME_FILTER) --top-module tv_frame_pipeline --Mdir ./obj_dir_tb_tv_frame -o tb_tv_frame -CFLAGS "-std=c++17 -O2 -DTV_FRAME_FILTER=$(TV_FRAME_FILTER)" tv_frame_pipeline.sv $(TV525_RTL) $(TV_FRAME_RTL) tb_tv_frame.cpp
	./obj_dir_tb_tv_frame/tb_tv_frame
.PHONY: tb_tv_ddr_arbiter
tb_tv_ddr_arbiter:
	$V --cc --exe --build -j 4 --Wall --top-module tv_ddr_arbiter --Mdir ./obj_dir_tb_tv_ddr_arbiter -o tb_tv_ddr_arbiter -CFLAGS "-std=c++17 -O2" $(RTL)/tv_ddr_arbiter.sv tb_tv_ddr_arbiter.cpp
	./obj_dir_tb_tv_ddr_arbiter/tb_tv_ddr_arbiter
.PHONY: tb_tv_frame_owner
tb_tv_frame_owner:
	$V --binary --timing -j 4 --Wall -Wno-PINCONNECTEMPTY -Wno-BLKSEQ --top-module tb_tv_frame_owner --Mdir ./obj_dir_tb_tv_frame_owner -o tb_tv_frame_owner tb_tv_frame_owner.sv $(RTL)/TV525/rtl/tv_frame_store.sv
	./obj_dir_tb_tv_frame_owner/tb_tv_frame_owner



.PHONY: tb_tv_v8
tb_tv_v8:
	$V --cc --exe --build -j 4 -Wno-fatal --top-module tv_v8_pipeline --Mdir ./obj_dir_tb_tv_v8 -o tb_tv_v8 -CFLAGS "-std=c++17 -O2" tv_v8_pipeline.sv tv_frame_pipeline.sv $(TV525_RTL) $(TV_FRAME_RTL) $(RTL)/maclc_v8_video.sv $(RTL)/vram_bram.sv $(RTL)/ariel_ramdac.sv tb_tv_v8.cpp
	./obj_dir_tb_tv_v8/tb_tv_v8 $(TV_V8_ARGS)

.PHONY: tb_tv_ddram
tb_tv_ddram:
	$V --cc --exe --build -j 4 --Wall -Wno-PINCONNECTEMPTY --top-module tv_ddram_pipeline --Mdir ./obj_dir_tb_tv_ddram -o tb_tv_ddram -CFLAGS "-std=c++17 -O2" tv_ddram_pipeline.sv $(RTL)/TV525/rtl/tv_ddram_bridge.sv $(RTL)/tv_ddr_arbiter.sv tb_tv_ddram.cpp
	./obj_dir_tb_tv_ddram/tb_tv_ddram

.PHONY: tb_tv525_video
tb_tv525_video:
	$V --cc --exe --build -j 4 --Wall -Wno-PINCONNECTEMPTY --top-module tv525_video --Mdir ./obj_dir_tb_tv525_video -o tb_tv525_video -CFLAGS "-std=c++17 -O2" $(RTL)/TV525/rtl/tv525_video.sv $(RTL)/TV525/rtl/tv525_timing.sv $(RTL)/TV525/rtl/tv_buffered_canvas.sv $(RTL)/TV525/rtl/tv_frame_store.sv $(RTL)/TV525/rtl/tv_video_capture.sv $(RTL)/TV525/rtl/tv_capture_fifo.sv tb_tv525_video.cpp
	./obj_dir_tb_tv525_video/tb_tv525_video

.PHONY: tb_tv_ddram_cdc
tb_tv_ddram_cdc:
	$V --cc --exe --build -j 4 --Wall --top-module tv_ddram_cdc --Mdir ./obj_dir_tb_tv_ddram_cdc -o tb_tv_ddram_cdc -CFLAGS "-std=c++17 -O2" $(RTL)/tv_ddram_cdc.sv tb_tv_ddram_cdc.cpp
	./obj_dir_tb_tv_ddram_cdc/tb_tv_ddram_cdc

# DDR3 framebuffer: real V8 scanout + tv_ddr_arbiter + random-latency DDR3.
.PHONY: tb_vram_ddr3
tb_vram_ddr3:
	$V --binary --timing -j 4 -Wno-fatal -Wno-WIDTH -Wno-PINMISSING --top-module tb_vram_ddr3 --Mdir ./obj_dir_tb_vram_ddr3 -o tb_vram_ddr3 -CFLAGS "-O2" tb_vram_ddr3.sv $(RTL)/vram_ddr3.sv $(RTL)/maclc_v8_video.sv $(RTL)/tv_ddr_arbiter.sv
	./obj_dir_tb_vram_ddr3/tb_vram_ddr3
