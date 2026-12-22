#include "Viie_sim.h"
#include "verilated_save.h"
#include <array>
#include <cstdio>
#include <fstream>
#include <iostream>
#include <sstream>
#include <stdexcept>
#include <vector>

using namespace std;
constexpr uint64_t khz = 32500;
static Viie_sim m;
static uint8_t ram[262144], disk[234496];
static uint8_t saved[5]; // A, X, Y, P, S at $C078-$C07C
static uint64_t ticks;
static uint32_t delay, words, phase, base;
static bool reading, last_q7;
static int stop_pc;
static bool stopped;
static bool fast;
static unsigned polls;
static array<string, 4096> history;
static unsigned fetches;

static void dump() {
    ofstream("ram.out", ios::binary).write((char*)ram, sizeof ram);
    ofstream trace("history.txt");
    for (unsigned i = 0; i < history.size(); ++i)
        trace << history[(fetches + i) % history.size()];
    for (int row = 0; row < 24; ++row) {
        int base = 0x400 + (row % 8) * 128 + (row / 8) * 40;
        for (int col = 0; col < 40; ++col) {
            int c = ram[base + col] & 127;
            putchar(c < 32 ? c + 64 : c == 127 ? ' ' : c);
        }
        puts("");
    }
}

static void event(const char* name) {
    printf("%7.2f ms %-10s pc=%04x bus=%04x data=%02x qt=%d motor=%d sw=%02x\n",
           double(ticks) / khz, name, m.instruction_address, m.cpu_address, m.data,
           m.qtrack, m.motor, m.switches);
}

static void tick() {
    m.clk = 0;
    m.eval();
    if (m.fault || m.boundary || m.rsp_error)
        throw runtime_error("card or host fault");
    if (m.complete && m.sync) {
        if (!fast) {
            char buf[100];
            snprintf(buf, sizeof buf, "%llu %04x %02x A=%02x X=%02x Y=%02x S=%02x P=%02x\n",
                     (unsigned long long)ticks, m.cpu_address, m.data, m.a, m.x, m.y, m.s, m.p);
            history[fetches++ % history.size()] = buf;
        }
        if (m.cpu_address == 0x801) event("boot");
        if (m.cpu_address == stop_pc) stopped = true;
    }
    if (m.complete && m.cpu_address == 0xc000 && !m.writing) {
        if (m.key_pending) event("key read");
        else if (fast && ++polls >= 128) stopped = true;
    }
    if (m.q7 != last_q7) {
        event(m.q7 ? "write mode" : "read mode");
        last_q7 = m.q7;
    }
    bool accept = m.mem_valid && !m.mem_rsp_valid;
    bool release = m.mem_rsp_valid && m.mem_rsp_ready;
    int addr = m.mem_addr * 2;
    int value = m.mem_wdata;
    bool write = m.mem_write;
    int out = m.disk_out & 65535;
    m.clk = 1;
    m.eval();
    if (release) m.mem_rsp_valid = 0;
    if (accept) {
        m.mem_rdata = ram[addr] | (ram[addr + 1] << 8);
        if (write) {
            ram[addr] = value;
            ram[addr + 1] = value >> 8;
        }
        m.mem_rsp_valid = 1;
    }
    // Match tb_iwm_backend: wait for the block count, then 12 clocks per word.
    if (m.ack) {
        if (++phase == 12) {
            if (!reading) {
                disk[base] = out;
                disk[base + 1] = out >> 8;
            }
            phase = 0;
            base += 2;
            ++m.index;
            if (!--words) m.ack = 0;
        }
    } else if (m.rd || m.wr) {
        if (++delay == 40) {
            delay = 0;
            reading = m.rd;
            words = reading ? ((m.count & 63) + 1) * 256 : 256;
            if ((uint32_t)m.lba * 512ULL + words * 2 > sizeof disk || (m.wr && m.readonly))
                throw runtime_error("invalid SD request");
            base = uint32_t(m.lba) * 512;
            m.index = 0;
            m.ack = 1;
            if (!reading) event("SD write");
        }
    } else delay = 0;
    m.strobe = m.ack && reading && phase == 1;
    if (m.ack && reading) m.disk_in = disk[base] | (disk[base + 1] << 8);
    if (++ticks % (khz * 250) == 0) event("progress");
}

static void host(int offset, int value) {
    auto limit = ticks + khz;
    m.req_valid = 1;
    m.req_offset = offset;
    m.req_wdata = value;
    do {
        m.clk = 0;
        m.eval();
        bool ready = m.req_ready;
        tick();
        if (ready) break;
        if (ticks >= limit) throw runtime_error("host busy");
    } while (true);
    m.req_valid = 0;
    while (!m.rsp_valid) {
        tick();
        if (ticks >= limit) throw runtime_error("host timeout");
    }
    tick();
}

using Keys = vector<pair<uint64_t, int>>;

