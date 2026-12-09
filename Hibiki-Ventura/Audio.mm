#import "Audio.hpp"
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/CoreAudio.h>
#include "Bridge.hpp"
#include <cstring>
#include <mach/mach_time.h>

namespace {
constexpr auto systemObject = kAudioObjectSystemObject;
constexpr auto global = kAudioObjectPropertyScopeGlobal;
template<class T> OSStatus get(AudioObjectID id, AudioObjectPropertySelector sel, T &value,
                              AudioObjectPropertyScope scope = global) {
    AudioObjectPropertyAddress addr{sel, scope, kAudioObjectPropertyElementMain};
    UInt32 bytes = sizeof(value);
    return AudioObjectGetPropertyData(id, &addr, 0, nullptr, &bytes, &value);
}
std::vector<AudioObjectID> devices() {
    AudioObjectPropertyAddress a{kAudioHardwarePropertyDevices, global, kAudioObjectPropertyElementMain};
    UInt32 bytes = 0;
    if (AudioObjectGetPropertyDataSize(systemObject, &a, 0, nullptr, &bytes) || !bytes) return {};
    std::vector<AudioObjectID> ids(bytes / sizeof(AudioObjectID));
    if (AudioObjectGetPropertyData(systemObject, &a, 0, nullptr, &bytes, ids.data())) return {};
    ids.resize(bytes / sizeof(AudioObjectID));
    return ids;
}
NSString *nameOf(AudioObjectID id) {
    CFStringRef name = nullptr;
    if (get(id, kAudioObjectPropertyName, name) || !name) return nil;
    return CFBridgingRelease(name);
}
bool available(AudioObjectID id) {
    UInt32 alive = 0;
    return id && !get(id, kAudioDevicePropertyDeviceIsAlive, alive) && alive;
}
bool physicalStereo(AudioObjectID id) {
    UInt32 transport = 0;
    if (!available(id) || get(id, kAudioDevicePropertyTransportType, transport)) return false;
    switch (transport) {
        case kAudioDeviceTransportTypeBuiltIn: case kAudioDeviceTransportTypeUSB:
        case kAudioDeviceTransportTypeBluetooth: case kAudioDeviceTransportTypeHDMI:
        case kAudioDeviceTransportTypeDisplayPort: case kAudioDeviceTransportTypeThunderbolt: break;
        default: return false; // no loopbacks, virtual/aggregate devices, or the system default as a fallback
    }
    AudioObjectPropertyAddress a{kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput,
                                 kAudioObjectPropertyElementMain};
    UInt32 bytes = 0;
    if (AudioObjectGetPropertyDataSize(id, &a, 0, nullptr, &bytes) || !bytes) return false;
    std::vector<AudioStreamID> ids(bytes / sizeof(AudioStreamID));
    if (AudioObjectGetPropertyData(id, &a, 0, nullptr, &bytes, ids.data())) return false;
    UInt32 channels = 0;
    for (unsigned i = 0; i < bytes / sizeof(AudioStreamID); ++i) {
        AudioStreamBasicDescription f{};
        if (get(ids[i], kAudioStreamPropertyVirtualFormat, f)) return false;
        channels += f.mChannelsPerFrame;
    }
    return channels == 2;
}
bool blackHole2(AudioObjectID id) {
    CFStringRef uid = nullptr;
    if (!available(id) || get(id, kAudioDevicePropertyDeviceUID, uid) || !uid) return false;
    NSString *identifier = CFBridgingRelease(uid);
    return [identifier isEqualToString:@"BlackHole2ch_UID"] && [nameOf(id) isEqualToString:@"BlackHole 2ch"];
}
AudioObjectID defaultOut() {
    AudioObjectID id = 0;
    get(systemObject, kAudioHardwarePropertyDefaultOutputDevice, id);
    return id;
}
template<class T> OSStatus set(AudioUnit u, AudioUnitPropertyID prop, AudioUnitScope scope,
                               AudioUnitElement bus, const T &val) {
    return AudioUnitSetProperty(u, prop, scope, bus, &val, sizeof(val));
}
OSStatus setup(AudioUnit &unit, AudioObjectID device, bool input, double &rate) {
    AudioComponentDescription desc{kAudioUnitType_Output, kAudioUnitSubType_HALOutput,
                                    kAudioUnitManufacturer_Apple, 0, 0};
    const auto component = AudioComponentFindNext(nullptr, &desc);
    if (!component) return kAudio_ParamError;
    OSStatus s = AudioComponentInstanceNew(component, &unit);
    if (s) return s;
    const UInt32 on = 1, off = 0;
    // A newly created AUHAL has input disabled, output enabled.
    if (input && ((s = set(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, on)) ||
                  (s = set(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, off)))) return s;
    if ((s = set(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, device))) return s;
    AudioStreamBasicDescription fmt{};
    const auto bus = input ? 1 : 0;
    UInt32 n = sizeof(fmt);
    s = AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat,
                             input ? kAudioUnitScope_Input : kAudioUnitScope_Output, bus, &fmt, &n);
    if (s) return s;
    rate = fmt.mSampleRate;
    if (!std::isfinite(rate) || rate < 8000 || rate > 192000 || fmt.mChannelsPerFrame != 2) return kAudio_ParamError;
    const AudioStreamBasicDescription client{rate, kAudioFormatLinearPCM,
        kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
        sizeof(float), 1, sizeof(float), 2, 32, 0};
    return set(unit, kAudioUnitProperty_StreamFormat,
               input ? kAudioUnitScope_Output : kAudioUnitScope_Input, bus, client);
}
NSString *error(NSString *step, OSStatus s) {
    return [NSString stringWithFormat:@"%@に失敗しました（Core Audio: %d）。", step, (int)s];
}
}

