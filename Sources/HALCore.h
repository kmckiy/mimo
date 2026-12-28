#ifndef MIMO_HAL_CORE_H
#define MIMO_HAL_CORE_H

#include <AudioToolbox/AudioToolbox.h>
#include <stdint.h>

typedef struct MimoHALCore MimoHALCore;

// Only the owner may reset or free the storage. The returned prefix is immutable
// for the rest of the take, including while the input thread appends more frames.
typedef struct {
    const float *samples;
    uint32_t count;
    uint32_t firstFrames;
    uint32_t drops;
    uint64_t callbackHostTime;
    uint64_t sampleHostTime;
} MimoHALReading;

MimoHALCore *MimoHALCreate(AudioUnit unit, uint32_t capacity, uint32_t maxSlice);
OSStatus MimoHALInstall(MimoHALCore *core);
void MimoHALArm(MimoHALCore *core);
void MimoHALDisarm(MimoHALCore *core);
void MimoHALDrain(MimoHALCore *core);
MimoHALReading MimoHALRead(MimoHALCore *core);
// The owner must first stop and drain the input unit.
void MimoHALClear(MimoHALCore *core);
void MimoHALDestroy(MimoHALCore *core);

#endif
