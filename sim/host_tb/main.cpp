// SPDX-License-Identifier: GPL-3.0-or-later
//
// arm_host (tb_host.sv) against a model of the ARM: random rings of every command, in sessions that end
// at the ring's tail, are cut off by a new epoch, or by the core's reset. Checked: the board's
// writes one for one and in order, READ's data, a fence written only after everything before it, the
// status words, head and count, the poll's interval, no DDR3 access outside 0x30000000-0x3FFFFFFF, the input
// ring, the OSD's words, the CG ROM in SDRAM.
//
//     scripts/run_verilator.sh host_tb [+seed=N] [+sessions=N] [+lat=N] [+busy=N]
//         [+osd=<file>: the control block as Pinedra Collection's `PND_OSD_MEM=<file> pinedra_osd.py put osd.txt` left it]
#include "Vtb_host.h"
#include "Vtb_host___024root.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <map>
#include <string>
#include <vector>

double sc_time_stamp() { return 0; }
static const uint32_t CTRL = 0x31000000, RING = 0x31800000, DATA = 0x32000000, RBACK = 0x32400000, POLL = 1024;
static std::vector<uint8_t> mem(0x10000000);           // 0x30000000 on
static int errors = 0;
static uint64_t now = 0;
#define FAIL(...) do { if (errors++ < 20) { fprintf(stderr, "clock %llu: ", (unsigned long long)now); fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); } } while (0)
static uint32_t rd32(uint32_t a) { uint32_t v; memcpy(&v, &mem[a - 0x30000000], 4); return v; }
static uint64_t rd64(uint32_t a) { uint64_t v; memcpy(&v, &mem[a - 0x30000000], 8); return v; }
static void wr32(uint32_t a, uint32_t v) { memcpy(&mem[a - 0x30000000], &v, 4); }
static uint32_t rnd(uint32_t n) { return ((uint32_t)rand() << 15 ^ (uint32_t)rand()) % n; }
static uint32_t rnd32() { return (uint32_t)rand() << 30 ^ (uint32_t)rand() << 15 ^ (uint32_t)rand(); }

struct Wr { unsigned sel, addr, be, data; bool operator==(const Wr &o) const { return sel == o.sel && addr == o.addr && be == o.be && data == o.data; } };
static std::deque<Wr> expect;                           // the board's writes to come
static uint64_t taken = 0;                              // ... and those gone in this session
static std::map<uint32_t, std::pair<uint32_t, uint64_t>> fences; // address: value, the writes before it
static std::vector<uint32_t> shram(1 << 14);
static std::map<uint32_t, uint32_t> cgrom;
static bool in_session = false;
static uint64_t last_poll = 0, max_poll = 0, polls = 0;

static Vtb_host *t;
static int lat = 30, busy_pct = 15;
struct Rd { std::vector<uint64_t> d; size_t k = 0; uint64_t ready; };
static std::deque<Rd> rq;
static int w_left = 0; static uint32_t w_a = 0;
static bool hr_p = false; static uint32_t hr_d = 0;
static uint64_t st_seen = 0, st_writes = 0;
static int ready_pct = 80;