struct Audio::State {
    static constexpr UInt32 maxFrames = 16384;
    Audio &settings;
    AudioObjectID source = 0, dest = 0;
    AudioUnit input = nullptr, output = nullptr;
    bool inputReady = false, outputReady = false, inputRunning = false, outputRunning = false;
    double inRate = 0, outRate = 0;
    float level = 0, levelAlpha = 0;
    std::vector<float> left = std::vector<float>(maxFrames), right = std::vector<float>(maxFrames);
    std::unique_ptr<Bridge> bridge;
    std::unique_ptr<Room> room;
    std::atomic<OSStatus> fault{noErr};
    std::atomic<bool> signal{false};
    std::atomic<uint64_t> inBeat{0}, outBeat{0};
    explicit State(Audio &owner) : settings(owner) {}
    ~State() {
        if (outputRunning) AudioOutputUnitStop(output);
        if (inputRunning) AudioOutputUnitStop(input);
        if (outputReady) AudioUnitUninitialize(output);
        if (inputReady) AudioUnitUninitialize(input);
        if (output) AudioComponentInstanceDispose(output);
        if (input) AudioComponentInstanceDispose(input);
    }
    static OSStatus capture(void *ref, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                            UInt32 bus, UInt32 n, AudioBufferList *) noexcept {
        auto &s = *static_cast<State *>(ref);
        s.inBeat.store(mach_absolute_time(), std::memory_order_relaxed);
        if (n > maxFrames) { s.fault.store(kAudioUnitErr_TooManyFramesToProcess); return noErr; }
        struct StereoList { UInt32 count; AudioBuffer buffers[2]; };
        static_assert(offsetof(StereoList, buffers) == offsetof(AudioBufferList, mBuffers));
        const UInt32 bytes = n * sizeof(float);
        StereoList list{2, {{1, bytes, s.left.data()}, {1, bytes, s.right.data()}}};
        auto status = AudioUnitRender(s.input, flags, time, bus, n, reinterpret_cast<AudioBufferList *>(&list));
        if (status) { s.fault.store(status); return noErr; }
        if (list.count != 2 || !list.buffers[0].mData || !list.buffers[1].mData ||
            list.buffers[0].mDataByteSize < bytes || list.buffers[1].mDataByteSize < bytes) {
            s.fault.store(kAudio_ParamError); return noErr;
        }
        const auto *l = static_cast<const float *>(list.buffers[0].mData);
        const auto *r = static_cast<const float *>(list.buffers[1].mData);
        s.bridge->push(l, r, n);
        if (!s.signal.load(std::memory_order_relaxed)) for (UInt32 i = 0; i < n; ++i) {
            if (std::abs(l[i]) > 1.e-7f || std::abs(r[i]) > 1.e-7f) {
                s.signal.store(true, std::memory_order_relaxed); break;
            }
        }
        return noErr;
    }
    static OSStatus play(void *ref, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *,
                         UInt32, UInt32 n, AudioBufferList *b) noexcept {
        auto &s = *static_cast<State *>(ref);
        s.outBeat.store(mach_absolute_time(), std::memory_order_relaxed);
        if (!b || b->mNumberBuffers != 2 || !b->mBuffers[0].mData || !b->mBuffers[1].mData ||
            b->mBuffers[0].mDataByteSize < std::size_t(n) * sizeof(float) ||
            b->mBuffers[1].mDataByteSize < std::size_t(n) * sizeof(float)) {
            if (b) for (UInt32 i = 0; i < b->mNumberBuffers; ++i)
                if (b->mBuffers[i].mData) std::memset(b->mBuffers[i].mData, 0, b->mBuffers[i].mDataByteSize);
            if (flags) *flags |= kAudioUnitRenderAction_OutputIsSilence;
            s.fault.store(kAudio_ParamError); return noErr;
        }
        if (flags) *flags &= ~kAudioUnitRenderAction_OutputIsSilence;
        auto *l = static_cast<float *>(b->mBuffers[0].mData);
        auto *r = static_cast<float *>(b->mBuffers[1].mData);
        const float wet = s.settings.bypass.load(std::memory_order_relaxed) ? 0.f : s.settings.wet.load(std::memory_order_relaxed);
        const float spread = s.settings.spread.load(std::memory_order_relaxed);
        const float decay = s.settings.seconds.load(std::memory_order_relaxed);
        const float volume = s.settings.volume.load(std::memory_order_relaxed);
        s.bridge->begin(n);
        for (UInt32 i = 0; i < n; ++i) {
            Stereo x;
            s.bridge->next(x);
            const auto y = s.room->tick(x.l, x.r, wet, spread, decay);
            s.level += s.levelAlpha * (volume - s.level);
            l[i] = y.l * s.level; r[i] = y.r * s.level;
        }
        s.bridge->end();
        return noErr;
    }
};

