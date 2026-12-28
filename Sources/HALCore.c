#define __STDC_WANT_LIB_EXT1__ 1
#include "HALCore.h"
#include <CoreAudio/HostTime.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

_Static_assert(ATOMIC_INT_LOCK_FREE == 2 && ATOMIC_BOOL_LOCK_FREE == 2,
               "The audio callback requires lock-free atomics");

struct MimoHALCore {
    AudioUnit unit;
    float *samples;
    float *scratch;
    uint32_t capacity;
    uint32_t maxSlice;
    atomic_bool armed;
    atomic_bool rendering;
    atomic_uint count;
    atomic_uint drops;
    uint32_t firstFrames;
    uint64_t callbackHostTime;
    uint64_t sampleHostTime;
};

static OSStatus receive(void *context, AudioUnitRenderActionFlags *flags,
                        const AudioTimeStamp *stamp, UInt32 bus, UInt32 frames,
                        AudioBufferList *unused) {
    (void)unused;
    (void)bus;
    const uint64_t entered = AudioGetCurrentHostTime();
    MimoHALCore *c = context;
    if (frames == 0) return noErr;
    if (atomic_exchange(&c->rendering, true)) {
        atomic_fetch_add_explicit(&c->drops, 1, memory_order_relaxed);
        return noErr;
    }
    if (!atomic_load(&c->armed)) goto done;
    if (frames > c->maxSlice) goto dropped;

    const UInt32 bytes = frames * sizeof(float);
    AudioBufferList data = {
        .mNumberBuffers = 1,
        .mBuffers = {{ .mNumberChannels = 1, .mDataByteSize = bytes, .mData = c->scratch }}
    };
    AudioUnitRenderActionFlags action = flags ? *flags : 0;
    if (AudioUnitRender(c->unit, &action, stamp, 1, frames, &data) != noErr) goto dropped;
    if (!atomic_load(&c->armed)) goto done;
    const AudioBuffer *mono = &data.mBuffers[0];
    if (!mono->mData || mono->mNumberChannels != 1 || mono->mDataByteSize != bytes) goto dropped;
    const uint32_t used = atomic_load_explicit(&c->count, memory_order_relaxed);
    const uint32_t remaining = c->capacity - used;
    if (!remaining) goto dropped;
    const uint32_t n = frames < remaining ? frames : remaining;
    if (used == 0) {
        c->callbackHostTime = entered;
        c->sampleHostTime = (stamp->mFlags & kAudioTimeStampHostTimeValid) ? stamp->mHostTime : 0;
        c->firstFrames = frames;
    }
    if (action & kAudioUnitRenderAction_OutputIsSilence)
        memset(c->samples + used, 0, n * sizeof(float));
    else
        memcpy(c->samples + used, mono->mData, n * sizeof(float));
    atomic_store_explicit(&c->count, used + n, memory_order_release);
    if (n == frames) goto done;
dropped:
    atomic_fetch_add_explicit(&c->drops, 1, memory_order_relaxed);
done:
    atomic_store(&c->rendering, false);
    return noErr;
}

MimoHALCore *MimoHALCreate(AudioUnit unit, uint32_t capacity, uint32_t maxSlice) {
    if (!unit || !capacity || !maxSlice || maxSlice > UINT32_MAX / sizeof(float)) return NULL;
    MimoHALCore *c = calloc(1, sizeof(*c));
    if (!c) return NULL;
    c->unit = unit;
    c->capacity = capacity;
    c->maxSlice = maxSlice;
    atomic_init(&c->armed, false);
    atomic_init(&c->rendering, false);
    atomic_init(&c->count, 0);
    atomic_init(&c->drops, 0);
    // Reserve virtual memory up front, fault in only the first 12 s and the
    // render scratch space before start. No allocations occur in receive().
    c->samples = malloc((size_t)capacity * sizeof(float));
    c->scratch = malloc((size_t)maxSlice * sizeof(float));
    if (!c->samples || !c->scratch) {
        MimoHALDestroy(c);
        return NULL;
    }
    size_t initial = capacity < 48000u * 12u ? capacity : 48000u * 12u;
    memset(c->samples, 0, initial * sizeof(float));
    memset(c->scratch, 0, maxSlice * sizeof(float));
    return c;
}

OSStatus MimoHALInstall(MimoHALCore *c) {
    AURenderCallbackStruct callback = { receive, c };
    return AudioUnitSetProperty(c->unit, kAudioOutputUnitProperty_SetInputCallback,
                                kAudioUnitScope_Global, 0, &callback, sizeof(callback));
}

void MimoHALClear(MimoHALCore *c) {
    const size_t bytes = (size_t)atomic_load(&c->count) * sizeof(float);
    if (bytes && c->samples) memset_s(c->samples, bytes, 0, bytes);
    if (c->scratch) {
        const size_t scratch = c->maxSlice * sizeof(float);
        memset_s(c->scratch, scratch, 0, scratch);
    }
    atomic_store(&c->count, 0);
    atomic_store(&c->drops, 0);
    c->callbackHostTime = c->sampleHostTime = 0;
    c->firstFrames = 0;
}

void MimoHALArm(MimoHALCore *c) {
    MimoHALClear(c);
    atomic_store(&c->armed, true);
}

void MimoHALDisarm(MimoHALCore *c) {
    atomic_store(&c->armed, false);
}

void MimoHALDrain(MimoHALCore *c) {
    // Called ONLY on the control thread, after AudioOutputUnitStop.
    const struct timespec delay = { 0, 100000 };
    while (atomic_load(&c->rendering)) nanosleep(&delay, NULL);
}

MimoHALReading MimoHALRead(MimoHALCore *c) {
    MimoHALReading r = { .samples = c->samples };
    r.count = atomic_load_explicit(&c->count, memory_order_acquire);
    if (r.count) {
        r.callbackHostTime = c->callbackHostTime;
        r.sampleHostTime = c->sampleHostTime;
        r.firstFrames = c->firstFrames;
    }
    r.drops = atomic_load_explicit(&c->drops, memory_order_relaxed);
    return r;
}

void MimoHALDestroy(MimoHALCore *c) {
    if (!c) return;
    MimoHALClear(c);
    free(c->scratch);
    free(c->samples);
    free(c);
}
