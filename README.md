# Footy

A small macOS menu bar app, written in Zig, that reads text aloud with local
text-to-speech models. It has no Dock icon; a boot icon sits in the menu bar.

- Press a global shortcut to read the selected text in any app. If nothing is
  selected, it can read the clipboard instead.
- Press the shortcut again to stop.
- Optionally rewrites Markdown before reading: heading marks, bullets and
  table pipes are dropped, and tables and code blocks are announced.
- Models: Kokoro (8 languages, 49 voices) and Kitten (English, 8 voices),
  run on-device with [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx).
  Each model has its own settings (voice, speed, pauses, …).

AppKit is driven directly through the Objective-C runtime, so the code base
is Zig only (no Swift or Objective-C sources).

## Install

```sh
brew tap jcpoliveira/footy https://github.com/jcpoliveira/footy
brew install --cask jcpoliveira/footy/footy   # the full name also trusts the tap
```

## Release

```sh
git tag v0.1.0 && git push origin v0.1.0
```

The tag is the single source of truth for the version.
`.github/workflows/release.yml` builds with `-Dversion=0.1.0` (written into
`Info.plist`), publishes `Footy-0.1.0.zip` as a GitHub release, and commits the
new `version` and `sha256` to `Casks/footy.rb`. Local builds report `0.0.0-dev`.

## Requirements

- macOS 14+ on Apple Silicon (an x86_64 sherpa-onnx build is wired up but untested)
- Zig 0.17.1
- Internet access on the first build (the sherpa-onnx library is downloaded and checksum-verified)
- Accessibility permission for Footy, to read the selection in other apps
  (System Settings → Privacy & Security → Accessibility)

## Build and run

```sh
zig build            # builds zig-out/Footy.app
zig build test       # unit tests (Markdown conversion)
open zig-out/Footy.app
```

Then open the window from the menu bar icon. Download a model in **Models**,
select it with its radio button, and record a shortcut in **Settings**.

Data lives in `~/Library/Application Support/Footy/`: `models/` holds the
downloaded models and `settings/<model>.json` their settings. App-wide
options are stored in the app's user defaults (`dev.jco.footy`).

## Project structure

```
build.zig                 build: app bundle, sherpa-onnx download, frameworks, tests
tools/fetch-sherpa-onnx.sh  downloads and checksums the prebuilt sherpa-onnx C API
macos/Info.plist          bundle metadata (LSUIElement: menu-bar-only app)
assets/boot.svg           menu bar icon (template image)
src/
  main.zig                entry point
  app.zig                 status item, menu, window with tabs
  objc.zig                minimal Objective-C runtime bindings
  ui.zig                  AppKit view helpers (flipped pages, labels, buttons)
  settings.zig            Settings tab: shortcut recorder and app options
  hotkey.zig              global shortcut via Carbon RegisterEventHotKey
  selection.zig           selected text via Accessibility, falling back to a synthetic ⌘C
  markdown.zig            Markdown → speakable text (with tests)
  speech.zig              speech queue, streaming playback with AudioQueue, stop
  engine.zig              TTS engine interface and declarative settings
  model_settings.zig      per-model settings values, persisted as JSON
  settings_ui.zig         settings controls generated from an engine's settings
  models.zig              Models tab: list, active model, download and install
  sherpa_tts.zig          helpers shared by the sherpa-onnx engines
  kokoro.zig              Kokoro engine: languages, voices, synthesis
  kitten.zig              Kitten engine: voices, synthesis
  debug.zig               Debug tab: clipboard, spoken text, event log
```

## TODO

- [x] Emiji handling
- [ ] URL handling
- [ ] citation handling
- [ ] white space handling
- [ ] Code detection
- [ ] text cleaning
- [ ] read numbers normaly
- [ ] support abreviation list and custom pronunciation
- [ ]email cleaning (signatures and quoted replies)
- [ ] table handling
- [ ] lissening history and queue
- [ ] media keys support include next&prev
- [ ] cli integrations
- [ ] syncronus sentence higlighting
- [ ] model parking/loading
- [ ] better menu
- [ ] floating overlay
- [ ] 
- [ ] 
- [ ] Add [mlx-audio-swift](https://github.com/Blaizzy/mlx-audio-swift) as an
      engine backend, running models on the Apple Silicon GPU through MLX.
- [ ] Support Qwen3-TTS 0.6B.
- [ ] Support Qwen3-TTS 1.7B.
- [ ] Support Orpheus (3B).
- [ ] figure out if we can load a model (maybe SmolVLM-256M-Instruct) that can describe pictures, mermaid diagrams, etc
