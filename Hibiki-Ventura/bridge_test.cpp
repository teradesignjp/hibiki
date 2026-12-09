#include "Bridge.hpp"
#include <cassert>
#include <iostream>

static void simulate(double input, double output, double ppm) {
    constexpr unsigned block = 128;
    Bridge ring(input, output, block, block);
    float l[block], r[block];
    unsigned writes = 0, reads = 0, samples = 0, missing = 0;
    double error = 0;
    const double trueIn = input * (1. + ppm * 1.e-6);
    while (reads < output * 90 / block) {
        if (writes * block / trueIn <= reads * block / output) {
            for (unsigned i = 0; i < block; ++i) {
                l[i] = float(.5 * std::sin(6.28318530718 * 440 * (writes * block + i) / input));
                r[i] = -l[i];
            }
            const auto pushed = ring.push(l, r, block);
            assert(pushed == block);
            ++writes;
        } else {
            ring.begin(block);
            for (unsigned i = 0; i < block; ++i) {
                Stereo y;
                const bool present = ring.next(y);
                assert(std::isfinite(y.l) && std::abs(y.l) <= .50001f);
                assert(y.r == -y.l);
                if (reads * block > output) {
                    ++samples;
                    missing += !present;
                    error += double(y.l) * y.l;
                }
            }
            ring.end();
            ++reads;
        }
    }
    assert(samples && missing == 0 && error / samples > .11 && error / samples < .14);
    std::cout << input << " -> " << output << " Hz (" << ppm << " ppm): 90 s, no underruns after startup\n";
}

int main() {
    simulate(48000., 48000., 350.);
    simulate(44100., 48000., -350.);
    simulate(48000., 44100., 500.);
    simulate(96000., 48000., -450.);
    Bridge ring(48000, 48000);
    Stereo y{1, 1};
    ring.begin(128);
    assert(!ring.next(y) && y.l == 0 && y.r == 0);
    ring.end();
    std::vector<float> l(70000, .75f), r(70000, -.5f);
    assert(ring.push(l.data(), r.data(), unsigned(l.size())) == 65536);
    assert(ring.push(l.data(), r.data(), 4) == 0);
    ring.begin(128);
    for (unsigned i = 0; i < 128; ++i) assert(ring.next(y));
    assert(std::abs(y.l-.75f) < 1.e-6f && std::abs(y.r+.5f) < 1.e-6f);
    ring.end();
    assert(ring.push(l.data(), r.data(), 1024) == 1024);
    std::cout << "empty, overflow and recovery OK\n";
}
