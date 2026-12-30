#include "AutoSubNative.h"
#include <math.h>
#include <stdatomic.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <libproc.h>
#include <zlib.h>

struct ASRing {
    _Atomic uint64_t readPosition;
    _Atomic uint64_t writePosition;
    _Atomic uint64_t received;
    _Atomic uint64_t dropped;
    _Atomic uint64_t inputHostTime;
    uint32_t capacity;
    float samples[];
};
_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "audio ring requires lock-free atomics");

ASRing *ASRingCreate(uint32_t capacity) {
    if (!capacity || (capacity & (capacity - 1))) return NULL;
    ASRing *ring = calloc(1, sizeof(ASRing) + capacity * sizeof(float));
    if (!ring) return NULL;
    atomic_init(&ring->readPosition, 0);
    atomic_init(&ring->writePosition, 0);
    atomic_init(&ring->received, 0);
    atomic_init(&ring->dropped, 0);
    atomic_init(&ring->inputHostTime, 0);
    ring->capacity = capacity;
    // Touch every page before starting realtime IO.
    volatile float *samples = ring->samples;
    for (uint32_t i = 0; i < capacity; i += 1024) samples[i] = 0;
    return ring;
}

void ASRingDestroy(ASRing *ring) { free(ring); }

static uint32_t writable(ASRing *ring, uint32_t requested, uint64_t position) {
    uint64_t used = position - atomic_load_explicit(&ring->readPosition, memory_order_acquire);
    uint32_t available = ring->capacity - (uint32_t)used;
    uint32_t count = requested < available ? requested : available;
    atomic_fetch_add_explicit(&ring->received, requested, memory_order_relaxed);
    if (count < requested)
        atomic_fetch_add_explicit(&ring->dropped, requested - count, memory_order_relaxed);
    return count;
}

uint32_t ASRingWrite(ASRing *ring, const float *input, uint32_t requested) {
    uint64_t position = atomic_load_explicit(&ring->writePosition, memory_order_relaxed);
    uint32_t count = writable(ring, requested, position);
    for (uint32_t i = 0; i < count; ++i)
        ring->samples[(position + i) & (ring->capacity - 1)] = input[i];
    atomic_store_explicit(&ring->writePosition, position + count, memory_order_release);
    return count;
}

uint32_t ASRingRead(ASRing *ring, float *output, uint32_t requested) {
    uint64_t position = atomic_load_explicit(&ring->readPosition, memory_order_relaxed);
    uint64_t available = atomic_load_explicit(&ring->writePosition, memory_order_acquire) - position;
    uint32_t count = available < requested ? (uint32_t)available : requested;
    for (uint32_t i = 0; i < count; ++i)
        output[i] = ring->samples[(position + i) & (ring->capacity - 1)];
    atomic_store_explicit(&ring->readPosition, position + count, memory_order_release);
    return count;
}

uint64_t ASRingDropped(ASRing *ring) {
    return atomic_load_explicit(&ring->dropped, memory_order_relaxed);
}

uint64_t ASRingReceived(ASRing *ring) {
    return atomic_load_explicit(&ring->received, memory_order_relaxed);
}

uint64_t ASRingInputHostTime(ASRing *ring) {
    return atomic_load_explicit(&ring->inputHostTime, memory_order_acquire);
}

void ASRingDiscard(ASRing *ring) {
    uint64_t position = atomic_load_explicit(&ring->writePosition, memory_order_acquire);
    atomic_store_explicit(&ring->readPosition, position, memory_order_release);
}

static OSStatus capture(AudioObjectID device, const AudioTimeStamp *now,
                        const AudioBufferList *input, const AudioTimeStamp *inputTime,
                        AudioBufferList *output, const AudioTimeStamp *outputTime, void *context) {
    ASRing *ring = context;
    if (!input || !input->mNumberBuffers) return noErr;
    // The private aggregate has exactly one input stream — the mono mixdown tap.
    const AudioBuffer *buffer = &input->mBuffers[0];
    if (!buffer->mData || buffer->mNumberChannels != 1) return noErr;
    const float *samples = buffer->mData;
    uint64_t position = atomic_load_explicit(&ring->writePosition, memory_order_relaxed);
    uint32_t count = writable(ring, buffer->mDataByteSize / sizeof(float), position);
    if (position == 0 && count > 0) {
        uint64_t clock = inputTime && (inputTime->mFlags & kAudioTimeStampHostTimeValid)
            ? inputTime->mHostTime : now->mHostTime;
        atomic_store_explicit(&ring->inputHostTime, clock, memory_order_release);
    }
    for (uint32_t i = 0; i < count; ++i) {
        float sample = samples[i];
        ring->samples[(position + i) & (ring->capacity - 1)] =
            isfinite(sample) ? fminf(1, fmaxf(-1, sample)) : 0;
    }
    atomic_store_explicit(&ring->writePosition, position + count, memory_order_release);
    return noErr;
}

OSStatus ASCreateIOProc(AudioObjectID device, ASRing *ring, AudioDeviceIOProcID *proc) {
    return AudioDeviceCreateIOProcID(device, capture, ring, proc);
}

int ASInflate(const char *input, const char *output, uint64_t maxBytes) {
    gzFile source = gzopen(input, "rb");
    if (!source) return 0;
    FILE *destination = fopen(output, "wb");
    if (!destination) {
        gzclose(source);
        return 0;
    }

    uint64_t total = 0;
    unsigned char buffer[65536];
    int size;
    while ((size = gzread(source, buffer, sizeof(buffer))) > 0) {
        total += (uint64_t)size;
        if (total > maxBytes || fwrite(buffer, 1, size, destination) != (size_t)size) {
            size = -1;
            break;
        }
    }
    int sourceStatus = gzclose(source);
    int destinationStatus = fclose(destination);
    return size == 0 && total > 0 && sourceStatus == Z_OK && destinationStatus == 0;
}

pid_t ASParentPID(pid_t pid) {
    struct proc_bsdinfo info;
    int length = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info));
    return length == sizeof(info) ? info.pbi_ppid : 0;
}
