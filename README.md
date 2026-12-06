# UrVoice — Offline AI Voice-to-Text for Windows

Speak Bengali, English, or mixed Bengali-English, and get real text —
processed **fully offline** on your own computer with a local Whisper
model. No audio is ever uploaded.

## What it does

- **Record** from any microphone (pick your device), with pause / resume /
  cancel, live level meter and timer
- **Transcribe offline** with whisper.cpp (`whisper-cli`) — Bengali,
  English, or auto-detect
- **Floating microphone widget** — compact always-on-top pill you can drag
  anywhere; global shortcuts (Ctrl+Shift+R to record, Ctrl+Shift+U to
  show/hide)
- **Model manager** — download Tiny / Base / Small / Medium / Large-v3
  models in-app, with progress, cancel, size verification and delete
- **Transcription editor** — edit, copy, retry, accept
- **History** — searchable, editable, deletable (text only, never audio)
- **Settings** — language, microphone, model, theme (dark/light),
  shortcuts, storage
- **Privacy** — microphone only starts when you press it; recordings are
  temporary and auto-deleted; history stores text only

## How it is built

This is a Flutter desktop app. The Windows `.exe` is built on a cloud
Windows machine with GitHub Actions (`.github/workflows/build-windows.yml`):

1. `flutter build windows --release`
2. whisper.cpp v1.9.6 is built from source (`whisper-cli.exe`)
3. The Tiny model (`ggml-tiny.bin`, 75 MB) is downloaded and bundled so
   the app works offline immediately
4. Everything is zipped as `UrVoice-Windows.zip`

Download the artifact from the Actions tab, unzip, and run `UrVoice.exe`.

## Build locally (Windows PC with Flutter + Visual Studio 2022)

```bat
flutter config --enable-windows-desktop
flutter pub get
flutter build windows --release
```

Then copy `whisper-cli.exe` (+ its DLLs) and a `models/ggml-tiny.bin`
next to `build/windows/x64/runner/Release/UrVoice.exe`.

## Tech

- Flutter 3.50.2 / Dart 3.14
- `record` for microphone capture (16 kHz mono PCM WAV)
- `whisper.cpp` for local speech recognition
- `window_manager` + `hotkey_manager` for the floating widget
