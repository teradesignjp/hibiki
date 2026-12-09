#pragma once
#include "Room.hpp"
#include <atomic>
#include <cstdint>

// One hardware callback writes and one reads. Only the reader adjusts its cursor.
class Bridge {
    static constexpr std::size_t capacity = 65536;
    std::vector<Stereo> data = std::vector<Stereo>(capacity);
    alignas(64) std::atomic<std::uint64_t> write{0};
    alignas(64) std::atomic<std::uint64_t> read{0};
    const double base;
    const std::uint64_t target;
    double fraction = 0, correction = 0, step = 1;
    std::uint64_t head = 0, cursor = 0;
    bool primed = false;
    float fade = 0.f;
public:
    Bridge(double inRate, double outRate, unsigned inputBlock = 0, unsigned outputBlock = 0)
        : base(inRate / outRate),
          target(std::clamp<std::uint64_t>(static_cast<std::uint64_t>(
              std::ceil(std::max(inRate * .035, inputBlock + outputBlock * base))), 32, capacity / 4)) {}

    unsigned push(const float *l, const float *r, unsigned count) noexcept {
        auto w = write.load(std::memory_order_relaxed);
        const auto used = w - read.load(std::memory_order_acquire);
        const auto n = static_cast<unsigned>(std::min<std::uint64_t>(count, capacity - used));
        for (unsigned i = 0; i < n; ++i) data[(w+i) & (capacity-1)] = {l[i], r[i]};
        write.store(w+n, std::memory_order_release);
        return n;
    }
    void begin(unsigned frames) noexcept {
        head = write.load(std::memory_order_acquire);
        cursor = read.load(std::memory_order_relaxed);
        const auto fill = head - cursor;
        if (fill > target * 3) {
            cursor = head - target;
            fade = 0; fraction = 0; correction = 0;
        }
        if (!primed && head - cursor >= target && head - cursor > frames * base + 2) primed = true;
        const auto error = double(head - cursor) / double(target) - 1;
        const auto desired = std::clamp(error * .004, -.004, .004);
        correction += .04 * (desired - correction);
        step = base * (1 + correction);
    }
    bool next(Stereo &result) noexcept {
        result = {0, 0};
        const auto advance = static_cast<unsigned>(fraction + step);
        if (!primed || head - cursor < 2 || head - cursor < advance) {
            primed = false; fraction = 0; fade = 0;
            return false;
        }
        const auto a = data[cursor & (capacity-1)], b = data[(cursor+1) & (capacity-1)];
        fade = std::min(1.f, fade + 1.f/128);
        result = {fade * (a.l + float(fraction) * (b.l-a.l)),
                  fade * (a.r + float(fraction) * (b.r-a.r))};
        cursor += advance;
        fraction += step - advance;
        return true;
    }
    void end() noexcept { read.store(cursor, std::memory_order_release); }
};