static void clock1() {
    // sampled before the edge
    t->hw_ready = (int)rnd(100) < ready_pct && !t->brd_rst;
    t->hr_ready = (int)rnd(100) < ready_pct && !t->brd_rst;
    t->eval();
    bool take = t->hw_take; Wr w{t->hw_sel, t->hw_addr, t->hw_be, t->hw_wdata};
    bool rtake = t->hr_valid && t->hr_ready; uint32_t ra = t->hr_addr;
    bool ddr_we = t->DDRAM_WE && !t->DDRAM_BUSY, ddr_rd = t->DDRAM_RD && !t->DDRAM_BUSY;
    uint32_t a = t->DDRAM_ADDR; unsigned n = t->DDRAM_BURSTCNT; uint64_t din = t->DDRAM_DIN; unsigned be = t->DDRAM_BE;
    if ((ddr_we || ddr_rd) && (a >> 25) != 3) FAIL("DDR3 access at %08X", a * 8);
    t->clk = 1; t->eval(); now++;
    if (take) {
        if (expect.empty()) FAIL("a board write not in the ring: %u %06X %X %08X", w.sel, w.addr, w.be, w.data);
        else {
            if (!(expect.front() == w)) FAIL("board write %u %06X %X %08X, expected %u %06X %X %08X", w.sel, w.addr, w.be, w.data,
                                             expect.front().sel, expect.front().addr, expect.front().be, expect.front().data);
            expect.pop_front();
        }
        taken++;
        if (w.sel == 5) cgrom[w.addr] = w.data;
        if (w.sel == 0) for (int k = 0; k < 4; k++) if (w.be >> k & 1)
            shram[w.addr & 0x3FFF] = (shram[w.addr & 0x3FFF] & ~(0xFFu << 8 * k)) | (w.data & 0xFFu << 8 * k);
    }
    if (ddr_we) {
        uint32_t x = w_left ? w_a : a;
        if (!w_left) w_left = n;
        uint32_t b = x * 8;
        if (b >= 0x30000000 && b < 0x40000000) for (int k = 0; k < 8; k++) if (be >> k & 1) mem[b - 0x30000000 + k] = (uint8_t)(din >> 8 * k);
        w_a = x + 1; w_left--;
        for (int h = 0; h < 2; h++) if (be >> (4 * h) & 1) {
            auto f = fences.find(b + 4 * h);
            if (f == fences.end()) continue;
            if (rd32(f->first) != f->second.first) FAIL("fence %08X: %08X, expected %08X", f->first, rd32(f->first), f->second.first);
            if (taken < f->second.second) FAIL("fence %08X after %llu of %llu writes", f->first, (unsigned long long)taken, (unsigned long long)f->second.second);
            fences.erase(f);
        }
        if (b == CTRL + 0x8000) { st_seen = din; st_writes++; }
    }
    if (ddr_rd) {
        Rd r; r.ready = now + lat + rnd(lat + 1);
        for (unsigned k = 0; k < n; k++) r.d.push_back((a >> 25) == 3 ? rd64((a + k) * 8) : 0);
        rq.push_back(std::move(r));
        if (a * 8 == CTRL + 0x20) { if (last_poll && in_session) { if (now - last_poll > POLL + 400) FAIL("%llu clocks since the last poll", (unsigned long long)(now - last_poll)); max_poll = std::max(max_poll, now - last_poll); } last_poll = now; polls++; }
    }
    t->DDRAM_DOUT_READY = 0;
    if (!rq.empty() && rq.front().ready <= now) {
        t->DDRAM_DOUT_READY = 1; t->DDRAM_DOUT = rq.front().d[rq.front().k++];
        if (rq.front().k == rq.front().d.size()) rq.pop_front();
    }
    t->DDRAM_BUSY = (int)rnd(100) < busy_pct;
    t->hr_rvalid = hr_p; t->hr_rdata = hr_d;             // the board's: the clock after the read is taken
    hr_p = false;
    if (rtake) { t->hr_rvalid = 1; t->hr_rdata = shram[ra]; }
    if (rnd(700) == 0) { t->st_comm = rnd32(); t->st_dsp_wr++; }
    if (rnd(5000) == 0) t->st_swaps++;
    t->eval(); t->clk = 0; t->eval();
}
template <class F> static bool until(F f, uint64_t limit, const char *what) {
    uint64_t e = now + limit;
    while (!f()) { clock1(); if (now > e) { FAIL("no %s in %llu clocks", what, (unsigned long long)limit); return false; } }
    return true;
}

