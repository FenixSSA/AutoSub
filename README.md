# AutoSub

**Real-time, on-device subtitles, translation and translated speech for macOS.**

AutoSub listens to system audio from selected applications or the entire Mac, recognizes speech locally, and displays captions in a floating overlay. You can read the original, its translation, or both; optional local text-to-speech reads the translated text aloud. No cloud transcription service or API key is required.

[Русская инструкция](docs/README.ru.md)

## Features

- **Live captions:** [TinyASR](https://github.com/dkaraush/tinyasr) speech recognition, partial and final results, downloadable language packs, and optional TinyLID automatic language detection.
- **System audio:** capture all output or selected applications using Core Audio process taps; no virtual audio driver required. The original audio remains audible.
- **Translation:** local M2M100 INT8 (100 languages in the model catalog) or Apple Translation where available. Source and target languages are independently configurable.
- **Translated speech:** optional local KittenTTS voices with adjustable volume, pace, and adaptive timing. Choose subtitles only, voice plus subtitles, or voice only.
- **Native Mac interface:** SwiftUI/AppKit, menu bar controls, movable floating caption panel, customizable font, width, layout, colors, appearance and animation. Supports system/light/dark themes and Liquid Glass on supported versions of macOS.
- **Global shortcut:** `Control + Option + Command + S` by default, configurable in settings, with optional audible and visual feedback.
- **Model management:** explicitly downloaded, version-pinned model files with size and SHA-256 verification; remove unused packages in settings.

## Requirements

| Component | Requirement |
| --- | --- |
| Runtime | Apple Silicon Mac; macOS 14.2 or later |
| Apple Translation / native Liquid Glass | macOS 26 or later; availability varies by OS version and installed language pair |
| Source build | Xcode with macOS 26.4+ SDK (tested with Xcode 27.3), CMake, Rust via `rustup` (toolchain `1.95.0`), Git |
| Storage | Depends on downloaded language/model packs; build output and compiler caches require additional space |

The app has been developed and tested on a MacBook Pro M5 Pro. Older supported OS versions and other Apple Silicon Macs have not been exhaustively tested. Intel Macs are not currently targeted.

## Build and run

Clone the repository on an Apple Silicon Mac. Install Xcode and CMake, then install the pinned Rust toolchain (if not already installed). The source dependencies are pinned under `Vendor/`; the official Sherpa-ONNX/ONNX Runtime binary archive is downloaded from its pinned upstream release on the first source build and checked against SHA-256. A fresh clone requires network access for this step, or a pre-populated verified cache. No Python or hosted AI service is needed at runtime.

```sh
git clone https://github.com/FenixSSA/AutoSub.git
cd AutoSub
rustup toolchain install 1.95.0 --profile minimal
bash Scripts/build.sh
open build/AutoSub.app
```

If needed, make sure the full Xcode installation is selected before building. The build uses local ad-hoc code signing; it does not create a notarized distribution. There is no prebuilt AutoSub application or Sherpa binary archive in the repository. Place the official archive at `build/Speaker/downloads/sherpa-onnx-v2.0.1-arm64.tar.bz2` for a verified offline rebuild. All generated build output, compiler caches and test fixtures are kept in `build/` and excluded from Git.

## Getting started

1. Open **AutoSub**, select a recognition language and download its model pack under **Languages & Models**. Download TinyLID separately if you want automatic language detection.
2. Under **Capture**, select all system output or specific applications, and press **Start**. Approve macOS system audio capture if prompted; the app does not require access to the screen's pixels or microphone for this workflow.
3. Open **Translation**, select a target language and a translation engine; prepare the required local language packs. Select original, translated or bilingual captions as desired.
4. Under **Appearance**, adjust fonts, width, opacity, alignment and position. The overlay normally ignores mouse input; use its explicit repositioning mode to move or resize it.
5. For translated speech, open **Voice**, download a supported voice package and enable translation playback. Speech output is off by default.
6. Start or stop capture from the menu bar or global shortcut. Stop ends capture and hides subtitles.

## Models and offline use

| Task | Model / engine | Example size / scope |
| --- | --- | --- |
| Recognition | TinyASR INT4 + Silero VAD | 31.9 MiB for the shared Russian/English/Ukrainian pack; shared VAD ~1.85 MiB |
| Language identification | TinyLID | Optional, downloaded separately |
| Translation | M2M100 418M INT8 via CTranslate2 + SentencePiece | ~473 MiB download; 100 languages in model catalog |
| Translation | Apple Translation | System-managed on-device language packs where supported |
| Voice | KittenTTS Nano / Pico | Example Russian Nano voice package ~10.4 MiB; eight supported languages in current Nano catalog |

The application uses the chosen engines locally once their packages are installed. Recognition, translation and speech coverage are not identical. Language lists and exact checksums live in [`Resources/Models.json`](Resources/Models.json), [`Resources/TranslationModels.json`](Resources/TranslationModels.json) and [`Resources/Voices.json`](Resources/Voices.json). Downloaded model weights are not tracked in this repository.

## Privacy and limitations

- AutoSub does not save or send live audio, recognized text or voice embeddings. Model downloads use explicitly requested, pinned upstream assets; Apple manages its own translation packages and system policies. Local settings and models reside in `~/Library/Application Support/AutoSub`.
- Recognition and translation may be inaccurate, especially for overlapping speech, loud music, names, unusual pronunciations and quick language switches. Automatic language detection is not simultaneous mixed-language transcription.
- Protected audio, exclusive full-screen applications and some games may restrict capture or overlay presentation; AutoSub does not bypass these restrictions.
- Speaker identification/color attribution, automatic speaker-specific voice selection and original-audio ducking are **experimental or disabled in the working application**. Diagnostic code is retained for testing, not advertised as a shipping feature.
- Real-time speech output has recognition, translation and synthesis delay. It is optional and does not replace the source audio.

## Development and contributing

The application is native Swift, SwiftUI and AppKit with small C/C++ bridges to local speech and translation engines. `Source/` contains the app, `Scripts/` its local build and test entry points, `Tests/` test cases, `Resources/` model catalogs and attribution, and `Vendor/` pinned dependencies.

For local development, run the applicable targeted tests after building. These scripts can generate synthetic speech fixtures and download additional pinned models; review their prerequisites before running them.

```sh
bash Scripts/make-fixtures.sh --major
bash Scripts/test.sh --major
bash Scripts/test-settings.sh --major
bash Scripts/test-model-transfer.sh
```

Please report reproducible issues with the macOS version, Mac model, engine and language pair, and steps to reproduce. Use synthetic/public test material and redact any personal transcripts, audio, paths or secrets. Contributions should preserve local processing, privacy, runtime resource bounds, and the existing hotkey/overlay behavior. Keep generated artifacts and downloaded model weights out of source control.

## License and credits

Copyright © 2026 FenixSSA and contributors.

Original AutoSub code is licensed under the [Apache License 2.0](LICENSE); see [NOTICE](NOTICE). Third-party source, models, libraries and pronunciation data retain their original, separate licenses. In particular, eSpeak NG is distributed as a standalone GPL-3.0 program and its corresponding source is included in `Vendor/Voice/`. The application invokes it as a separate process; the root license does not relicense eSpeak NG or other third-party components.

See the [third-party notices](Resources/Third-Party-Notices.txt), [speech notices](Resources/Speech-Notices.txt), [ONNX Runtime third-party notices](Resources/ONNX-Runtime-ThirdPartyNotices.txt) and [Sherpa-ONNX component notices](Resources/Sherpa-ONNX-Components-Notices.txt). Thanks to TinyASR, Silero, Meta AI, CTranslate2, SentencePiece, KittenML, Sherpa-ONNX, ONNX Runtime, eSpeak NG, and all their contributors.