static void monitor_service(int addr) {
    int index = addr - 0xc078;
    if (m.capture_status == 0xe1 && index < 5) {
        host(0x19, saved[index]);
        return;
    }
    if (m.capture_status != 0xe0 || !m.writing)
        throw runtime_error("unexpected monitor access");
    if (index < 5) {
        saved[index] = m.data;
    } else {
        event("service");
        if (m.data == 1) {
            // Silent bell: acknowledge without changing saved registers.
            host(0x0c, 0);
            return;
        }
        if (m.data != 6) throw runtime_error("unsupported monitor service");
        // CODE 5/6 $1F38: translate Delete and flag right arrow for the monitor.
        if (saved[0] == 0xff) saved[0] = 0x88;
        saved[3] = (saved[3] & 0xfd) | (saved[0] == 0x95 ? 2 : 0);
    }
    host(0x0c, 0);
}

static void run(uint64_t end, const Keys& input) {
    size_t next = 0;
    while (ticks < end && !stopped) {
        if (m.capture_valid) {
            int addr = m.capture_address;
            if (addr >= 0xc078 && addr <= 0xc07d) {
                monitor_service(addr);
                continue;
            }
            if (m.capture_status == 0x80 || addr == 0xc0e8 || addr == 0xc0e9) {
                event(m.capture_status == 0x80 ? "reset" : "motor");
                host(32, addr == 0xc0e9 ? 0xb8 : 0xa8);
            } else if (addr >= 0xc100 || (addr >= 0xc000 && m.capture_status != 8 && m.capture_status != 0xe0))
                throw runtime_error("unhandled host service");
            host(12, 0);
        } else if (next < input.size() && ticks >= input[next].first && !m.key_pending) {
            host(24, input[next++].second | 128);
            event("key sent");
        } else tick();
    }
}

static void save(const char* path) {
    VerilatedSave out;
    out.open(path);
    if (!out.isOpen()) throw runtime_error("cannot save checkpoint");
    out << ticks << delay << words << phase << base << reading << last_q7 << m;
    out.write(ram, sizeof ram);
    out.write(disk, sizeof disk);
    out.write(saved, sizeof saved);
    out.close();
}

// One request per frame. Keep the RTL's stdout separate from the binary display.
static void interactive(FILE* frames, const char* path) {
    if (!frames) throw runtime_error("cannot open display pipe");
    int ms, key, turbo, snapshot;
    while (cin >> ms >> key >> turbo >> snapshot) {
        if (turbo && !fast) history.fill("");
        fast = turbo;
        polls = 0;
        if (key >= 0 && !m.key_pending) host(24, key | 128);
        run(ticks + ms * khz, {});
        if (snapshot) {
            save(path);
            dump();
        }
        fprintf(frames, "%llu %d %d %d %d %d %d %d %d %d %d %d %d\n",
                (unsigned long long)ticks, m.instruction_address, m.a, m.x, m.y, m.s, m.p,
                m.qtrack, m.motor, m.q7, m.switches, m.key_pending, polls >= 128 ? 2 : int(stopped));
        fwrite(ram, 1, 0x6000, frames);
        fflush(frames);
        stopped = false;
    }
}

int main(int argc, char** argv) try {
    if (argc != 7 && argc != 8) return 2;
    setbuf(stdout, nullptr);
    uint64_t end = stoull(argv[1]) * khz;
    m.readonly = !stoi(argv[2]);
    stop_pc = stoi(argv[6], nullptr, 16);
    istringstream keys(argv[3]);
    Keys input;
    for (string key; getline(keys, key, ','); ) {
        auto split = key.find(':');
        input.emplace_back(stoull(key.substr(0, split)) * khz, stoi(key.substr(split + 1), nullptr, 16));
    }
    if (!ifstream("ram.bin", ios::binary).read((char*)ram, sizeof ram) ||
        !ifstream("disk.bin", ios::binary).read((char*)disk, sizeof disk))
        throw runtime_error("missing RAM or disk");
    if (*argv[4]) {
        VerilatedRestore in;
        in.open(argv[4]);
        if (!in.isOpen()) throw runtime_error("cannot open checkpoint");
        in >> ticks >> delay >> words >> phase >> base >> reading >> last_q7 >> m;
        in.read(ram, sizeof ram);
        in.read(disk, sizeof disk);
        in.read(saved, sizeof saved);
        in.close();
        end += ticks;
        for (auto& key : input) key.first += ticks;
    } else {
        m.cold_reset = 1;
        while (ticks < 100) tick();
        m.cold_reset = 0;
        while (ticks < 200) tick();
        m.mount = 1;
        while (ticks < 210) tick();
        m.mount = 0;
        while (!m.mounted && ticks < end) tick();
        if (!m.mounted) throw runtime_error("mount timeout");
        m.por_n = 1;
        host(33, 0x20);
        host(32, 0x80);
    }
    if (argc == 8) {
        interactive(fdopen(stoi(argv[7]), "wb"), argv[5]);
        m.final();
        return 0;
    }
    run(end, input);
    if (*argv[5]) save(argv[5]);
    event(stopped ? "break" : "end");
    dump();
    m.final();
    return 0;
} catch (const exception& e) {
    event(e.what());
    printf("capture=%02x address=%04x\n", m.capture_status, m.capture_address);
    dump();
    return 1;
}