// Main's side: a command, then a word a strobe
static uint16_t io_word(uint16_t v) {
    t->io_din = v; for (int k = 0; k < 3; k++) clock1();
    t->io_strobe = 1; clock1(); t->io_strobe = 0;
    for (int k = 0; k < 3; k++) clock1();
    return t->io_dout;
}
static uint16_t io_cmd(uint16_t cmd) { t->io_enable = 1; io_word(cmd); uint16_t v = io_word(0); t->io_enable = 0; for (int k = 0; k < 4; k++) clock1(); return v; }
static std::string menu() {
    std::string s; t->io_enable = 1; io_word(0x14);
    for (int i = 0; i < 1100; i++) { uint16_t v = io_word(0); if (!v) break; if (v > 255) FAIL("menu character %d is %04X", i, v); s += (char)v; }
    t->io_enable = 0; for (int k = 0; k < 4; k++) clock1();
    return s;
}
static std::string menu_head() { std::string s = "Test;;-;R[63],Quit;h0H1-"; s.resize(95, '.'); return s + ";"; }
static std::string lines(int len) { std::string s; for (int i = 0; i < len; i++) s += (char)(33 + rnd(94)); return s; }
static void put_lines(const std::string &s) { for (int i = 0; i < 928; i++) { wr32(CTRL + 0x3000 + 8 * i, rnd32() << 8 | (i < (int)s.size() ? (uint8_t)s[i] : 0)); wr32(CTRL + 0x3004 + 8 * i, rnd32()); } }
static void number(uint8_t n) { wr32(CTRL + 0x60, (rd32(CTRL + 0x60) & 0xFFFF) | n << 16); }
static void is_menu(const std::string &tail, const char *what) { std::string m = menu(), w = menu_head() + tail; if (m != w) FAIL("the menu text %s: %zu characters, expected %zu: %.140s", what, m.size(), w.size(), m.c_str()); }