Audio::Audio() = default;
Audio::~Audio() = default;
void Audio::stop() { state.reset(); }
bool Audio::active() const { return bool(state); }
bool Audio::hasSignal() const { return state && state->signal.load(std::memory_order_relaxed); }
bool Audio::invalidBuffers() const { return state && state->fault.load(std::memory_order_relaxed) != noErr; }
bool Audio::stalled() const {
    if (!state) return false;
    mach_timebase_info_data_t t{};
    mach_timebase_info(&t);
    const auto last = std::min(state->inBeat.load(), state->outBeat.load());
    const auto now = mach_absolute_time();
    return t.denom && now >= last && double(now-last) * t.numer / t.denom > 3.e9;
}
bool Audio::moved() const {
    if (!state) return false;
    Float64 in = 0, out = 0;
    return defaultOut() != state->source || !available(state->dest) || !available(state->source) ||
           get(state->source, kAudioDevicePropertyNominalSampleRate, in) ||
           get(state->dest, kAudioDevicePropertyNominalSampleRate, out) ||
           std::abs(in-state->inRate) > 1 || std::abs(out-state->outRate) > 1;
}
NSDictionary<NSNumber *, NSString *> *Audio::outputs() {
    NSMutableDictionary<NSNumber *, NSString *> *list = [NSMutableDictionary dictionary];
    for (auto d : devices()) if (physicalStereo(d)) {
        NSString *name = nameOf(d);
        if (name) list[@(d)] = name;
    }
    return list;
}
NSString *Audio::start(unsigned dest) {
    if (state) return nil;
    const AudioObjectID source = defaultOut();
    if (!blackHole2(source)) return @"「システム設定 → サウンド → 出力」で BlackHole 2ch を選んでください。";
    if (source == dest || !physicalStereo(dest)) return @"内蔵スピーカーなどのステレオ出力を選んでください。";
    auto s = std::make_unique<State>(*this);
    s->source = source; s->dest = dest;
    OSStatus status = setup(s->input, source, true, s->inRate);
    if (status) return error(@"BlackHole入力の設定", status);
    if ((status = setup(s->output, dest, false, s->outRate))) return error(@"スピーカー出力の設定", status);
    UInt32 inputFrames = 0, outputFrames = 0;
    if (get(source, kAudioDevicePropertyBufferFrameSize, inputFrames) ||
        get(dest, kAudioDevicePropertyBufferFrameSize, outputFrames) || !inputFrames || !outputFrames ||
        inputFrames > State::maxFrames || outputFrames > State::maxFrames ||
        inputFrames + outputFrames * s->inRate / s->outRate > 12000 ||
        s->inRate / s->outRate < .5 || s->inRate / s->outRate > 2.)
        return @"入出力形式がこの試作版の範囲外です。Audio MIDI設定で両方を48 kHzに揃えて試してください。";
    s->bridge = std::make_unique<Bridge>(s->inRate, s->outRate, inputFrames, outputFrames);
    s->room = std::make_unique<Room>(s->outRate);
    s->levelAlpha = float(1. - std::exp(-1. / (.015 * s->outRate)));
    const AURenderCallbackStruct capture{s->capture, s.get()}, play{s->play, s.get()};
    if ((status = set(s->input, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, capture)) ||
        (status = set(s->output, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, play)))
        return error(@"入出力コールバックの登録", status);
    if ((status = AudioUnitInitialize(s->input))) return error(@"BlackHole入力の初期化", status);
    s->inputReady = true;
    if ((status = AudioUnitInitialize(s->output))) return error(@"スピーカー出力の初期化", status);
    s->outputReady = true;
    const auto now = mach_absolute_time();
    s->inBeat.store(now); s->outBeat.store(now);
    if ((status = AudioOutputUnitStart(s->input))) return error(@"BlackHole入力の開始", status);
    s->inputRunning = true;
    if ((status = AudioOutputUnitStart(s->output))) return error(@"スピーカー出力の開始", status);
    s->outputRunning = true;
    state = std::move(s);
    return nil;
}
