#include "AutoSubMT.h"
#include <ctranslate2/translator.h>
#include <sentencepiece_processor.h>
#include <algorithm>
#include <cstring>
#include <memory>
#include <stdexcept>

struct ASMTModel {
    sentencepiece::SentencePieceProcessor tokenizer;
    std::unique_ptr<ctranslate2::Translator> translator;

    explicit ASMTModel(const std::string& directory) {
        if (!tokenizer.Load(directory + "/sentencepiece.bpe.model").ok())
            throw std::runtime_error("invalid tokenizer");
        ctranslate2::ReplicaPoolConfig config;
        config.num_threads_per_replica = 1;
        translator = std::make_unique<ctranslate2::Translator>(
            directory, ctranslate2::Device::CPU, ctranslate2::ComputeType::INT8, std::vector<int>{0}, false, config);
    }
};

ASMTModel *ASMTLoad(const char *directory) {
    try { return new ASMTModel(directory); }
    catch (...) { return nullptr; }
}

void ASMTFree(ASMTModel *model) { delete model; }

int ASMTTranslate(ASMTModel *model, const char *source, const char *target, const char *text,
                  char *output, size_t capacity) {
    if (!model || !source || !target || !text || !output || capacity == 0) return 0;
    try {
        std::vector<std::string> pieces;
        if (!model->tokenizer.Encode(text, &pieces).ok() || pieces.empty() || pieces.size() > 152) return 0;
        const std::string targetTag = std::string("__") + target + "__";
        pieces.insert(pieces.begin(), std::string("__") + source + "__");
        pieces.emplace_back("</s>");

        ctranslate2::TranslationOptions options;
        options.beam_size = 3;
        options.max_decoding_length = std::min<size_t>(160, std::max<size_t>(36, pieces.size() * 3));
        options.repetition_penalty = 1.08f;
        auto translations = model->translator->translate_batch({pieces}, {{targetTag}}, options);
        if (translations.empty() || translations.front().hypotheses.empty()) return 0;
        auto result = translations.front().hypotheses.front();
        if (!result.empty() && result.front() == targetTag) result.erase(result.begin());
        if (!result.empty() && result.back() == "</s>") result.pop_back();
        std::string translated;
        if (!model->tokenizer.Decode(result, &translated).ok() || translated.empty()
            || translated.size() >= capacity) return 0;
        std::memcpy(output, translated.c_str(), translated.size() + 1);
        return 1;
    } catch (...) {
        return 0;
    }
}
