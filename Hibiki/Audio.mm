#import "Audio.hpp"
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#include "Room.hpp"
#include <cstring>
#include <mach/mach_time.h>
#include <unistd.h>

namespace {
template<class T> OSStatus get(AudioObjectID id, AudioObjectPropertySelector sel, T &value,
                              AudioObjectPropertyScope scope = kAudioObjectPropertyScopeGlobal) {
    AudioObjectPropertyAddress addr{sel, scope, kAudioObjectPropertyElementMain};
    UInt32 bytes = sizeof(value);
    return AudioObjectGetPropertyData(id, &addr, 0, nullptr, &bytes, &value);
}
AudioObjectID outputID() {
    AudioObjectID id = kAudioObjectUnknown;
    get(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice, id);
    return id;
}
bool floatPCM(const AudioStreamBasicDescription &f, double rate) {
    return f.mFormatID == kAudioFormatLinearPCM && f.mBitsPerChannel == 32 &&
           (f.mFormatFlags & kAudioFormatFlagIsFloat) &&
           (f.mFormatFlags & kAudioFormatFlagIsPacked) &&
           !(f.mFormatFlags & kAudioFormatFlagIsBigEndian) && f.mFramesPerPacket == 1 &&
           std::abs(f.mSampleRate - rate) < 1.0 && f.mBytesPerFrame ==
           sizeof(float) * ((f.mFormatFlags & kAudioFormatFlagIsNonInterleaved) ? 1 : f.mChannelsPerFrame);
}
bool stereoOutput(AudioObjectID dev, double rate) {
    AudioObjectPropertyAddress a{kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput,
                                 kAudioObjectPropertyElementMain};
    UInt32 bytes = 0;
    if (AudioObjectGetPropertyDataSize(dev, &a, 0, nullptr, &bytes) ||
        !bytes || bytes % sizeof(AudioStreamID)) return false;
    std::vector<AudioStreamID> ids(bytes / sizeof(AudioStreamID));
    if (AudioObjectGetPropertyData(dev, &a, 0, nullptr, &bytes, ids.data())) return false;
    unsigned channels = 0;
    for (unsigned i = 0; i < bytes / sizeof(AudioStreamID); ++i) {
        AudioStreamBasicDescription f{};
        if (get(ids[i], kAudioStreamPropertyVirtualFormat, f) || !floatPCM(f, rate)) return false;
        channels += f.mChannelsPerFrame;
    }
    return channels == 2;
}
bool noHardwareInput(AudioObjectID dev) {
    // Refuse duplex devices rather than risk reading an input other than the tap.
    AudioObjectPropertyAddress a{kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput,
                                 kAudioObjectPropertyElementMain};
    if (!AudioObjectHasProperty(dev, &a)) return true;
    UInt32 bytes = 0;
    return !AudioObjectGetPropertyDataSize(dev, &a, 0, nullptr, &bytes) && bytes == 0;
}
struct Planes {
    float *l = nullptr, *r = nullptr;
    unsigned stride = 1, frames = 0;
    explicit Planes(const AudioBufferList *b) {
        if (!b) return;
        if (b->mNumberBuffers == 1 && b->mBuffers[0].mNumberChannels == 2 && b->mBuffers[0].mData) {
            l = static_cast<float *>(b->mBuffers[0].mData);
            r = l + 1; stride = 2; frames = b->mBuffers[0].mDataByteSize / (2 * sizeof(float));
        } else if (b->mNumberBuffers == 2 && b->mBuffers[0].mNumberChannels == 1 &&
                   b->mBuffers[1].mNumberChannels == 1 && b->mBuffers[0].mData && b->mBuffers[1].mData) {
            l = static_cast<float *>(b->mBuffers[0].mData);
            r = static_cast<float *>(b->mBuffers[1].mData);
            frames = std::min(b->mBuffers[0].mDataByteSize, b->mBuffers[1].mDataByteSize) / sizeof(float);
        }
    }
};
NSString *problem(NSString *step, OSStatus s) {
    return [NSString stringWithFormat:@"%@に失敗しました（Core Audio: %d）。", step, (int)s];
}
}

struct Audio::State {
    Audio &settings;
    AudioObjectID device = 0, tap = 0, aggregate = 0;
    AudioDeviceIOProcID proc = nullptr;
    double rate = 0;
    std::unique_ptr<Room> room;
    std::atomic<bool> signal{false};
    std::atomic<unsigned> faults{0};
    std::atomic<uint64_t> heartbeat{0};
    explicit State(Audio &owner) : settings(owner) {}
    ~State() {
        if (proc) {
            AudioDeviceStop(aggregate, proc);
            AudioDeviceDestroyIOProcID(aggregate, proc);
        }
        if (aggregate) AudioHardwareDestroyAggregateDevice(aggregate);
        if (tap) AudioHardwareDestroyProcessTap(tap);
    }
    static OSStatus io(AudioObjectID, const AudioTimeStamp *, const AudioBufferList *input,
                       const AudioTimeStamp *, AudioBufferList *output, const AudioTimeStamp *, void *context) {
        auto &s = *static_cast<State *>(context);
        s.heartbeat.store(mach_absolute_time(), std::memory_order_relaxed);
        if (output) for (UInt32 i = 0; i < output->mNumberBuffers; ++i) {
            const auto &buf = output->mBuffers[i];
            if (buf.mData && buf.mDataByteSize) std::memset(buf.mData, 0, buf.mDataByteSize);
        }
        Planes out(output), in(input);
        if (!out.frames || (input && input->mNumberBuffers && !in.l)) {
            s.faults.fetch_add(1, std::memory_order_relaxed);
            return noErr;
        }
        s.faults.store(0, std::memory_order_relaxed);
        const bool bypass = s.settings.bypass.load(std::memory_order_relaxed);
        const float wet = bypass ? 0.f : s.settings.wet.load(std::memory_order_relaxed);
        const float width = s.settings.spread.load(std::memory_order_relaxed);
        const float decay = s.settings.seconds.load(std::memory_order_relaxed);
        bool hasAudio = false;
        for (unsigned i = 0; i < out.frames; ++i) {
            float l = 0, r = 0;
            if (i < in.frames) { l = in.l[i * in.stride]; r = in.r[i * in.stride]; }
            hasAudio |= std::abs(l) > 1.e-7f || std::abs(r) > 1.e-7f;
            const auto x = s.room->tick(l, r, wet, width, decay);
            out.l[i * out.stride] = x.l; out.r[i * out.stride] = x.r;
        }
        if (hasAudio) s.signal.store(true, std::memory_order_relaxed);
        return noErr;
    }
};

