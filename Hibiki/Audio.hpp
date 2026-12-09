#pragma once
#import <Foundation/Foundation.h>
#include <atomic>
#include <memory>

class Audio {
    struct State;
    std::unique_ptr<State> state;
public:
    std::atomic<float> wet{.32f}, spread{1.15f}, seconds{2.4f};
    std::atomic<bool> bypass{false};
    Audio();
    ~Audio();
    NSString *start(); // nil means Core Audio accepted the start, not necessarily permission.
    void stop();
    bool active() const;
    bool moved() const;
    bool hasSignal() const;
    bool stalled() const;
    bool invalidBuffers() const;
};
