#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 bender
#
# Packs the 64 KB Socket 7 SeaBIOS system ROM (256 KB fw/roms/boot0.rom) into
# rtl/chipset/seabios_bios_rom.sv's 29 Cyclone V M10Ks (7 x 1024x40 + 1 x 1024x10)
# using Beam-DP LZSS-16 and verifies bit-exact RTL decompression.

import pathlib
import re
import subprocess
import sys
import tempfile

C_PACKER = r"""
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MAX_ROM 262144
#define BEAM_W  16

typedef struct {
    int cost;
    uint16_t last_d;
    int prev_i;
    int prev_slot;
    uint8_t is_match;
    uint8_t lit_or_len;
    uint32_t dist;
} state_t;

static inline int lcost(int ml) {
    return (ml <= 5) ? 4 : ((ml <= 21) ? 7 : 10);
}
static inline int dcost(int d) {
    return (d <= 64) ? 8 : ((d <= 2048) ? 13 : 18);
}

static state_t beam[66000][BEAM_W];
static int beam_n[66000];

static void push_state(int idx, int cost, uint16_t ld, int pi, int ps,
                       uint8_t ism, uint8_t val, uint32_t dist) {
    int n = beam_n[idx];
    for (int k = 0; k < n; k++) {
        if (beam[idx][k].last_d == ld) {
            if (cost < beam[idx][k].cost)
                beam[idx][k] = (state_t){cost, ld, pi, ps, ism, val, dist};
            return;
        }
    }
    if (n < BEAM_W) {
        beam[idx][n] = (state_t){cost, ld, pi, ps, ism, val, dist};
        beam_n[idx] = n + 1;
    } else {
        int worst = 0;
        for (int k = 1; k < BEAM_W; k++)
            if (beam[idx][k].cost > beam[idx][worst].cost) worst = k;
        if (cost < beam[idx][worst].cost)
            beam[idx][worst] = (state_t){cost, ld, pi, ps, ism, val, dist};
    }
}

int main(int argc, char **argv) {
    if (argc < 3) return 1;
    FILE *fp = fopen(argv[1], "rb");
    static uint8_t rom[MAX_ROM];
    if (!fp || fread(rom, 1, MAX_ROM, fp) != MAX_ROM) return 1;
    fclose(fp);

    int nz = 0;
    while (nz < MAX_ROM && rom[nz] == 0) nz++;
    int active_start = nz & ~7;
    int N = MAX_ROM - active_start;

    static int head[65536];
    static int prev[MAX_ROM];
    memset(head, -1, sizeof(head));
    for (int i = 0; i < MAX_ROM - 1; i++) {
        int k = ((int)rom[i] << 8) | rom[i + 1];
        prev[i] = head[k];
        head[k] = i;
    }

    beam_n[0] = 0;
    push_state(0, 0, 1, -1, -1, 0, 0, 1);

    for (int off = 0; off < N; off++) {
        int pos = active_start + off;
        int max_l = 149;
        if (pos + max_l > MAX_ROM) max_l = MAX_ROM - pos;

        int b_l[3] = {0, 0, 0};
        int b_d[3] = {0, 0, 0};
        if (max_l >= 2) {
            int k = ((int)rom[pos] << 8) | rom[pos + 1];
            for (int c = head[k]; c >= 0; c = prev[c]) {
                if (c >= pos) continue;
                int d = pos - c;
                if (d > 65536) break;
                int t = (d <= 64) ? 0 : ((d <= 2048) ? 1 : 2);
                if (b_l[t] < max_l && rom[c + b_l[t]] == rom[pos + b_l[t]]) {
                    int ml = 2;
                    while (ml < max_l && rom[c + ml] == rom[pos + ml]) ml++;
                    if (ml > b_l[t]) { b_l[t] = ml; b_d[t] = d; }
                    if (b_l[0] == max_l) break;
                }
            }
        }

        int sn = beam_n[off];
        for (int s = 0; s < sn; s++) {
            state_t cur = beam[off][s];
            push_state(off + 1, cur.cost + 9, cur.last_d, off, s, 0, rom[pos], cur.last_d);
            if (max_l >= 2 && pos >= cur.last_d &&
                rom[pos] == rom[pos - cur.last_d] && rom[pos + 1] == rom[pos - cur.last_d + 1]) {
                int ml = 2;
                while (ml < max_l && rom[pos + ml] == rom[pos - cur.last_d + ml]) ml++;
                int cands[5] = {ml, ml < 5 ? ml : 5, ml < 21 ? ml : 21, 2, 3};
                for (int ci = 0; ci < 5; ci++) {
                    int tl = cands[ci];
                    if (tl >= 2 && tl <= ml)
                        push_state(off + tl, cur.cost + lcost(tl) + 2, cur.last_d, off, s, 1, tl, cur.last_d);
                }
            }
            for (int t = 0; t < 3; t++) {
                int ml = b_l[t], d = b_d[t];
                if (ml < 2) continue;
                int dc = (d == cur.last_d) ? 2 : dcost(d);
                int cands[3] = {ml, ml < 5 ? ml : 5, ml < 21 ? ml : 21};
                for (int ci = 0; ci < 3; ci++) {
                    int tl = cands[ci];
                    if (tl >= 2 && tl <= ml)
                        push_state(off + tl, cur.cost + lcost(tl) + dc, (uint16_t)d, off, s, 1, tl, d);
                }
            }
        }
    }

    int best_s = 0;
    for (int s = 1; s < beam_n[N]; s++)
        if (beam[N][s].cost < beam[N][best_s].cost) best_s = s;

    static state_t seq[66000];
    int seq_n = 0;
    int ci = N, cs = best_s;
    while (ci > 0) {
        seq[seq_n++] = beam[ci][cs];
        int pi = beam[ci][cs].prev_i;
        int ps = beam[ci][cs].prev_slot;
        ci = pi; cs = ps;
    }

    FILE *out = fopen(argv[2], "wb");
    fprintf(out, "%d\n", active_start);
    for (int i = seq_n - 1; i >= 0; i--) {
        state_t tk = seq[i];
        if (!tk.is_match)
            fprintf(out, "L %u\n", tk.lit_or_len);
        else
            fprintf(out, "M %u %u\n", tk.lit_or_len, tk.dist);
    }
    fclose(out);
    int w10 = (beam[N][best_s].cost + 9) / 10;
    fprintf(stderr, "LZSS-16: ACTIVE_START=0x%05X, bits=%d, words10=%d / 29696 (headroom=%d)\n",
            active_start, beam[N][best_s].cost, w10, 29696 - w10);
    return 0;
}
"""


