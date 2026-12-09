#pragma once
#import <Foundation/Foundation.h>
#include <atomic>
#include <memory>

class Audio {
    struct State;
    std::unique_ptr<State> state;
public:
    std::atomic<float> wet{.32f}, spread{1.15f}, seconds{2.4f};
    std::atomic<float> volume{.45f};
    std::atomic<bool> bypass{false};
    Audio();
    ~Audio();
    static NSDictionary<NSNumber *, NSString *> *outputs();
    NSString *start(unsigned output);
    void stop();
    bool active() const;
    bool moved() const;
    bool hasSignal() const;
    bool stalled() const;
    bool invalidBuffers() const;
};