Audio::Audio() = default;
Audio::~Audio() = default;
void Audio::stop() { state.reset(); }
bool Audio::active() const { return bool(state); }
bool Audio::hasSignal() const { return state && state->signal.load(std::memory_order_relaxed); }
bool Audio::invalidBuffers() const { return state && state->faults.load(std::memory_order_relaxed) >= 20; }
bool Audio::stalled() const {
    if (!state) return false;
    mach_timebase_info_data_t timebase{};
    mach_timebase_info(&timebase);
    const auto last = state->heartbeat.load(std::memory_order_relaxed);
    return timebase.denom && (mach_absolute_time() - last) *
           (double(timebase.numer) / timebase.denom) > 2.e9;
}
bool Audio::moved() const {
    if (!state) return false;
    Float64 rate = 0;
    return outputID() != state->device ||
           get(state->device, kAudioDevicePropertyNominalSampleRate, rate) || std::abs(rate - state->rate) >= 1.;
}

NSString *Audio::start() {
    if (state) return nil;
    auto s = std::make_unique<State>(*this);
    s->device = outputID();
    if (!s->device) return @"既定のオーディオ出力が見つかりません。";
    CFStringRef uidRef = nullptr;
    OSStatus status = get(s->device, kAudioDevicePropertyDeviceUID, uidRef);
    if (status || !uidRef) return problem(@"出力デバイスの識別", status);
    NSString *uid = CFBridgingRelease(uidRef);
    status = get(s->device, kAudioDevicePropertyNominalSampleRate, s->rate);
    if (status || !std::isfinite(s->rate) || s->rate < 8000 || s->rate > 192000 ||
        !stereoOutput(s->device, s->rate) || !noHardwareInput(s->device))
        return @"入力を兼ねない対応ステレオ出力を選んでください。まずは内蔵スピーカーでお試しください。";

    pid_t pid = getpid();
    AudioObjectID me = 0;
    AudioObjectPropertyAddress a{kAudioHardwarePropertyTranslatePIDToProcessObject,
                                 kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    UInt32 bytes = sizeof(me);
    status = AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, sizeof(pid), &pid, &bytes, &me);
    if (status || !me) return @"アプリ自身の音を取得対象から除外できなかったため、開始しませんでした。";

    CATapDescription *desc = [[CATapDescription alloc] initStereoGlobalTapButExcludeProcesses:@[@(me)]];
    desc.name = @"Hibiki System Audio";
    desc.UUID = [NSUUID UUID];
    desc.privateTap = YES;
    desc.muteBehavior = CATapMutedWhenTapped;
    status = AudioHardwareCreateProcessTap(desc, &s->tap);
    if (status) return problem(@"システム音声の取得準備", status);

    NSDictionary *config = @{
        @kAudioAggregateDeviceNameKey: @"Hibiki Stereo",
        @kAudioAggregateDeviceUIDKey: [NSUUID UUID].UUIDString,
        @kAudioAggregateDeviceIsPrivateKey: @YES,
        @kAudioAggregateDeviceIsStackedKey: @NO,
        @kAudioAggregateDeviceMainSubDeviceKey: uid,
        @kAudioAggregateDeviceSubDeviceListKey: @[@{@kAudioSubDeviceUIDKey: uid}],
        @kAudioAggregateDeviceTapAutoStartKey: @YES,
        @kAudioAggregateDeviceTapListKey: @[@{@kAudioSubTapUIDKey: desc.UUID.UUIDString,
                                              @kAudioSubTapDriftCompensationKey: @YES}]
    };
    status = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)config, &s->aggregate);
    if (status) return problem(@"音声経路の作成", status);
    AudioStreamBasicDescription fmt{};
    status = get(s->tap, kAudioTapPropertyFormat, fmt);
    if (status) return problem(@"入力形式の確認", status);
    if (!floatPCM(fmt, s->rate) || fmt.mChannelsPerFrame != 2 || !stereoOutput(s->aggregate, s->rate))
        return @"入出力の音声形式が一致しません。別のステレオ出力でお試しください。";
    s->room = std::make_unique<Room>(s->rate);
    status = AudioDeviceCreateIOProcID(s->aggregate, State::io, s.get(), &s->proc);
    if (status) return problem(@"音声処理の登録", status);
    s->heartbeat.store(mach_absolute_time(), std::memory_order_relaxed);
    status = AudioDeviceStart(s->aggregate, s->proc);
    if (status) return problem(@"音声処理の開始", status);
    state = std::move(s);
    return nil;
}
