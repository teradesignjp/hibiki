#pragma once
#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <vector>

struct Stereo { float l, r; };

// Four damped delay lines coupled by an orthogonal Hadamard matrix.
// All storage is allocated before the device starts. Tick performs no locks or allocations.
class Room {
    struct Line {
        std::vector<float> ring;
        std::size_t i = 0;
        float low = 0, seconds = 0;
        void push(float x) noexcept {
            ring[i] = x;
            if (++i == ring.size()) i = 0;
        }
    };
    std::array<Line, 4> lines;
    float mix = 0, width = 1, decay = 2.4f, alpha = 0, damping = 0;
    std::array<float, 4> gain{};
    int counter = 0;
public:
    explicit Room(double sampleRate) {
        const float ms[] = {29.7f, 37.1f, 41.1f, 53.3f};
        for (int i = 0; i < 4; ++i) {
            const auto n = std::max<long>(1, std::lround(sampleRate * ms[i] * .001));
            lines[i].ring.assign(static_cast<std::size_t>(n), 0);
            lines[i].seconds = static_cast<float>(n / sampleRate);
        }
        alpha = static_cast<float>(1 - std::exp(-1.0 / (.025 * sampleRate)));
        damping = static_cast<float>(1 - std::exp(-6.28318530718 * 4300 / sampleRate));
    }

    Stereo tick(float l, float r, float wet, float spread, float seconds) noexcept {
        l = std::isfinite(l) ? std::clamp(l, -4.f, 4.f) : 0.f;
        r = std::isfinite(r) ? std::clamp(r, -4.f, 4.f) : 0.f;
        mix += alpha * (std::clamp(wet, 0.f, .65f) - mix);
        width += alpha * (std::clamp(spread, 0.f, 1.5f) - width);
        decay += alpha * (std::clamp(seconds, .4f, 6.f) - decay);
        if ((counter++ & 63) == 0) {
            for (int i = 0; i < 4; ++i)
                gain[i] = std::exp(-6.90775528f * lines[i].seconds / decay);
            counter = 1;
        }
        float a[4], y[4];
        for (int i = 0; i < 4; ++i) {
            auto &d = lines[i];
            a[i] = d.ring[d.i];
            d.low += damping * (a[i] - d.low);
            if (std::abs(d.low) < 1.e-20f) d.low = 0;
            y[i] = d.low * gain[i];
        }
        lines[0].push(.21f*l + .5f*(y[0]+y[1]+y[2]+y[3]));
        lines[1].push(.21f*r + .5f*(y[0]-y[1]+y[2]-y[3]));
        lines[2].push(.15f*r + .5f*(y[0]+y[1]-y[2]-y[3]));
        lines[3].push(.15f*l + .5f*(y[0]-y[1]-y[2]+y[3]));
        const float wl = a[0] + .75f*a[2] - .4f*a[3];
        const float wr = a[1] + .75f*a[3] - .4f*a[2];
        const float m = (wl + wr) * .5f, s = (wl - wr) * .5f * width;
        // Width affects only the reflections; the original stereo image stays intact.
        const float dry = 1.f - .40f * mix;
        return {std::clamp(dry*l + mix*(m+s), -1.f, 1.f),
                std::clamp(dry*r + mix*(m-s), -1.f, 1.f)};
    }
};
