#pragma once
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct ASMTModel ASMTModel;
ASMTModel *ASMTLoad(const char *directory);
void ASMTFree(ASMTModel *model);
int ASMTTranslate(ASMTModel *model, const char *source, const char *target, const char *text,
                  char *output, size_t capacity);
#ifdef __cplusplus
}
#endif
