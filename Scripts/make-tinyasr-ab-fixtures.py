#!/usr/bin/env python3
"""Create the shared TinyASR A/B fixtures locally with macOS system voices."""

from array import array
import gzip
from hashlib import sha256
import json
from pathlib import Path
from random import Random
import subprocess
import sys
from tempfile import TemporaryDirectory
import wave

RATE = 16_000
VOICES = {"ru": "Milena (Русский (Россия))", "en": "Samantha", "uk": "Lesya"}


def quiet(ms):
    return array("h", [0]) * (RATE * ms // 1000)


def speech(scratch, language, text):
    aiff = scratch / "speech.aiff"
    wav = scratch / "speech.wav"
    subprocess.run(["say", "-v", VOICES[language], "-r", "170", "-o", str(aiff), text], check=True)
    subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(aiff), str(wav)],
                   check=True)
    pcm = array("h")
    with wave.open(str(wav), "rb") as audio:
        if (audio.getnchannels(), audio.getsampwidth(), audio.getframerate()) != (1, 2, RATE):
            raise ValueError(f"Unexpected PCM format from voice {VOICES[language]}")
        pcm.frombytes(audio.readframes(audio.getnframes()))
    active = [index for index, sample in enumerate(pcm) if abs(sample) >= 64]
    if not active:
        raise ValueError(f"No speech from voice {VOICES[language]}")
    result = pcm[max(active[0] - 320, 0):active[-1] + 321]
    aiff.unlink()
    wav.unlink()
    return result


def room_noise():
    rng = Random(197)
    background = 0
    pcm = array("h")
    for frame in range(5 * RATE):
        background = (7 * background + rng.randint(-950, 950)) // 8
        hum = 28 if frame % 320 < 160 else -28
        pcm.append(background + hum)
    return pcm


def digest(stream):
    result = sha256()
    for block in iter(lambda: stream.read(65_536), b""):
        result.update(block)
    return result.hexdigest()


def main():
    project = Path(__file__).resolve().parent.parent
    output = project / "build/tinyasr-ab/fixtures"
    output.mkdir(parents=True, exist_ok=True)
    cases = []

    def save(name, language, pcm, text="", **timing):
        filename = name + ".wav"
        audio = output / filename
        with wave.open(str(audio), "wb") as wav:
            wav.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
            wav.writeframes(pcm.tobytes())
        cases.append({
            "id": name, "wav": filename, "language": language, "reference": text,
            "frames": len(pcm), "sha256": sha256(audio.read_bytes()).hexdigest(), **timing,
        })

    with TemporaryDirectory(dir=output.parent) as temp:
        scratch = Path(temp)
        for name, lang, text in (
            ("ru-stop", "ru", "Стоп."),
            ("ru-short-ready", "ru", "Всё готово."),
            ("ru-short-open", "ru", "Открой окно."),
            ("en-short-stop", "en", "Stop."),
            ("en-short-ready", "en", "All set."),
            ("en-short-open", "en", "Open the door."),
            ("uk-smoke", "uk", "Відчини вікно."),
        ):
            pcm = speech(scratch, lang, text)
            save(name, lang, pcm + quiet(1600), text, speech_start_frame=0, speech_end_frame=len(pcm))
            if name == "ru-stop":
                leading = quiet(1200)
                save("ru-stop-leading", lang, leading + pcm + quiet(1600), text,
                     speech_start_frame=len(leading), speech_end_frame=len(leading) + len(pcm))

        normal = "Сегодня я открыл окно и поставил чайник. На столе лежали два яблока."
        pcm = speech(scratch, "ru", normal)
        save("ru-normal", "ru", pcm + quiet(1600), normal,
             speech_start_frame=0, speech_end_frame=len(pcm))

        before = "Мы закрыли дверь."
        after = "Маяк снова виден."
        first = speech(scratch, "ru", before)
        second = speech(scratch, "ru", after)
        after_frame = len(first) + len(quiet(2400))
        save("ru-after-pause", "ru", first + quiet(2400) + second + quiet(1600),
             before + " " + after, speech_start_frame=0, speech_end_frame=after_frame + len(second),
             pause_start_frame=len(first), after_pause_frame=after_frame, after_pause_first_word="маяк")

    for lang in ("ru", "en"):
        save("silence-" + lang, lang, quiet(5000))
        save("room-like-noise-" + lang, lang, room_noise())

    catalog = json.loads((project / "Resources/Models.json").read_text())
    model = next(pack for pack in catalog["packs"] if pack["id"] == "en-ru-uk.tzf")
    local_models = project / "build/fixtures"
    assets = {}
    for asset in (model, catalog["vad"]):
        filename = asset["id"]
        archive = local_models / (filename + ".gz")
        with archive.open("rb") as source:
            if digest(source) != asset["sha256"]:
                raise ValueError(f"Archive SHA-256 mismatch: {archive}")
        with gzip.open(archive, "rb") as unpacked, (local_models / filename).open("rb") as local:
            checksum = digest(unpacked)
            if checksum != digest(local):
                raise ValueError(f"Unpacked SHA-256 mismatch: {filename}")
        assets[filename] = {"archive_sha256": asset["sha256"], "sha256": checksum}
    manifest = {
        "version": 1, "sample_rate": RATE, "channels": 1, "format": "PCM s16le WAV",
        "chunk_frames": 512, "api": catalog["api"], "threads": 1, "beam": 0, "low_cpu": True,
        "model_revision": catalog["revision"], "assets": assets, "cases": cases,
    }
    (output / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n",
                                          encoding="utf-8")
    print(output)


if __name__ == "__main__":
    if sys.byteorder != "little":
        raise SystemExit("Fixture generation requires a little-endian host")
    main()
