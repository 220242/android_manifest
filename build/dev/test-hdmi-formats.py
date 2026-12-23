#!/usr/bin/env python3
"""Tests the audio HAL's HDMI format code on this machine.

patches/hardware/interfaces/0002 adds audio/aidl/default/primary/HdmiFormats.h: the
ELD parser, the channel order, the volume and the IEC 60958 sample layouts. It is plain
C++, so this takes the file out of the patch, compiles it with a test (warnings as
errors) and runs it. The rest of the patch compiles only in the AOSP tree.
"""
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
PATCH = os.path.join(ROOT, "device", "khadas", "edge", "patches", "hardware", "interfaces",
                     "0002-audio-HDMI-surround-PCM-and-bitstreams.patch")
HEADER = "audio/aidl/default/primary/HdmiFormats.h"

TEST = r'''
#include <cstdio>
#include <cstdlib>
#include "HdmiFormats.h"
using namespace aidl::android::hardware::audio::core::primary::hdmi;
#define CHECK(x) do { if (!(x)) { printf("line %d: %s\n", __LINE__, #x); exit(1); } } while (0)

static std::vector<uint8_t> eld(uint8_t speakers, std::vector<uint8_t> sads) {
    std::vector<uint8_t> e(128);
    e[0] = 2 << 3;
    e[4] = 3 << 5 | 4;
    e[5] = static_cast<uint8_t>(sads.size() / 3 << 4);
    e[7] = speakers;
    const char* name = "TEST";
    std::copy(name, name + 4, e.begin() + 20);
    std::copy(sads.begin(), sads.end(), e.begin() + 24);
    return e;
}

int main() {
    using V = std::vector<int32_t>;
    // Nothing connected: a zero ELD, or none.
    SinkCaps c = parseEld(std::vector<uint8_t>(128).data(), 128);
    CHECK(!c.valid && c.pcmChannels == 2 && !c.takesBitstream());
    CHECK(ratesFromMask(c.pcmRates) == (V{48000, 44100}));
    CHECK(!parseEld(nullptr, 0).valid);
    // Descriptors past the end.
    auto e = eld(1, {});
    e[4] = 31; e[5] = 0xf0;
    CHECK(!parseEld(e.data(), 60).valid);
    // A TV: stereo PCM to 48 kHz, AC-3.
    e = eld(0x01, {0x09, 0x07, 0x07, 0x15, 0x07, 0x50});
    c = parseEld(e.data(), e.size());
    CHECK(c.valid && c.name == "TEST" && c.pcmChannels == 2);
    CHECK(c.ac3Rates == 7 && !c.eac3Rates && !c.dtsRates);
    CHECK(ratesFromMask(carrierRates(c)) == (V{48000, 32000, 44100}));
    // A receiver: 7.1 PCM, AC-3, DTS, E-AC-3 with Atmos.
    e = eld(0x4f, {0x0f, 0x7f, 0x07, 0x15, 0x07, 0x50, 0x3d, 0x06, 0xc0, 0x57, 0x06, 0x01});
    c = parseEld(e.data(), e.size());
    CHECK(c.pcmChannels == 8 && c.pcmRates == 0x7f && c.dtsRates == 6 && c.eac3Joc);
    CHECK(ratesFromMask(carrierRates(c)) == (V{48000, 32000, 44100, 176400, 192000}));
    // Eight channels of PCM, but 5.1 speakers; then six, but stereo speakers.
    e = eld(0x0f, {0x0f, 0x07, 0x07});
    CHECK(parseEld(e.data(), e.size()).pcmChannels == 6);
    e = eld(0x01, {0x0d, 0x07, 0x07});
    CHECK(parseEld(e.data(), e.size()).pcmChannels == 2);

    // Channel order: Android FL FR FC LFE BL BR SL SR.
    int16_t s6[] = {1, 2, 3, 4, 5, 6};
    preparePcm16(s6, 1, 6, {}, {});
    const int16_t w6[] = {1, 2, 4, 3, 5, 6};
    CHECK(std::equal(s6, s6 + 6, w6));
    int16_t s8[] = {1, 2, 3, 4, 5, 6, 7, 8};
    preparePcm16(s8, 1, 8, {}, {});
    const int16_t w8[] = {1, 2, 4, 3, 7, 8, 5, 6};
    CHECK(std::equal(s8, s8 + 8, w8));
    int16_t v6[] = {1000, 1000, 1000, 1000, 1000, 1000};
    preparePcm16(v6, 1, 6, {1, 1}, {0, 0.5});
    const int16_t wv[] = {0, 500, 250, 250, 0, 500};
    CHECK(std::equal(v6, v6 + 6, wv));

    // IEC 60958: over two blocks, even parity, the block flag, the data, and a channel
    // status that says consumer, not PCM, 192 kHz, 16 bits, channels 1 and 2.
    for (bool first : {true, false}) {
        SubframePacker p(first ? SubframeLayout::BLOCK_FIRST : SubframeLayout::BLOCK_LAST, 192000);
        uint8_t status[2][24] = {};
        // In uneven pieces: the block position must carry over.
        for (int f = 0; f < 384;) {
            const int n = std::min(f % 7 + 1, 384 - f);
            std::vector<int16_t> in(n * 2);
            for (int i = 0; i < n * 2; ++i) in[i] = static_cast<int16_t>((f * 2 + i) * 7919);
            std::vector<uint32_t> out(n * 2);
            p.pack(in.data(), n, out.data());
            for (int i = 0; i < n * 2; ++i) {
                const uint32_t x = out[i];
                const int frame = (f + i / 2) % 192, ch = i % 2;
                const uint32_t block = first ? x >> 31 : x >> 11 & 1;
                const uint32_t pcuv = first ? x >> 27 & 15 : x >> 28;
                CHECK((x & 0x7ff) == 0);
                CHECK((block == 1) == (frame == 0 && ch == 0));
                CHECK(static_cast<int16_t>(x >> (first ? 11 : 12)) == in[i]);
                CHECK(__builtin_parity(static_cast<uint16_t>(in[i])) == __builtin_parity(pcuv));
                CHECK((pcuv & 3) == 0);
                status[ch][frame / 8] |= (pcuv >> 2 & 1) << (frame % 8);
            }
            f += n;
        }
        for (int ch = 0; ch < 2; ++ch) {
            const uint8_t want[5] = {0x06, 0, static_cast<uint8_t>((ch + 1) << 4), 0x0e, 0x02};
            CHECK(std::equal(want, want + 5, status[ch]));
            for (int i = 5; i < 24; ++i) CHECK(status[ch][i] == 0);
        }
    }
    puts("HdmiFormats.h: ELD, channel order, volume and IEC 60958 samples");
}
'''


def header():
    lines, inside = [], False
    with open(PATCH, encoding="utf-8") as f:
        for line in f:
            if line.startswith("diff --git "):
                inside = line.rstrip("\n").endswith(" b/" + HEADER)
            elif inside and line.startswith("+") and not line.startswith("+++ "):
                lines.append(line[1:])
    if not lines:
        sys.exit(f"{os.path.basename(PATCH)} does not add {HEADER}")
    return "".join(lines)


def main():
    cxx = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")
    if not cxx:
        print("no C++ compiler on this machine; HdmiFormats.h not tested")
        return
    with tempfile.TemporaryDirectory() as d:
        for name, text in (("HdmiFormats.h", header()), ("test.cpp", TEST)):
            with open(os.path.join(d, name), "w", encoding="utf-8") as f:
                f.write(text)
        exe = os.path.join(d, "test")
        for cmd in ([cxx, "-std=c++17", "-Wall", "-Wextra", "-Werror", "-o", exe,
                     os.path.join(d, "test.cpp")], [exe]):
            r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            if r.returncode:
                sys.exit(r.stdout or f"{cmd[0]} failed ({r.returncode})")
    print(r.stdout.strip())


if __name__ == "__main__":
    main()
