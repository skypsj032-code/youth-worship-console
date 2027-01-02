#import <AVFoundation/AVFoundation.h>
#import "av_audio_output_adapter.h"
#include <algorithm>
#include <array>
#include <cstring>
#include <cmath>

@interface LWAudioOutput : NSObject
- (instancetype)initWithEngine:(lw_engine*)engine;
- (int32_t)start:(uint32_t)rate;
- (void)stop;
@end

@implementation LWAudioOutput {
    lw_engine* _core;
    AVAudioEngine* _engine;
    AVAudioSourceNode* _source;
    id _routeObserver;
    id _interruptObserver;
    id _configObserver;
    std::array<float, 2048> _scratch;
}

- (instancetype)initWithEngine:(lw_engine*)engine {
    if ((self = [super init])) _core = engine;
    return self;
}

- (void)invalidateOutput {
    lw_engine_notify_route_lost(_core);
}

- (int32_t)start:(uint32_t)rate {
    if (_engine) [self stop];
    auto result = lw_engine_open(_core, rate);
    if (result != LW_OK) return result;
    AVAudioSession* session = AVAudioSession.sharedInstance;
    NSError* error = nil;
    if (![session setCategory:AVAudioSessionCategoryPlayback error:&error] ||
        ![session setPreferredSampleRate:rate error:&error] ||
        ![session setActive:YES error:&error]) {
        [self invalidateOutput];
        return LW_LOCKED;
    }

    if (std::llround(session.sampleRate) != int64_t(rate)) {
        [session setActive:NO error:nullptr];
        [self invalidateOutput];
        return LW_LOCKED;
    }

    _engine = [[AVAudioEngine alloc] init];
    auto* scratch = _scratch.data();
    lw_engine* core = _core;
    AVAudioFormat* format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:rate channels:2];
    _source = [[AVAudioSourceNode alloc] initWithFormat:format
        renderBlock:^OSStatus(BOOL* silence, const AudioTimeStamp*, AVAudioFrameCount frames, AudioBufferList* output) {
            if (output->mNumberBuffers != 2 || output->mBuffers[0].mNumberChannels != 1 ||
                output->mBuffers[1].mNumberChannels != 1) {
                for (UInt32 i = 0; i < output->mNumberBuffers; ++i)
                    if (output->mBuffers[i].mData)
                        std::memset(output->mBuffers[i].mData, 0, output->mBuffers[i].mDataByteSize);
                *silence = YES;
                return noErr;
            }
            auto* left = static_cast<float*>(output->mBuffers[0].mData);
            auto* right = static_cast<float*>(output->mBuffers[1].mData);
            for (AVAudioFrameCount offset = 0; offset < frames;) {
                const auto count = std::min<AVAudioFrameCount>(1024, frames - offset);
                lw_engine_render_interleaved(core, scratch, count);
                for (AVAudioFrameCount i = 0; i < count; ++i) {
                    left[offset + i] = scratch[i * 2];
                    right[offset + i] = scratch[i * 2 + 1];
                }
                offset += count;
            }
            *silence = NO;
            return noErr;
        }];
    [_engine attachNode:_source];
    [_engine connect:_source to:_engine.mainMixerNode format:format];

    __weak LWAudioOutput* weakSelf = self;
    NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
    _routeObserver = [center addObserverForName:AVAudioSessionRouteChangeNotification object:session
        queue:nil usingBlock:^(NSNotification* notice) {
            NSNumber* reason = notice.userInfo[AVAudioSessionRouteChangeReasonKey];
            if (reason.unsignedIntegerValue != AVAudioSessionRouteChangeReasonCategoryChange)
                [weakSelf invalidateOutput];
        }];
    _interruptObserver = [center addObserverForName:AVAudioSessionInterruptionNotification object:session
        queue:nil usingBlock:^(NSNotification* notice) {
            NSNumber* kind = notice.userInfo[AVAudioSessionInterruptionTypeKey];
            if (kind.unsignedIntegerValue == AVAudioSessionInterruptionTypeBegan)
                [weakSelf invalidateOutput];
        }];
    _configObserver = [center addObserverForName:AVAudioEngineConfigurationChangeNotification object:_engine
        queue:nil usingBlock:^(NSNotification*) { [weakSelf invalidateOutput]; }];
    if (![_engine startAndReturnError:&error]) {
        [self stop];
        return LW_LOCKED;
    }
    return LW_OK;
}

- (void)stop {
    if (!_engine) return;
    [self invalidateOutput];
    [_engine stop];
    NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
    for (id observer in @[_routeObserver ?: NSNull.null, _interruptObserver ?: NSNull.null,
                          _configObserver ?: NSNull.null]) [center removeObserver:observer];
    _routeObserver = _interruptObserver = _configObserver = nil;
    _source = nil;
    _engine = nil;
    [AVAudioSession.sharedInstance setActive:NO
        withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nullptr];
}
@end

void* lw_ios_output_create(lw_engine* engine) {
    return engine ? (__bridge_retained void*)[[LWAudioOutput alloc] initWithEngine:engine] : nullptr;
}

int32_t lw_ios_output_start(void* handle, uint32_t sample_rate) {
    return handle ? [(__bridge LWAudioOutput*)handle start:sample_rate] : LW_INVALID;
}

void lw_ios_output_stop(void* handle) {
    if (handle) [(__bridge LWAudioOutput*)handle stop];
}

void lw_ios_output_destroy(void* handle) {
    if (!handle) return;
    LWAudioOutput* output = (__bridge_transfer LWAudioOutput*)handle;
    [output stop];
}

