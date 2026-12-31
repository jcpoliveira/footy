# Footy

A small macOS menu bar app, written in Zig, that reads text aloud with local
text-to-speech models. Inspired by amazin STT app [Handy](https://handy.computer/). 

- Press a global shortcut to read the selected text in any app. If nothing is
  selected, it can read the clipboard instead.
- Press the shortcut again to stop.
- Optionally rewrites Markdown before reading: heading marks, bullets and
  table pipes are dropped, and tables and code blocks are announced.
- Optionally shortens URLs to their domain: `https://www.github.com/a/b` is
  read as "link to github.com".
- Models: Kokoro (8 languages, 49 voices) and Kitten (English, 8 voices),
  run on-device with [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx).
- Disclaimer: This project makes extensive use of AI Assisted technics. 
- Disclaimer: Portions of this codebase were generated via AI-assisted generaton.
  This project is provided "as-is" without warranty of any kind, express or implied.


## Install

```sh
brew tap jcpoliveira/footy https://github.com/jcpoliveira/footy
brew install --cask jcpoliveira/footy/footy   # the full name also trusts the tap

```

## Requirements

- macOS 14+ on Apple Silicon (an x86_64 sherpa-onnx build is wired up but untested)
- Zig 0.17.1
- Internet access on the first build (the sherpa-onnx library is downloaded and checksum-verified)
- Accessibility permission for Footy, to read the selection in other apps
  (System Settings → Privacy & Security → Accessibility)

## Build and run

```sh
zig build            # builds zig-out/Footy.app
zig build test       # unit tests (Markdown, URLs, emoji, text pieces)
open zig-out/Footy.app
```

Then open the window from the menu bar icon. Download a model in **Models**,
select it with its radio button, and record a shortcut in **Settings**.

Data lives in `~/Library/Application Support/Footy/`: `models/` holds the
downloaded models and `settings/<model>.json` their settings.

## TODO

- [x] Markdown table handling
- [x] Emiji handling
- [ ] better menu
- [ ] URL handling
- [ ] citation handling
- [ ] white space handling
- [ ] Code detection
- [ ] text cleaning
- [ ] read numbers normaly
- [ ] support abreviation list and custom pronunciation
- [ ] email cleaning (signatures and quoted replies)
- [ ] history and queue
- [ ] media keys support include next&prev
- [ ] cli integrations
- [ ] syncronus sentence higlighting
- [ ] model parking/loading
- [ ] floating overlay
- [ ] Add [mlx-audio-swift](https://github.com/Blaizzy/mlx-audio-swift) as an engine backend, running models on the Apple Silicon GPU through MLX.
- [ ] Support Qwen3-TTS 0.6B.
- [ ] Support Qwen3-TTS 1.7B.
- [ ] Support Orpheus (3B).
- [ ] Support Ming-3.0-tts (0.5B).
- [ ] Support Phonon (31M).
- [ ] Support [kokoro_tts_eu_pt](https://huggingface.co/logus2k/kokoro_tts_eu_pt) for European Portuguese (pt-PT), using [TugaPhone](https://github.com/TigreGotico/tugaphone) for phonemization instead of espeak-ng.
- [ ] figure out if we can load a model (maybe SmolVLM-256M-Instruct) that can describe pictures, mermaid diagrams, etc