// the ARM's side of a session
struct Arm {
    uint32_t size = 1024, tail = 0, epoch = 0, cmds = 0, data = 0, reads = 0, fence_n = 0;
    uint64_t made = 0;                                  // board writes put in the ring
    std::vector<uint32_t> sh;                           // the shared RAM as the ring leaves it
    struct Back { uint32_t a; std::vector<uint32_t> v; };
    std::vector<Back> back;
    void put(uint32_t w) { wr32(RING + 4 * tail, w); tail = (tail + 1) % size; }
    uint32_t room() { return (rd32(CTRL + 0x38) - tail - 1) & (size - 1); }
    uint32_t last0 = 0;                                 // the shared RAM word written last
    uint32_t comms = 0;                                 // COMM writes
    void write(Wr w) { expect.push_back(w); made++; comms += w.sel == 1; if (w.sel == 0) last0 = w.addr; if (w.sel == 0) for (int k = 0; k < 4; k++) if (w.be >> k & 1)
        sh[w.addr & 0x3FFF] = (sh[w.addr & 0x3FFF] & ~(0xFFu << 8 * k)) | (w.data & 0xFFu << 8 * k); }
    void ring() { wr32(CTRL + 0x30, epoch << 20 | tail); }
    void start(uint32_t sz) {
        size = sz; tail = cmds = comms = 0; made = taken = 0; epoch = (epoch + 1) & 0xFFF; sh = shram; back.clear();
        wr32(CTRL + 0x20, RING); wr32(CTRL + 0x24, size); ring();
    }
    bool wrap = false;                                  // commands go across the ring's end (the ARM's never do)
    void begin(uint32_t n) { if (!wrap && tail + n > size) while (tail) { put(0); cmds++; } cmds++; }
    // k: 0-44 WRITE, 45-69 COPY, 70-79 READ, 80-89 FENCE, 90-99 NOP
    void command() { command(rnd(100)); }
    void command(unsigned k) {
        if (k < 45) {
            unsigned sel = rnd(5), be = 1 + rnd(15); uint32_t ad = rnd(1 << 14), d = rnd32();
            if (rnd(4) == 0) { sel = 1; ad = 0; }
            begin(3); put(0x81u << 24 | sel << 20 | be << 16); put(ad * 4); put(d); write({sel, ad, be, d});
        } else if (k < 70) {
            static const unsigned tg[4] = {0, 3, 4, 5};
            unsigned sel = tg[rnd(4)]; uint32_t n = rnd(8) ? rnd(40) : rnd(600), ad = rnd((1 << 14) - 600);
            if (data + 4 * n + 8 > 0x100000) data = 0;
            if (sel == 5) ad += rnd(1 << 21);
            begin(4); put(0x80u << 24 | sel << 16); put(ad * 4); put(DATA + data); put(n);
            for (uint32_t i = 0; i < n; i++) {
                uint32_t v = rnd32(); wr32(DATA + data + 4 * i, v); write({sel, ad + i, 15, v});
            }
            data = (data + 4 * n + 7) & ~7u;
        } else if (k < 80) {
            uint32_t n = rnd(4) ? rnd(6) : rnd(60), ad = rnd((1 << 14) - 60);
            if (rnd(2) && last0 < (1 << 14) - 60) ad = last0;  // a READ must wait for the write before it
            if (reads + 4 * n + 8 > 0x80000) reads = 0;
            begin(4); put(0x82u << 24); put(ad * 4); put(RBACK + reads); put(n);
            Back b; b.a = RBACK + reads; b.v.assign(sh.begin() + ad, sh.begin() + ad + n);
            for (uint32_t i = 0; i < n; i++) wr32(b.a + 4 * i, ~b.v[i]);
            back.push_back(b);
            reads = (reads + 4 * n + 7) & ~7u;
        } else if (k < 90) {
            uint32_t ad = CTRL + 0x1000 + 0x100 + 4 * (fence_n++ % 512), v = rnd32();
            while (fences.count(ad)) ad = CTRL + 0x1100 + 4 * (fence_n++ % 512);
            begin(3); put(0x05u << 24); put(ad); put(v); fences[ad] = {v, made};
        } else { begin(1); put(0); }
    }
};

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    auto arg = [&](const char *n, int d) { const char *s = Verilated::commandArgsPlusMatch(n); return s && *s ? atoi(strchr(s, '=') + 1) : d; };
    int seed = arg("seed=", 1), sessions = arg("sessions=", 40);
    lat = arg("lat=", 30); busy_pct = arg("busy=", 15);
    srand(seed);
    t = new Vtb_host;
    for (auto &b : mem) b = (uint8_t)rand();
    // what an earlier core left: a tail, an epoch, OSD words with their tags, lines with a number
    wr32(CTRL + 0x60, 0x09FFFF); wr32(CTRL + 0x64, 0x45444948); wr32(CTRL + 0x68, 0xFFFFFFFF); wr32(CTRL + 0x6C, 0x444C4F48);
    t->rst = 1; t->restart = 1; t->status = 0; t->traffic = 1;
    for (int i = 0; i < 20; i++) clock1();
    t->rst = 0;
    for (int i = 0; i < 300; i++) clock1();
    if (rd32(CTRL + 0x10) == 0x544E4850) FAIL("the core's words are written while it is held in reset");
    t->restart = 0;
    Arm arm;
    arm.epoch = rd32(CTRL + 0x30) >> 20;
    auto up = [&]() {
        until([&] { return rd32(CTRL + 0x10) == 0x544E4850 && rd32(CTRL + 0x3C) == 0xFFFFFFFF; }, 20000, "identity");
        if (rd32(CTRL + 0x14) != 1 || rd64(CTRL + 0xC0) != 0x544E485000010016ull || rd64(CTRL + 0x58) != 0x10000ull || rd64(CTRL + 0x8010) != 7ull << 32 || rd64(CTRL + 0x8018) != 0 || t->weave || rd64(CTRL + 0x18) != 0)
            FAIL("identity words");
    };
    up();
    if (rd64(CTRL + 0x60) || rd64(CTRL + 0x68)) FAIL("OSD words kept");
    for (int i = 0; i < 5000; i++) clock1();             // the old epoch's ring is left alone (expect is empty)
    if (t->osd_hide) FAIL("an earlier core's lines hidden");
    if (t->weave) FAIL("weave before the ARM says so");
    wr32(CTRL + 0x8018, 2 | rnd(2)); until([&] { return t->weave; }, 3000, "weave");
    wr32(CTRL + 0x8018, 1); until([&] { return !t->weave; }, 3000, "bob, with bit 0");
    wr32(CTRL + 0x8018, 2 | rnd(2)); until([&] { return t->weave; }, 3000, "weave");
    wr32(CTRL + 0x60, 0x0005); wr32(CTRL + 0x64, 0x45444948);
    // options held: bits 6:1 at 0x2A; hps_io's answer is the option word taking opt_new
    wr32(CTRL + 0x68, 0x007E002A); wr32(CTRL + 0x6C, 0x444C4F48); t->status = 0x100000001000ull;
    until([&] { return t->opt_set; }, 5000, "option request");
    if (t->opt_new != 0x102A) FAIL("held options %04X", t->opt_new);
    if (t->ar_held) FAIL("Aspect ratio held without bit 7");
    t->status = (t->status & ~0xFFFFull) | t->opt_new;
    // Aspect ratio, bit 7, as the daemon holds it: full screen, original, and without the tag not held
    wr32(CTRL + 0x68, 0x00FE00AA); until([&] { return t->ar_held && t->ar_full; }, 5000, "full screen held");
    until([&] { return t->opt_set; }, 5000, "option request for bit 7"); t->status = (t->status & ~0xFFFFull) | t->opt_new;
    wr32(CTRL + 0x68, 0x00FE002A); until([&] { return t->ar_held && !t->ar_full; }, 5000, "original held");
    until([&] { return t->opt_set; }, 5000, "option request for bit 7 at 0"); t->status = (t->status & ~0xFFFFull) | t->opt_new;
    wr32(CTRL + 0x6C, 0); until([&] { return !t->ar_held; }, 5000, "Aspect ratio let go");
    wr32(CTRL + 0x6C, 0x444C4F48);

    // a program's OSD lines
    const std::string own = "O[25],Own,A,B;V,v1;";
    const uint64_t COPY = 58 * (POLL + 400) + 4000;     // clocks a copy may take
    auto wait = [&](uint64_t n) { while (n--) clock1(); };
    is_menu(own, "after a load, an earlier core's lines in memory");
    if (io_cmd(0x2E) != 5) FAIL("hps_io's own answers: the menu mask");
    std::string a = lines(700), b = lines(927), c = lines(3);
    put_lines(a); wait(5000); is_menu(own, "before the number");
    number(1); wait(COPY); is_menu(a, "with a program's lines");
    if (t->osd_hide != 5) FAIL("the hidden lines after a number");
    put_lines(b); wait(COPY); is_menu(a, "with the same number");
    number(2); wait(COPY); is_menu(b, "of 927 characters");
    put_lines(c); number(3); wait(20 * POLL + rnd(3000)); put_lines(a); number(4); wait(COPY); is_menu(a, "with a new number during a copy");
    put_lines(c); number(0); wait(COPY); is_menu(a, "with number 0");
    wr32(CTRL + 0x64, 0); number(5); wait(COPY); is_menu(a, "with no tag");
    number(0); wr32(CTRL + 0x64, 0x45444948); wait(5000);
    number(6); wait(20 * POLL); number(0); wait(COPY); is_menu(c, "with a 0 during the copy");
    std::string now_lines = c; uint8_t num = 6; unsigned copies = 6;

    if (const char *f = Verilated::commandArgsPlusMatch("osd="); f && *f) {
        std::vector<uint8_t> m(0x5000); FILE *h = fopen(strchr(f, '=') + 1, "rb");
        if (!h || fread(m.data(), 1, m.size(), h) != m.size()) { fprintf(stderr, "%s: not a control block\n", f); return 1; }
        fclose(h);
        memcpy(&mem[CTRL + 0x3000 - 0x30000000], &m[0x3000], 928 * 8);
        now_lines.clear(); for (int i = 0; i < 928 && m[0x3000 + 8 * i]; i++) now_lines += (char)m[0x3000 + 8 * i];
        if (now_lines.empty()) FAIL("no lines in %s", f);
        num = m[0x62] == num ? num + 1 : m[0x62]; number(num); wait(COPY); is_menu(now_lines, "of pinedra_osd.py"); copies++;
        printf("%s\n", menu().c_str());
    }

    unsigned edge_n = 0;
    uint64_t total = 0, aborts = 0, resets = 0, stops = 0, cmds = 0;
    for (int s = 0; s < sessions; s++) {
        t->traffic = rnd(2); ready_pct = rnd(3) ? 80 : 25;
        expect.clear(); fences.clear();
        arm.wrap = rnd(4) == 0;
        arm.start(16u << (rnd(3) ? 4 + rnd(8) : 2));
        if (!until([&] { return rd32(CTRL + 0x3C) == arm.epoch; }, 20000, "epoch acknowledged")) break;
        if ((uint32_t)(st_seen >> 48) != 0) FAIL("COMM count %u at the session's start", (unsigned)(st_seen >> 48));
        in_session = true; last_poll = 0;
        int end = rnd(6), n = 20 + rnd(400);            // 0 a new epoch cuts it off, 1 the core's reset, 2 an unknown command
        for (int i = 0; i < n; i++) {
            if (arm.room() < 12) arm.ring();
            if (!until([&] { return arm.room() >= 12; }, 400000, "room")) break;
            arm.command();
            if (rnd(4) == 0) { arm.ring(); for (int k = rnd(rnd(8) ? 50 : 3000); k > 0; k--) clock1(); }
        }
        cmds += arm.cmds;
        if (end == 2) { arm.ring(); until([&] { return arm.room() >= 8; }, 400000, "room"); arm.put(0x03000000 + rnd(1000)); arm.put(0x81100000); arm.put(0); arm.put(0xBAD); }
        arm.ring();
        // lines while the ring works; a session cut off or a reset may fall into the copy
        bool copy = rnd(2);
        if (copy) { now_lines = lines(rnd(928)); put_lines(now_lines); num = num % 255 + 1; number(num); copies++; }
        if (end == 0 || end == 1) {
            for (int k = rnd(3000); k > 0; k--) clock1();
            in_session = false;
            total += taken;
            if (end == 1) {
                resets++;
                t->restart = 1; t->status |= 1;
                until([&] { return t->brd_rst; }, 20000, "board reset");
                expect.clear(); fences.clear();
                for (int k = rnd(500); k > 0; k--) clock1();
                t->restart = 0; t->status &= ~1ull;
                wr32(CTRL + 0x10, 0);
                up();
                for (int k = 0; k < 4000; k++) clock1();  // the old epoch is not taken up again
                if (rd32(CTRL + 0x3C) != 0xFFFFFFFF) FAIL("a session after the reset");
                if (t->osd_hide != 5) FAIL("the hidden lines lost in the reset");
                if (t->weave) FAIL("weave after the reset");
                wr32(CTRL + 0x8018, 3); until([&] { return t->weave; }, COPY, "weave after the reset");
            } else {
                aborts++;
                // the old session's writes may go on until the board's reset
                uint32_t old = arm.epoch; arm.epoch = (old + 1) & 0xFFF; arm.tail = 0; arm.ring();
                until([&] { return t->brd_rst; }, 20000, "board reset");
                expect.clear(); fences.clear(); arm.epoch = (old + 1) & 0xFFF;
                until([&] { return rd32(CTRL + 0x3C) == arm.epoch; }, 20000, "the cut session's epoch");
                if (!t->weave || !(rd32(CTRL + 0x8018) & 2)) FAIL("weave lost with a new session");
            }
            continue;
        }
        uint32_t want = end == 2 ? (arm.tail + arm.size - 3) % arm.size : arm.tail;
        until([&] { return rd32(CTRL + 0x38) == want && expect.empty() && fences.empty(); }, 800000, "the ring's end");
        for (int k = 0; k < 3000; k++) clock1();
        in_session = false; total += taken;
        if (rd32(CTRL + 0x38) != want) FAIL("head %u, expected %u", rd32(CTRL + 0x38), want);
        if (rd32(CTRL + 0x18) != arm.cmds || rd32(CTRL + 0x1C) != (end == 2 ? 2u : 0u)) FAIL("%u commands (%X), expected %u", rd32(CTRL + 0x18), rd32(CTRL + 0x1C), arm.cmds);
        if (end == 2) stops++;
        // only the last of the read-backs still stand if the area went round: the others were checked by address
        std::map<uint32_t, uint32_t> last;
        for (auto &b : arm.back) for (size_t i = 0; i < b.v.size(); i++) last[b.a + 4 * i] = b.v[i];
        for (auto &x : last) if (rd32(x.first) != x.second) FAIL("READ at %08X: %08X, expected %08X", x.first, rd32(x.first), x.second);
        until([&] { return (uint32_t)st_seen == t->st_comm && (uint16_t)(st_seen >> 32) == t->st_dsp_wr && (uint16_t)(st_seen >> 48) == (uint16_t)arm.comms; }, 1000, "status word");
    }
    // every command with 1 to 12 words left before the ring's end, NOPs filling what is too short for
    // it, rung with the words before it and on their own
    {
        t->traffic = 1; ready_pct = 80; expect.clear(); fences.clear(); arm.wrap = false;
        arm.start(64);
        until([&] { return rd32(CTRL + 0x3C) == arm.epoch; }, 20000, "epoch acknowledged");
        in_session = true; last_poll = 0;
        auto drained = [&] { return rd32(CTRL + 0x38) == arm.tail && expect.empty() && fences.empty(); };
        static const unsigned kind[5] = {0, 45, 70, 80, 90};
        for (int split = 0; split < 2; split++) for (unsigned left = 1; left <= 12; left++) for (int c = 0; c < 5; c++) {
            while (arm.tail != 64 - left) { arm.begin(1); arm.put(0); if (arm.room() < 12) { arm.ring(); until(drained, 20000, "NOPs"); } }
            if (split) { arm.ring(); until(drained, 20000, "NOPs"); }
            size_t nb = arm.back.size();
            arm.command(kind[c]);
            arm.command(80);
            arm.ring();
            until(drained, 100000, "the command at the ring's end");
            for (int k = 0; k < 200; k++) clock1();
            if (rd32(CTRL + 0x18) != arm.cmds || rd32(CTRL + 0x1C)) FAIL("%u words left, command %d: %u commands (%X), expected %u", left, c, rd32(CTRL + 0x18), rd32(CTRL + 0x1C), arm.cmds);
            for (; nb < arm.back.size(); nb++) for (size_t i = 0; i < arm.back[nb].v.size(); i++)
                if (rd32(arm.back[nb].a + 4 * (uint32_t)i) != arm.back[nb].v[i]) FAIL("%u words left: READ word %zu", left, i);
            edge_n++;
        }
        in_session = false; cmds += arm.cmds; total += taken;
    }
    is_menu(now_lines, "after the sessions");
    // the CG ROM in the chip
    int cg_bad = 0;
    for (int k = 0; k < 2000; k++) clock1();
    for (auto &x : cgrom) {
        uint32_t v = 0;
        for (int h = 0; h < 2; h++) {
            uint32_t H = 0x1400000 + 2 * x.first + h;
            uint32_t idx = ((H >> 22) & 3) << 23 | ((H >> 9) & 0x1FFF) << 10 | ((H >> 24) & 1) << 9 | (H & 0x1FF);
            auto &m = (H >> 25) ? t->rootp->tb_host__DOT__chip__DOT__u_c1__DOT__mem : t->rootp->tb_host__DOT__chip__DOT__u_c0__DOT__mem;
            v = v << 16 | m[idx];
        }
        if (v != x.second) cg_bad++;
    }
    // the input ring: a key, both pads, the options, a pulsed line, the display word
    uint32_t n0 = rd32(CTRL + 0x2000); if (n0 > 100000) n0 = 0;
    uint32_t trig = rd32(CTRL + 0x201C);
    t->ps2_key ^= 0x600 | 0x16; for (int k = 0; k < 400; k++) clock1();
    t->joy0 = 0x810; for (int k = 0; k < 400; k++) clock1();
    t->joy1 = 0x021; for (int k = 0; k < 400; k++) clock1();
    t->status |= 1ull << 25; for (int k = 0; k < 10; k++) clock1();
    t->status |= 3ull << 62; for (int k = 0; k < 100; k++) clock1();
    t->status &= ~(3ull << 62); for (int k = 0; k < 600; k++) clock1();
    uint32_t v0 = rd32(CTRL + 0x2008);
    t->fb_shown = 0x3F430000;
    for (int v = 0; v < 3; v++) { t->vblank = 1; for (int k = 0; k < 500; k++) clock1(); t->vblank = 0; for (int k = 0; k < 500; k++) clock1(); }
    uint32_t n1 = rd32(CTRL + 0x2000);
    static const uint64_t ev[3] = {1ull << 44 | 0x216, 3ull << 44 | 0x810, 5ull << 44 | 0x021};
    if (n1 != n0 + 3) FAIL("%u input events, expected 3", n1 - n0);
    for (int i = 0; i < 3; i++) {
        uint64_t e = rd64(CTRL + 0x2800 + 8 * ((n0 + i) & 255)), x = ev[i] | (uint64_t)((n0 + i) & 0xFFFF) << 48;
        if (e != x) FAIL("input event %d: %016llX, expected %016llX", i, (unsigned long long)e, (unsigned long long)x);
    }
    if (rd64(CTRL + 0x2010) != t->status) FAIL("option word");
    if ((rd32(CTRL + 0x201C) ^ trig) != 0xC0000000) FAIL("pulsed lines");
    if (rd32(CTRL + 0x200C) != 0x3F430000 || rd32(CTRL + 0x2008) != 3) FAIL("display word %08X %08X (was %08X)", rd32(CTRL + 0x200C), rd32(CTRL + 0x2008), v0);
    // a swap between vblanks: the buffer changes, the count does not
    t->fb_shown = 0x3F400000; for (int k = 0; k < 500; k++) clock1();
    if (rd32(CTRL + 0x200C) != 0x3F400000 || rd32(CTRL + 0x2008) != 3) FAIL("display word after a swap %08X %08X", rd32(CTRL + 0x200C), rd32(CTRL + 0x2008));
    // player 2: buttons and stick changing in the same clock, in quick runs, with the memory at times shut for
    // longer than the bridge's queue lasts. Player 1's stick fills that queue. The last value of each must arrive
    unsigned pad_n = 0; uint32_t last5 = t->joy1, last6 = t->joy1_l;
    for (int r = 0; r < 300; r++) {
        uint32_t a0 = rd32(CTRL + 0x2000); int keep = busy_pct;
        if (rnd(3) == 0) busy_pct = 100;
        uint32_t want5 = t->joy1, want6 = t->joy1_l;
        for (int k = 1 + rnd(6); k > 0; k--) {
            t->joy1 = want5 = want5 ^ (1u << rnd(12)); t->joy1_l = want6 = (want6 + 1 + rnd(0xFFFE)) & 0xFFFF;
            if (busy_pct == 100) for (int j = 0; j < 20; j++) { t->joy0_l = (t->joy0_l + 1) & 0xFFFF; clock1(); }
            for (int j = rnd(rnd(2) ? 4 : 200); j >= 0; j--) clock1();
        }
        busy_pct = keep; for (int k = 0; k < 4000; k++) clock1();
        uint32_t a1 = rd32(CTRL + 0x2000);
        for (uint32_t i = a0; i != a1; i++) {
            uint64_t e = rd64(CTRL + 0x2800 + 8 * (i & 255));
            if ((e >> 48) != (i & 0xFFFF)) FAIL("input event %u numbered %u", i, (unsigned)(e >> 48));
            unsigned ty = e >> 44 & 15;
            if (ty == 5) { last5 = (uint32_t)e; pad_n++; }
            else if (ty == 6) { last6 = (uint32_t)e; pad_n++; }
            else if (ty != 4) FAIL("input event of type %u", ty);
        }
        if (last5 != want5 || last6 != want6) FAIL("player 2: buttons %08X, expected %08X; stick %08X, expected %08X", last5, want5, last6, want6);
    }
    if (cg_bad) FAIL("%d CG ROM words wrong in SDRAM", cg_bad);
    if (cgrom.empty()) FAIL("no CG ROM word copied");
    printf("%d sessions (%llu cut off, %llu resets, %llu stopped at an unknown command), %llu commands, %llu board writes, %zu CG ROM words, "
           "%u commands at the ring's end, %u events of player 2's, %u copies of a program's OSD lines, %llu status words, polls at most %llu clocks apart, %llu clocks; %d errors\n%s\n", sessions, (unsigned long long)aborts,
           (unsigned long long)resets, (unsigned long long)stops, (unsigned long long)cmds, (unsigned long long)total, cgrom.size(), edge_n, pad_n, copies,
           (unsigned long long)st_writes, (unsigned long long)max_poll, (unsigned long long)now, errors, errors ? "FAIL" : "PASS");
    return errors != 0;
}
