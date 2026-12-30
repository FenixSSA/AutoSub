#include "AutoSubSpeaker.h"
#include "c-api.h"
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>

struct ASVoice {
    void *library;
    const SherpaOnnxSpeakerEmbeddingExtractor *extractor;
    int32_t dimension;
    __typeof__(&SherpaOnnxDestroySpeakerEmbeddingExtractor) destroy;
    __typeof__(&SherpaOnnxSpeakerEmbeddingExtractorCreateStream) stream;
    __typeof__(&SherpaOnnxDestroyOnlineStream) destroyStream;
    __typeof__(&SherpaOnnxOnlineStreamAcceptWaveform) accept;
    __typeof__(&SherpaOnnxOnlineStreamInputFinished) finish;
    __typeof__(&SherpaOnnxSpeakerEmbeddingExtractorIsReady) ready;
    __typeof__(&SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding) embed;
    __typeof__(&SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding) destroyEmbedding;
};

ASVoice *ASVoiceCreate(const char *library, const char *model) {
    ASVoice *voice = calloc(1, sizeof(ASVoice));
    if (!voice) return NULL;
    voice->library = dlopen(library, RTLD_NOW | RTLD_LOCAL);
    if (!voice->library) {
        ASVoiceDestroy(voice);
        return NULL;
    }

    #define LOAD(field, symbol) do { \
        voice->field = (__typeof__(voice->field)) dlsym(voice->library, #symbol); \
        if (!voice->field) { ASVoiceDestroy(voice); return NULL; } \
    } while (0)
    LOAD(destroy, SherpaOnnxDestroySpeakerEmbeddingExtractor);
    LOAD(stream, SherpaOnnxSpeakerEmbeddingExtractorCreateStream);
    LOAD(destroyStream, SherpaOnnxDestroyOnlineStream);
    LOAD(accept, SherpaOnnxOnlineStreamAcceptWaveform);
    LOAD(finish, SherpaOnnxOnlineStreamInputFinished);
    LOAD(ready, SherpaOnnxSpeakerEmbeddingExtractorIsReady);
    LOAD(embed, SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding);
    LOAD(destroyEmbedding, SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding);
    #undef LOAD

    __typeof__(&SherpaOnnxCreateSpeakerEmbeddingExtractor) create =
        (__typeof__(create)) dlsym(voice->library, "SherpaOnnxCreateSpeakerEmbeddingExtractor");
    __typeof__(&SherpaOnnxSpeakerEmbeddingExtractorDim) dimension =
        (__typeof__(dimension)) dlsym(voice->library, "SherpaOnnxSpeakerEmbeddingExtractorDim");
    if (!create || !dimension) { ASVoiceDestroy(voice); return NULL; }
    SherpaOnnxSpeakerEmbeddingExtractorConfig settings = {
        .model = model, .num_threads = 1, .debug = 0, .provider = "cpu"
    };
    voice->extractor = create(&settings);
    if (!voice->extractor) { ASVoiceDestroy(voice); return NULL; }
    voice->dimension = dimension(voice->extractor);
    return voice;
}

void ASVoiceDestroy(ASVoice *voice) {
    if (!voice) return;
    if (voice->extractor) voice->destroy(voice->extractor);
    if (voice->library) dlclose(voice->library);
    free(voice);
}

int32_t ASVoiceDimension(const ASVoice *voice) { return voice ? voice->dimension : 0; }

int ASVoiceEmbed(const ASVoice *voice, const float *samples, int32_t count, float *embedding, int32_t capacity) {
    if (!voice || !samples || !embedding || count < 4800 || capacity < voice->dimension) return 0;
    const SherpaOnnxOnlineStream *stream = voice->stream(voice->extractor);
    if (!stream) return 0;
    voice->accept(stream, 16000, samples, count);
    voice->finish(stream);
    const float *result = voice->ready(voice->extractor, stream) ? voice->embed(voice->extractor, stream) : NULL;
    if (result) {
        memcpy(embedding, result, voice->dimension * sizeof(float));
        voice->destroyEmbedding(result);
    }
    voice->destroyStream(stream);
    return result != NULL;
}
