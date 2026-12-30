#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export TMPDIR="$PWD/build/tmp"
mkdir -p "$TMPDIR" build/fixtures
say_file() {
    local name="$1" voice="$2" phrase="$3"
    say -v "$voice" -o "build/fixtures/$name.aiff" "$phrase"
    afinfo "build/fixtures/$name.aiff" | awk '/audio bytes:/ { if ($3 < 1000) exit 1; found=1 } END { if (!found) exit 1 }'
}
say_file ru 'Milena (Русский (Россия))' 'Сегодня в семь часов я купил двадцать три яблока и четыре груши.'
say_file en Samantha 'Today at seven o’clock I bought twenty three apples and four pears.'
say_file mixed 'Milena (Русский (Россия))' 'Вчера мы запустили AutoSub на MacBook Pro и открыли YouTube.'
say_file long 'Milena (Русский (Россия))' 'Сегодня мы проверяем живые субтитры во время длинного рассказа. Сначала я открыл окно приложения, потом поставил чайник, вымыл двадцать три яблока и четыре груши, вынес на балкон старый стул, посмотрел на соседний дом, записал время и вернулся к столу, чтобы дочитать большую книгу о поездах и мостах, которая лежала возле зелёной лампы, когда неожиданно раздался короткий звонок. В конце мы услышали тихое слово маяк.'
if [ "${1:-}" = --major ]; then
    say_file ja Kyoko '東京行きの電車は午後六時に四番線から出発します。'
    say_file zh Tingting '去北京的火车下午六点从四号站台出发。'
    say_file ko Yuna '서울로 가는 열차는 오후 여섯 시에 사 번 승강장에서 출발합니다.'
    say_file de Anna 'Der Zug nach Berlin fährt heute um achtzehn Uhr von Gleis vier ab.'
    say_file fr Thomas 'Le train pour Paris part à dix-huit heures depuis le quai numéro quatre.'
    say_file es Mónica 'El tren a Madrid sale a las seis de la tarde desde la vía número cuatro.'
    say_file it Alice 'Il treno per Roma parte alle diciotto dal binario quattro.'
    say_file pt Luciana 'O trem para Lisboa parte às dezoito horas da plataforma quatro.'
fi

python3 - "${1:-}" <<'PY'
from pathlib import Path
import gzip
import hashlib
import json
import os
import shutil
import subprocess
import sys

catalog = json.loads(Path("Resources/Models.json").read_text())
fixtures = Path("build/fixtures")
codes = {"ru"} if sys.argv[1] != "--major" else {"ru", "ja", "zh-Hans", "ko", "de", "fr", "es", "it", "pt"}
packs = [catalog["vad"]] + [pack for pack in catalog["packs"] if codes.intersection(pack["languages"])]
if sys.argv[1] == "--major":
    packs.append(catalog["lid"])
for pack in packs:
    archive = fixtures / (pack["id"] + ".gz")
    def valid():
        if not archive.is_file() or archive.stat().st_size != pack["bytes"]:
            return False
        digest = hashlib.sha256()
        with archive.open("rb") as doc:
            for piece in iter(lambda: doc.read(65536), b""):
                digest.update(piece)
        return digest.hexdigest() == pack["sha256"]

    if not valid():
        url = f'https://huggingface.co/TelegramMessenger/TinyASR/resolve/{catalog["revision"]}/{pack["file"]}'
        temporary = archive.with_suffix(".part")
        subprocess.run(["curl", "--fail", "--location", "--silent", "--show-error", "--retry", "2", url,
                        "-o", str(temporary)], check=True)
        temporary.replace(archive)
        if not valid():
            archive.unlink()
            raise ValueError(f'{pack["id"]}: SHA-256 mismatch')

    with gzip.open(archive, "rb") as source, (fixtures / pack["id"]).open("wb") as dest:
        shutil.copyfileobj(source, dest)
PY
