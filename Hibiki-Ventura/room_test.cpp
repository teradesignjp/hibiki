#include "Room.hpp"
#include <cassert>
#include <iostream>
#include <limits>

struct Metrics { double early = 0, late = 0, sides = 0, ends = 0; };

static Metrics impulse(int rate, float spread, float decay) {
    Room f(rate);
    for (int i = 0; i < rate / 2; ++i) f.tick(0, 0, .45f, spread, decay);
    Metrics m;
    for (int i = 0; i < 8 * rate; ++i) {
        const auto y = f.tick(i == 0 ? .8f : 0.f, 0.f, .45f, spread, decay);
        const double e = double(y.l) * y.l + double(y.r) * y.r;
        const double d = double(y.l) - y.r;
        assert(std::isfinite(e) && std::abs(y.l) <= 1 && std::abs(y.r) <= 1);
        if (i >= rate / 60 && i < rate / 4) { m.early += e; m.sides += d*d; }
        if (i >= rate && i < rate * 2) m.late += e;
        if (i >= rate * 7) m.ends += e;
    }
    return m;
}
int main() {
    for (int fs : {44100, 48000, 96000}) {
        Room clean(fs);
        auto dry = clean.tick(.41f, -.78f, 0.f, 1.5f, 5.f);
        assert(dry.l == .41f && dry.r == -.78f);
        auto invalid = clean.tick(std::numeric_limits<float>::quiet_NaN(),
                                  std::numeric_limits<float>::infinity(), 0, 1, 2);
        assert(invalid.l == 0 && invalid.r == 0);
        const auto narrow = impulse(fs, 0, 3);
        const auto wide = impulse(fs, 1.4f, 3);
        const auto shortTail = impulse(fs, 1.4f, .6f);
        assert(wide.early > .0001 && wide.sides > .0001);
        assert(wide.sides > 100 * narrow.sides);
        assert(wide.late > 100 * shortTail.late);
        assert(wide.ends < .000001 * wide.early);
        Room stress(fs);
        for (int i = 0; i < fs * 4; ++i) {
            const auto x = stress.tick(i & 1 ? 4.f : -4.f, i % 3 ? 4.f : -4.f, .65f, 1.5f, 6.f);
            assert(std::isfinite(x.l) && std::isfinite(x.r) && std::abs(x.l) <= 1.f && std::abs(x.r) <= 1.f);
        }
        std::cout << fs << " Hz: bypass, tail, width, decay, bounds OK\n";
    }
}
