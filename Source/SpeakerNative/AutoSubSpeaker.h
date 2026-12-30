#pragma once
#include <stddef.h>
#include <stdint.h>
typedef struct ASVoice ASVoice;
ASVoice *ASVoiceCreate(const char *library, const char *model);
void ASVoiceDestroy(ASVoice *voice);
int32_t ASVoiceDimension(const ASVoice *voice);
int ASVoiceEmbed(const ASVoice *voice, const float *samples, int32_t count, float *embedding, int32_t capacity);
