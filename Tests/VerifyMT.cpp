#include "../Source/TranslationNative/AutoSubMT.h"
#include <array>
#include <chrono>
#include <cstdio>
#include <string>
#include <mach/mach.h>

struct Phrase {
    const char *source;
    const char *target;
    const char *text;
};

static double timestamp() {
    return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

static double rss() {
    mach_task_basic_info info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, reinterpret_cast<task_info_t>(&info), &count) != KERN_SUCCESS)
        return 0;
    return double(info.resident_size) / 1048576;
}

int main(int argc, char *argv[]) {
    if (argc != 2) return 2;
    const auto start = timestamp();
    auto *model = ASMTLoad(argv[1]);
    if (!model) {
        std::fprintf(stderr, "M2M100 failed to load\n");
        return 1;
    }
    std::printf("loaded_seconds %.3f, rss_mib %.1f\n", timestamp() - start, rss());
    const std::array cases{
        Phrase{"en", "ru", "I bought 23 apples and four pears at seven o'clock."},
        Phrase{"ru", "en", "Вчера мы запустили AutoSub на MacBook Pro и открыли YouTube."},
        Phrase{"de", "ru", "Der Zug nach Berlin fährt heute um 18 Uhr von Gleis 4 ab."},
        Phrase{"fr", "ru", "Le train pour Paris part à 18 heures depuis le quai numéro quatre."},
        Phrase{"es", "ru", "El tren a Madrid sale a las seis de la tarde desde la vía número cuatro."},
        Phrase{"it", "ru", "Il treno per Roma parte alle 18 dal binario quattro."},
        Phrase{"pt", "ru", "O trem para Lisboa parte às 18 horas da plataforma quatro."},
        Phrase{"ja", "ru", "東京行きの電車は午後6時に4番線から出発します。"},
        Phrase{"zh", "ru", "去北京的火车下午六点从四号站台出发。"},
        Phrase{"ko", "ru", "서울로 가는 열차는 오후 6시에 4번 승강장에서 출발합니다."},
        Phrase{"ru", "ja", "Поезд в Токио отправляется с четвёртой платформы в шесть вечера."},
        Phrase{"ru", "zh", "Поезд в Пекин отправляется с четвёртой платформы в шесть вечера."},
        Phrase{"ru", "ko", "Поезд в Сеул отправляется с четвёртой платформы в шесть вечера."}
    };
    bool okay = true;
    for (auto test : cases) {
        char buffer[8192];
        const auto beginning = timestamp();
        const bool success = ASMTTranslate(model, test.source, test.target, test.text, buffer, sizeof(buffer));
        std::printf("%s->%s %.3fs: %s\n", test.source, test.target, timestamp() - beginning,
                    success ? buffer : "<error>");
        okay &= success;
    }
    std::printf("rss_mib_after %.1f\n", rss());
    ASMTFree(model);
    return okay ? 0 : 1;
}
