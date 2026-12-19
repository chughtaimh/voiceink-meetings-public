<div align="center">

<img src="assets/app-icon.png" width="108" alt="VoiceInk Meetings app icon">

# VoiceInk Meetings

**Native macOS menu-bar meeting recorder with 100% on-device transcription, speaker diarization, voice-print Speaker ID, and Apple Intelligence notes.**  
No BlackHole. No accounts. No cloud APIs.

[![macOS 15+ · Apple Silicon](https://img.shields.io/badge/macOS_15%2B-Apple_Silicon-2d333b?style=flat-square&logo=apple&logoColor=white)](#quick-start)
[![Swift 6.2](https://img.shields.io/badge/Swift-6.2-c45b2c?style=flat-square&logo=swift&logoColor=white)](#quick-start)
[![100% On-Device](https://img.shields.io/badge/Processing-100%25_On--Device-2e7d5b?style=flat-square)](#how-it-works)
[![Zero Cloud · No API Keys](https://img.shields.io/badge/Zero_Cloud-No_API_Keys-4a5568?style=flat-square)](#key-capabilities)
[![Parakeet V3 · Apple Intelligence](https://img.shields.io/badge/Parakeet_V3-Apple_Intelligence-3b5998?style=flat-square)](#how-it-works)

[Features](#key-capabilities) · [Visual Tour](#visual-tour) · [How It Works](#how-it-works) · [Storage](#storage-tiers-at-a-glance) · [Quick Start](#quick-start) · [CLI](#command-line--automation)

<br>

<img src="assets/demo-walkthrough.gif" alt="VoiceInk Meetings walkthrough" width="100%">

<sub>From dual-track recording to on-device transcript, inline voice-print confirmation, ear-check review, and local model settings.</sub>

</div>

---

## Key Capabilities

| Capability | What It Does |
| :--- | :--- |
| **Zero-Driver Dual-Track Capture** | Records your microphone (`mic.caf`, always **Me**) and call audio (`system.caf` from Zoom, Meet, Teams, or any app) via macOS Core Audio Process Taps (macOS 14.2+) — no BlackHole or virtual audio drivers. Streams crash-safe AAC-in-CAF directly to disk. |
| **On-Device ASR & Diarization** | Runs **Parakeet Ultra** (FluidAudio V3 post-trained by Moondream, with automatic fallback to V3) for word-timestamped transcription alongside **pyannote `community-1`** offline diarization. Suppresses acoustic echo on speakerphone calls and separates in-room voices (`Me`, `Room 1…`, `Speaker 1…`). |
| **Voice-Print Speaker ID with Ear-Check** | Reuses the WeSpeaker ResNet34 voice vectors already produced during diarization (0 s extra transcription time, 0.04 ms match). Auto-tags speakers you approve, surfaces inline suggestions and an after-meeting review sheet, and catches duplicate or sound-alike profiles with playable audio clips before merging. |
| **Private Apple Intelligence Notes** | Generates a meeting title, overview, key points, decisions, and action items locally using macOS Apple Intelligence. Long multi-hour meetings are summarized in chunks and combined — nothing leaves your Mac. |
| **Open Plain-File Library & Universal Import** | Saves every meeting to a standard folder (`YYYY-MM-DD HH.MM - Meeting/`) with `transcript.md`, `transcript.json` (including word-level timestamps), and mixed audio. Drag-and-drop imports `mp4`, `mov`, `m4a`, `mp3`, and `wav`; reads Meeting Scribe libraries directly; applies VoiceInk's personal dictionary read-only. |
| **Verified Storage Tiers** | Compacts active audio to **~15 MB/hr** (HE-AAC 32 kbps) and archives older meetings to **~5.6 MB/hr** (Opus 12 kbps via bundled `libopus` 1.6.1 with NoLACE + bandwidth-extension playback). Every swap is verified against the original, backed up with SHA-256 manifests, and reversible with one click. |

---

## Visual Tour

### Record & Live Transcript

<table>
  <tr>
    <td width="100%" align="center">
      <img src="assets/screen-record.png" alt="Record screen with dual-track live meters" width="100%">
      <br>
      <sub><b>Record</b> — Dual-track live mic and call-audio meters, session statistics, and quick access to recent meetings.</sub>
    </td>
  </tr>
  <tr>
    <td width="100%" align="center">
      <img src="assets/screen-transcript.png" alt="Transcript viewer with inline voice-print confirmation popover" width="100%">
      <br>
      <sub><b>Meetings & Transcript</b> — Follow-along playback, full-text search, structured notes, and inline voice-print confirmation with side-by-side audio clips.</sub>
    </td>
  </tr>
</table>

### Speaker ID, Ear-Check & Review Queue

<table>
  <tr>
    <td width="50%" align="center" valign="top">
      <img src="assets/screen-review-sheet.png" alt="After-meeting ear-check confirmation sheet" width="100%">
      <br>
      <sub><b>After-Meeting Ear-Check</b> — Confirm uncertain speakers right after transcription using short, playable audio clips.</sub>
    </td>
    <td width="50%" align="center" valign="top">
      <img src="assets/screen-people.png" alt="People and voice prints roster" width="100%">
      <br>
      <sub><b>People & Voice Prints</b> — Roster of recognized and still-learning speakers, per-person auto-naming switches, and readiness streaks.</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center" valign="top">
      <img src="assets/screen-person-details.png" alt="Person voice-print details and source meetings" width="100%">
      <br>
      <sub><b>Voice-Print Provenance</b> — Inspect source meetings, verify or remove individual clips, and review match confidence bands.</sub>
    </td>
    <td width="50%" align="center" valign="top">
      <img src="assets/screen-review-queue.png" alt="Smart review queue for duplicate and sound-alike speakers" width="100%">
      <br>
      <sub><b>Smart Review Queue</b> — Catches potential duplicate or sound-alike profiles and lets you compare voice clips by ear before merging.</sub>
    </td>
  </tr>
</table>

### Settings, Models & Dictionary

<table>
  <tr>
    <td width="100%" align="center">
      <img src="assets/screen-settings.png" alt="Settings panel with Apple Intelligence notes, Speaker ID controls, and shared VoiceInk dictionary" width="100%">
      <br>
      <sub><b>Settings</b> — On-device Apple Intelligence notes, Speaker ID recognition &amp; approval controls, and shared VoiceInk dictionary corrections (alongside global hotkeys and storage tier controls in the same panel).</sub>
    </td>
  </tr>
</table>

---

## How It Works

```mermaid
flowchart TD
    subgraph Capture["1. Dual-Track Capture (On-Device)"]
        MIC["mic.caf (Your Microphone)"]
        SYS["system.caf (Core Audio Process Tap)"]
    end

    subgraph Engine["2. Speech & Speaker Pipeline (On-Device)"]
        ASR["Parakeet Ultra / V3 ASR (Word Timestamps)"]
        DIAR["pyannote community-1 Offline Diarization"]
        ECHO["Echo Suppression & In-Room Separation"]
        SPKID["Voice-Print Speaker ID (WeSpeaker ResNet34)"]
    end

    subgraph Output["3. Notes, Library & Storage (On-Device)"]
        NOTES["Apple Intelligence Notes (Chunked Map-Reduce)"]
        LIB["Plain-File Meeting Folder (transcript.md + transcript.json + audio.m4a)"]
        ARCHIVE["Verified Compaction & Opus 12 kbps Archive"]
    end

    MIC --> ASR
    SYS --> ASR
    MIC --> DIAR
    SYS --> DIAR
    ASR --> ECHO
    DIAR --> ECHO
    ECHO --> SPKID
    SPKID --> NOTES
    SPKID --> LIB
    NOTES --> LIB
    LIB --> ARCHIVE
```

1. **Record (or Import):** `mic.caf` and `system.caf` stream as crash-safe AAC-in-CAF to `~/Library/Application Support/VoiceInk Meetings/Recordings/<timestamp>/`. If processing is ever interrupted, the menu offers **Process Pending Recordings**.
2. **Transcribe & Diarize:** Parakeet Ultra (from `~/Library/Application Support/FluidAudio/Models`, falling back to V3) transcribes both tracks with word-level timestamps while pyannote `community-1` separates remote and in-room speakers (`Me`, `Room 1…`, `Speaker 1…`). Acoustic echo from open speakers is filtered automatically.
3. **Identify & Summarize:** Inline voice vectors are matched against your local voice prints (`0.04 ms` per meeting) to auto-tag approved speakers or propose ear-check suggestions. Apple Intelligence then writes a structured summary, decisions, action items, and title.
4. **Save as Plain Files:** Every meeting lands in `~/Documents/VoiceInk Meetings` (or an existing Meeting Scribe library folder) as a portable, inspectable folder:

```text
2026-12-19 10.00 - Q4 Architecture Review/
├── audio.m4a          # Mixed playback audio (HE-AAC 32 kbps; audio.opus after archival)
├── transcript.md      # Human-readable notes + speaker-attributed transcript
├── transcript.json    # Structured turns, word timestamps, speakers, and engine metadata
├── mic.caf            # Original mic track (retained 30 days by default, or pinned)
└── system.caf         # Original call track (retained 30 days by default, or pinned)
```

---

## Storage Tiers at a Glance

| Tier | Files | Format & Bitrate | Footprint | Retention & Behavior |
| :--- | :--- | :--- | ---: | :--- |
| **Raw Dual Tracks** | `mic.caf` + `system.caf` | AAC-in-CAF (as recorded) | ~75 MB/hr | Kept **30 days** by default (`engine.tracks.keep_until`) for bit-exact reprocessing, then moved to Trash unless pinned (`Keep tracks`). Imports do not duplicate raw tracks. |
| **Active Mixed Audio** | `audio.m4a` *(optional `audio.mp4`)* | Mono HE-AAC v1 **32 kbps** (48 kHz) default · Compact 24 kbps · High AAC 64 kbps | **~15 MB/hr** | Permanent playback & re-transcription copy. Idle background compaction shrinks >64 kbps folders automatically. Optional **Keep compact video** for imports saves HEVC ≤1080p at 5 fps (~96 MB/hr). |
| **Archive Tier** | `audio.opus` | Mono Opus **12 kbps** in Ogg (`libopus` 1.6.1, bundled in `Sources/COpus`) | **~5.6 MB/hr** | Activated automatically after **90 days** by default (Settings: 30 days, 1 year, or Never). Encoded from original tracks when available. In-app playback uses **NoLACE + bandwidth extension**; ASR always reads the plain decode. |

> [!NOTE]
> **Safety Guarantee:** Compaction and archival never delete files in place. Every output is encoded beside the original and verified before swapping: container opens cleanly, duration matches within **±0.1 s**, full decode succeeds, and loudness envelopes at **10 / 50 / 90%** correlate with the source. Only then is it atomically renamed into place while the original moves to `~/Library/Application Support/VoiceInk Meetings/Compaction backup/<date>/` with a SHA-256 `manifest.json`. One-click **Undo** and **Empty Backup** (to Trash) live in Settings.

---

## Quick Start

### Requirements
- **macOS 15+** on **Apple Silicon**
- **Xcode / Swift 6.2+**

### Permissions
- First recording prompts for **Microphone** and **Screen & System Audio Recording**.
- Global shortcuts (default `⌃⌥⌘M` to start/stop) use Carbon hotkeys and require **no Accessibility permission**.
- Signing local builds with a stable local certificate (`--identity`) lets macOS preserve your permission grants across rebuilds.

### Build & Install

```bash
git clone https://github.com/chughtaimh/voiceink-meetings-public.git
cd voiceink-meetings-public

# Build an ad-hoc signed app bundle -> build/VoiceInk Meetings.app
scripts/build-app.sh

# Or sign with your own local certificate to preserve permissions across rebuilds
scripts/build-app.sh --identity "<certificate name or SHA-1>"
```

Copy `build/VoiceInk Meetings.app` to `/Applications` and launch it from Spotlight or Launchpad.

> `FluidAudio` is pinned in [Package.swift](Package.swift) to tested revision `5be40c5` to protect builds from upstream breakage. Bump it deliberately after testing.

---

## Command Line & Automation

### URL Scheme

Control the running menu-bar app from Shortcuts, Raycast, Alfred, or scripts:

```bash
open voiceinkmeetings://start            # Start recording
open voiceinkmeetings://stop             # Stop recording & process
open voiceinkmeetings://toggle           # Toggle recording
open voiceinkmeetings://show             # Show main window
open voiceinkmeetings://process-pending  # Retry any staged recordings
```

<details>
<summary><strong>Full CLI Reference</strong> (headless processing, imports, Speaker ID, compaction & archival)</summary>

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
<summary><strong>Engineering Docs & Research</strong></summary>

- [PROJECT_BRIEF.md](PROJECT_BRIEF.md) — Architecture, design principles, and local-vs-cloud pipeline breakdown
- [docs/SPEAKER_ID_RESEARCH.md](docs/SPEAKER_ID_RESEARCH.md) — Benchmark of 16 speaker embedding models, calibration, and operating thresholds
- [design/speaker-id/SPEC.md](design/speaker-id/SPEC.md) — Speaker ID UX specification, review queue rules, and backend mapping
- [docs/STORAGE_RESEARCH.md](docs/STORAGE_RESEARCH.md) — Codec, WER, diarization, and dual-track retention benchmarks (HE-AAC 32 kbps)
- [docs/STORAGE_RESEARCH_2.md](docs/STORAGE_RESEARCH_2.md) — Ultra-low-bitrate & neural codec study leading to the Opus 12 kbps archive tier
- [docs/MIGRATION_LOG.md](docs/MIGRATION_LOG.md) — Production library compaction verification log and edge-case notes

</details>

---

## Inspiration

VoiceInk Meetings is inspired by the original [VoiceInk](https://tryvoiceink.com) application ([GitHub](https://github.com/Beingpax/VoiceInk)).
