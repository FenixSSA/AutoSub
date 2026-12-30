#pragma once
#include <CoreAudio/CoreAudio.h>
#include <stdint.h>
#include <stdbool.h>
#include <tinyasr.h>
#include <tinylid.h>

typedef struct ASRing ASRing;
ASRing *ASRingCreate(uint32_t capacity);
void ASRingDestroy(ASRing *ring);
uint32_t ASRingRead(ASRing *ring, float *output, uint32_t count);
uint32_t ASRingWrite(ASRing *ring, const float *input, uint32_t count);
uint64_t ASRingDropped(ASRing *ring);
uint64_t ASRingReceived(ASRing *ring);
uint64_t ASRingInputHostTime(ASRing *ring);
void ASRingDiscard(ASRing *ring);
OSStatus ASCreateIOProc(AudioObjectID device, ASRing *ring, AudioDeviceIOProcID *proc);
int ASInflate(const char *input, const char *output, uint64_t maxBytes);
pid_t ASParentPID(pid_t pid);
