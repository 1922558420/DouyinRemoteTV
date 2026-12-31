#import <AVFoundation/AVFoundation.h>
#import <MediaToolbox/MTAudioProcessingTap.h>
#import "Leveler.h"
#include <stdatomic.h>

// This is a device-wide playback preference. Never read UserDefaults in a tap.
static atomic_bool enabled = true;
void TVSetLeveling(BOOL value) {
    atomic_store_explicit(&enabled, value, memory_order_relaxed);
}

#if DEBUG && TARGET_OS_SIMULATOR
static atomic_uint processed = 0;
unsigned TVLevelingBuffers(void) {
    return atomic_load_explicit(&processed, memory_order_relaxed);
}
#endif

static void initTap(MTAudioProcessingTapRef tap, void *info, void **storage) {
    *storage = calloc(1, sizeof(TVLeveler));
}
static void finalizeTap(MTAudioProcessingTapRef tap) {
    free(MTAudioProcessingTapGetStorage(tap));
}
static void prepareTap(MTAudioProcessingTapRef tap, CMItemCount maxFrames,
                       const AudioStreamBasicDescription *format) {
    TVLeveler *s = MTAudioProcessingTapGetStorage(tap);
    bool supported = format->mFormatID == kAudioFormatLinearPCM &&
        (format->mFormatFlags & kAudioFormatFlagIsFloat) &&
        !(format->mFormatFlags & kAudioFormatFlagIsBigEndian) &&
        format->mBitsPerChannel == 32;
    if (s) TVLevelReset(s, supported ? format->mSampleRate : 0);
}
static void processTap(MTAudioProcessingTapRef tap, CMItemCount requested,
                       MTAudioProcessingTapFlags flags, AudioBufferList *list,
                       CMItemCount *frames, MTAudioProcessingTapFlags *outFlags) {
    *frames = 0;
    *outFlags = 0;
    if (MTAudioProcessingTapGetSourceAudio(tap, requested, list, outFlags, NULL, frames) != noErr) {
        *frames = 0;
        return;
    }
    TVLeveler *s = MTAudioProcessingTapGetStorage(tap);
    if (!s || !s->sampleRate || *frames <= 0) return;
    bool on = atomic_load_explicit(&enabled, memory_order_relaxed);
    if (!on || (*outFlags & kMTAudioProcessingTapFlag_StartOfStream)) TVLevelReset(s, s->sampleRate);
    if (!on) return;
    TVLevelProcess(s, list, *frames);
#if DEBUG && TARGET_OS_SIMULATOR
    atomic_fetch_add_explicit(&processed, 1, memory_order_relaxed);
#endif
}

AVAudioMix *TVLevelingMix(AVAssetTrack *track) {
    // The SDK packs this struct on four-byte boundaries. Populate the
    // function pointers at runtime to avoid unaligned dyld relocations.
    MTAudioProcessingTapCallbacks callbacks = {0};
    callbacks.version = kMTAudioProcessingTapCallbacksVersion_0;
    callbacks.init = initTap;
    callbacks.finalize = finalizeTap;
    callbacks.prepare = prepareTap;
    callbacks.process = processTap;
    MTAudioProcessingTapRef tap = NULL;
    OSStatus status = MTAudioProcessingTapCreate(NULL, &callbacks,
                        kMTAudioProcessingTapCreationFlag_PostEffects, &tap);
    if (status != noErr || !tap) return nil;
    AVMutableAudioMixInputParameters *input = [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:track];
    input.audioTapProcessor = tap;
    CFRelease(tap);
    AVMutableAudioMix *mix = [AVMutableAudioMix audioMix];
    mix.inputParameters = @[input];
    return mix;
}
