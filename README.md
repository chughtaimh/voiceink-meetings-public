<div align="center">

<img src="assets/app-icon.png" width="92" alt="VoiceInk Meetings app icon">

# VoiceInk Meetings

**Record, transcribe, identify speakers, and summarize every meeting — 100% on your Mac.**

<sub>macOS 15+ Apple Silicon &nbsp;·&nbsp; Swift 6.2 &nbsp;·&nbsp; 100% On-Device &nbsp;·&nbsp; No BlackHole &nbsp;·&nbsp; Zero Cloud</sub>

<br>

[Overview](#at-a-glance) · [Tour](#see-it-in-action) · [Highlights](#zero-driver-dual-track-recording) · [Architecture](#architecture) · [Storage](#storage) · [Quick Start](#quick-start) · [CLI](#automation--cli)

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/hero-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="assets/hero-light.png">
  <img alt="VoiceInk Meetings hero showcase on macOS" src="assets/hero-light.png" width="100%">
</picture>

<br>

**`0 bytes`** sent to cloud &nbsp;&nbsp;·&nbsp;&nbsp; **`0.04 ms`** on-device speaker match &nbsp;&nbsp;·&nbsp;&nbsp; **`5.6 MB/hr`** Opus archive with NoLACE

</div>

<br>

---

## At a Glance

Everything a native macOS meeting recorder needs — dual-track capture, word-level transcription, voice-print recognition, and Apple Intelligence notes — running privately on Apple Silicon.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/bento-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="assets/bento-light.png">
  <img alt="VoiceInk Meetings capabilities overview" src="assets/bento-light.png" width="100%">
</picture>

<br>

---

## See It in Action

From live dual-track capture to word-synced transcripts, inline voice-print confirmation, ear-check review, and on-device settings & dictionary controls.

<img src="assets/demo-tour.gif" alt="VoiceInk Meetings interactive product tour" width="100%">

<br>

---

### Zero-Driver Dual-Track Recording

Core Audio Process Taps (macOS 14.2+) capture your microphone (`mic.caf`, always **Me**) and call audio (`system.caf`) cleanly without BlackHole or virtual audio drivers. Start or stop from any app with `⌃⌥⌘M` via Carbon hotkeys — no Accessibility permission required.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/spotlight-record-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="assets/spotlight-record-light.png">
  <img alt="Zero-driver dual-track recording with live mic and call audio meters" src="assets/spotlight-record-light.png" width="100%">
</picture>

<br>

### Voice-Print Speaker ID That Respects Your Ear

Reuses the WeSpeaker ResNet34 embeddings already computed during pyannote diarization — zero extra transcription time and `0.04 ms` matching per meeting. Approved people are auto-tagged silently; everyone else appears in an inline voice-print popover with side-by-side playable audio clips.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/spotlight-speakerid-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="assets/spotlight-speakerid-light.png">
  <img alt="Inline voice-print Speaker ID popover with side-by-side playable audio clips" src="assets/spotlight-speakerid-light.png" width="100%">
</picture>

<br>

### After-Meeting Ear-Check & Duplicate Protection

Confirm new or uncertain voices right after a call in seconds, directly from short audio clips. Catch look-alike or duplicate speaker profiles by ear before merging anything.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/spotlight-review-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="assets/spotlight-review-light.png">
  <img alt="After-meeting ear-check sheet and duplicate speaker review queue" src="assets/spotlight-review-light.png" width="100%">
</picture>

<br>

---

## Architecture

Everything stays on Apple Silicon — from raw microphone buffers to finished meeting notes. *(Local Parakeet ASR and the ~21 MB pyannote diarizer download once on first use into `~/Library/Application Support/FluidAudio/Models`; zero meeting audio or transcripts ever leave your Mac.)*

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/pipeline-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="assets/pipeline-light.png">
  <img alt="On-device audio capture, transcription, diarization, Speaker ID, and Apple Intelligence pipeline" src="assets/pipeline-light.png" width="100%">
</picture>

```text
~/Documents/VoiceInk Meetings/YYYY-MM-DD HH.MM - Meeting Title/
├── audio.m4a          # Mixed playback audio (HE-AAC 32 kbps; audio.opus once archived)
├── transcript.md      # Structured Apple Intelligence notes + speaker-attributed transcript
├── transcript.json    # Turns, word-level timestamps, speakers, and engine metadata
├── mic.caf            # Original microphone track (retained 30 days by default, or pinned)
└── system.caf         # Original call audio track (retained 30 days by default, or pinned)
```

Reads existing **Meeting Scribe** libraries directly, imports `mp4`, `mov`, `m4a`, `mp3`, and `wav` via drag-and-drop, and applies your shared **VoiceInk** personal dictionary read-only.

<br>

---

## Storage

180 hours of searchable meeting audio in a single gigabyte — verified before a single byte is swapped.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/storage-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="assets/storage-light.png">
  <img alt="VoiceInk Meetings tiered storage architecture and footprint comparison" src="assets/storage-light.png" width="100%">
</picture>

<details>
<summary><strong>Codec presets, retention &amp; verification details</strong></summary>

- **Active mixed audio (`audio.m4a`):** Mono HE-AAC v1 **32 kbps** default (~15 MB/hr), alongside **Compact (24 kbps)** and **High (64 kbps)** presets. Optional **Keep compact video** for imported screen recordings encodes HEVC ≤1080p at 5 fps (~96 MB/hr).
- **Raw dual tracks (`mic.caf` + `system.caf`):** Retained **30 days** by default for bit-exact reprocessing, then moved to Trash unless pinned (`Keep tracks`).
- **Archive tier (`audio.opus`):** Automatically activates after **90 days** by default (Settings: 30 days, 1 year, or Never), encoding mono Opus **12 kbps** (~5.6 MB/hr) via bundled `libopus` 1.6.1. In-app playback runs **NoLACE + bandwidth extension**; ASR always reads the plain decode.
- **Verify-then-swap guarantee:** Every output is encoded alongside the original and verified before swapping — clean container open, duration within **±0.1 s**, full decode pass, and loudness-envelope correlation at **10 / 50 / 90%**. Originals move to `~/Library/Application Support/VoiceInk Meetings/Compaction backup/<date>/` with a SHA-256 `manifest.json` and one-click **Undo** in Settings.

</details>

<br>

---

## Quick Start

**Requirements:** macOS 15+ (Apple Silicon) and Xcode / Swift 6.2+ *(on-device Apple Intelligence meeting notes require macOS 26+ with Apple Intelligence enabled)*. `FluidAudio` is pinned in [`Package.swift`](Package.swift) to tested revision `5be40c5`.

```bash
git clone https://github.com/chughtaimh/voiceink-meetings-public.git
cd voiceink-meetings-public
scripts/build-app.sh
cp -R "build/VoiceInk Meetings.app" /Applications/
```

To preserve macOS **Microphone** and **Screen & System Audio Recording** permissions across rebuilds, sign with a stable local certificate:

```bash
scripts/build-app.sh --identity "<certificate name or SHA-1>"
```

<br>

---

## Automation & CLI

Control the running menu-bar app from Shortcuts, Raycast, Alfred, or scripts:

```bash
open voiceinkmeetings://start    # Start recording (also: stop, toggle)
open voiceinkmeetings://show     # Bring the main window forward
open voiceinkmeetings://process-pending
```

<details>
<summary><strong>Full CLI reference</strong></summary>

```bash
BIN="/Applications/VoiceInk Meetings.app/Contents/MacOS/VoiceInkMeetings"

# Processing, imports & notes
"$BIN" --process <staging-folder> [--out <library>] [--keep] [--asr v3] [--no-notes]
"$BIN" --import <audio-or-video-file> [--out <library>] [--asr v3] [--no-notes]
"$BIN" --import-chatgpt <chatgpt-meetings-export.json> [--out <library>]
"$BIN" --notes <meeting-folder>
"$BIN" --rename-speaker <meeting-folder> <label> <new-name>

# Storage compaction, archival & verification
"$BIN" --compact-library [--dry-run] [--include-video] [--limit N] [--jobs N] [--only <folder>] [--out <library>]
"$BIN" --archive-library [--days 90] [--dry-run] [--limit N] [--jobs N] [--only <folder>] [--out <library>]
"$BIN" --audit-compaction
"$BIN" --undo-compaction [--out <library>]
"$BIN" --encode-opus <audio-file> <out.opus>
"$BIN" --test-opus-player <file.opus> <seek-s> <duration-s> <out.wav> [--plain]

# On-device Speaker ID
"$BIN" --speaker-id-build [--library <dir>] [--limit N]
"$BIN" --speaker-id-report
"$BIN" --speaker-id-tag <meeting-folder>
"$BIN" --speaker-id-scan [--library <dir>] [--limit N]
"$BIN" --speaker-id-selftest

# Diagnostics
"$BIN" --launch-guard-status
```

</details>

<details>
<summary><strong>Engineering docs &amp; research</strong></summary>

- [`PROJECT_BRIEF.md`](PROJECT_BRIEF.md) — Architecture, design principles, and local-vs-cloud pipeline breakdown
- [`docs/SPEAKER_ID_RESEARCH.md`](docs/SPEAKER_ID_RESEARCH.md) — Benchmark of 16 speaker embedding models, calibration, and operating thresholds
- [`design/speaker-id/SPEC.md`](design/speaker-id/SPEC.md) — Speaker ID UX specification, review queue rules, and backend mapping
- [`docs/STORAGE_RESEARCH.md`](docs/STORAGE_RESEARCH.md) — Codec, WER, diarization, and dual-track retention benchmarks (HE-AAC 32 kbps)
- [`docs/STORAGE_RESEARCH_2.md`](docs/STORAGE_RESEARCH_2.md) — Ultra-low-bitrate & neural codec study leading to the Opus 12 kbps archive tier
- [`docs/MIGRATION_LOG.md`](docs/MIGRATION_LOG.md) — Production library compaction verification log and edge-case notes

</details>

<br>

---

## Inspiration

VoiceInk Meetings is inspired by the original [VoiceInk](https://tryvoiceink.com) application ([GitHub](https://github.com/Beingpax/VoiceInk)).