def main() -> None:
    boot0_p = pathlib.Path(sys.argv[1])
    sv_p = pathlib.Path(sys.argv[2])
    ref = boot0_p.read_bytes()
    if len(ref) != 262144:
        raise SystemExit(f"ERROR: expected 262144-byte boot0.rom, got {len(ref)}")

    with tempfile.TemporaryDirectory() as td:
        c_p = pathlib.Path(td) / "lz.c"
        b_p = pathlib.Path(td) / "lz"
        t_p = pathlib.Path(td) / "toks.txt"
        c_p.write_text(C_PACKER)
        subprocess.check_call(["gcc", "-O3", str(c_p), "-o", str(b_p)])
        subprocess.check_call([str(b_p), str(boot0_p), str(t_p)])
        lines = t_p.read_text().splitlines()

    active_start = int(lines[0])
    bits = []

    def put(v: int, nb: int) -> None:
        for s in range(nb - 1, -1, -1):
            bits.append((v >> s) & 1)

    last_d = 1
    for ln in lines[1:]:
        parts = ln.split()
        if parts[0] == "L":
            put(0, 1)
            put(int(parts[1]), 8)
        else:
            ml, d = int(parts[1]), int(parts[2])
            put(1, 1)
            if ml <= 5:
                put(0, 1)
                put(ml - 2, 2)
            elif ml <= 21:
                put(2, 2)
                put(ml - 6, 4)
            else:
                put(3, 2)
                put(ml - 22, 7)
            if d == last_d:
                put(0, 2)
            elif d <= 64:
                put(1, 2)
                put(d - 1, 6)
                last_d = d
            elif d <= 2048:
                put(2, 2)
                put(d - 1, 11)
                last_d = d
            else:
                put(3, 2)
                put(d - 1, 16)
                last_d = d

    while len(bits) % 10 != 0:
        bits.append(0)
    words10 = []
    for i in range(0, len(bits), 10):
        v = 0
        for b in bits[i : i + 10]:
            v = (v << 1) | b
        words10.append(v)

    if len(words10) > 29696:
        raise SystemExit(f"ERROR: compressed ROM {len(words10)} words exceeds 29696-word 29-M10K budget")
    while len(words10) < 29696:
        words10.append(0)

    b_mem = [[0] * 1024 for _ in range(8)]
    for bank in range(7):
        for idx in range(1024):
            w40 = 0
            for sub in range(4):
                w10 = words10[(bank << 12) | (idx << 2) | sub]
                w40 |= w10 << (10 * sub)
            b_mem[bank][idx] = w40
    for idx in range(1024):
        b_mem[7][idx] = words10[(7 << 12) | idx]

    def get_word10(rom_addr: int) -> int:
        bank = (rom_addr >> 12) & 7
        sub = rom_addr & 3
        if bank < 7:
            return (b_mem[bank][(rom_addr >> 2) & 0x3FF] >> (10 * sub)) & 0x3FF
        return b_mem[7][rom_addr & 0x3FF] & 0x3FF

    st = [0, 0, 0]  # rom_addr, bit_cnt, bit_sr

    def gb() -> int:
        if st[1] == 0:
            st[2] = get_word10(st[0])
            st[0] += 1
            st[1] = 10
        b = (st[2] >> 9) & 1
        st[2] = (st[2] << 1) & 0x3FF
        st[1] -= 1
        return b

    def gbs(n: int) -> int:
        v = 0
        for _ in range(n):
            v = (v << 1) | gb()
        return v

    out = bytearray(active_start)
    ld = 1
    while len(out) < 262144:
        if gb() == 0:
            out.append(gbs(8))
        else:
            ml = (gbs(2) + 2) if gb() == 0 else ((gbs(4) + 6) if gb() == 0 else (gbs(7) + 22))
            os = gbs(2)
            if os == 0:
                d = ld
            elif os == 1:
                d = gbs(6) + 1
                ld = d
            elif os == 2:
                d = gbs(11) + 1
                ld = d
            else:
                d = gbs(16) + 1
                ld = d
            for _ in range(ml):
                out.append(out[-d])
                if len(out) == 262144:
                    break

    if bytes(out) != ref:
        raise SystemExit("ERROR: RTL decompression verification mismatch against boot0.rom")

    sv = sv_p.read_text()
    sv = re.sub(
        r"localparam logic \[17:0\] ACTIVE_START = 18'h[0-9A-Fa-f]+;",
        f"localparam logic [17:0] ACTIVE_START = 18'h{active_start:05X};",
        sv,
        count=1,
    )
    init_lines = ["    initial begin"]
    for bank in range(7):
        for i in range(0, 1024, 4):
            row = " ".join(f"rom_b{bank}[10'd{i+j}] = 40'h{b_mem[bank][i+j]:010X};" for j in range(4))
            init_lines.append("        " + row)
    for i in range(0, 1024, 4):
        row = " ".join(f"rom_b7[10'd{i+j}] = 10'h{b_mem[7][i+j]:03X};" for j in range(4))
        init_lines.append("        " + row)
    init_lines.append("    end")
    sv_new, nrep = re.subn(r"    initial begin\n.*?\n    end", "\n".join(init_lines), sv, count=1, flags=re.S)
    if nrep != 1:
        raise SystemExit("ERROR: failed to replace initial block in seabios_bios_rom.sv")
    sv_p.write_text(sv_new)
    print(f"Verified and updated {sv_p}")


if __name__ == "__main__":
    main()
