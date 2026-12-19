# VoiceInk Meetings: Architecture & Design Brief

A local meeting recorder for macOS. It records a meeting, transcribes it on-device, works out who said what, and writes a structured summary. It runs alongside [VoiceInk](https://tryvoiceink.com) and shares the same on-device models without modifying VoiceInk's own codebase.

## Design principles
- **Standalone native macOS app.** Built in Swift/SwiftUI as a normal `.app` bundle in `/Applications` that lives in the menu bar and opens from the Dock or Launchpad.
- **Fully local at runtime.** Recording, transcription, speaker separation, dictionary replacements, speaker identification, and summaries all run on-device on macOS, with no account, no cloud APIs, and no internet required after model download.
- **Public repository:** https://github.com/chughtaimh/voiceink-meetings-public

## Why a separate app instead of a VoiceInk patch
- Upstream VoiceInk iterates rapidly; maintaining UI patches against it would frequently break builds.
- A separate app built against the same speech engine (FluidAudio) avoids merge conflicts and keeps each app independent.
- It shares what matters with VoiceInk:
  - the Parakeet V3 / Ultra model already on disk (`~/Library/Application Support/FluidAudio/Models`), so models do not need to be downloaded twice;
  - VoiceInk's dictionary (word replacements, read live and read-only from VoiceInk's `dictionary.store` without modifying it).

## Local pipeline vs. cloud meeting recorders
VoiceInk Meetings replaces cloud transcription/diarization workflows (such as Meeting Scribe's OpenAI-based pipeline) with an entirely on-device stack while keeping a compatible per-meeting folder format:

| Step | Typical Cloud Pipeline | VoiceInk Meetings (Fully Local) |
|---|---|---|
| Capture | Microphone, plus virtual audio driver (e.g. BlackHole) for call audio | Microphone plus **macOS built-in system-audio capture (Core Audio process taps)**, with no driver. Kept as two tracks, so your mic is always labelled "Me". |
| Transcription | Cloud ASR API (per-hour cost) | **Parakeet Ultra / V3 on-device (FluidAudio)**, free, with word timestamps |
| Speaker separation | Cloud diarize API (duration limits, splitting & stitching) | **FluidAudio's on-device offline diarizer** (pyannote community-1). The whole meeting is processed in one pass, with no part-stitching. |
| Recurring voices | External reference clips | **On-device Speaker ID** using FluidAudio's diarizer embeddings (`SpeakerID/`), learning from names you assign |
| Vocabulary fixes | Post-processing prompt | **Shared VoiceInk dictionary** (`dictionary.store`, read-only) |
| Title, summary, decisions, action items | Cloud LLM | **Apple's on-device model** (Apple Intelligence, built into macOS), summarising long meetings in parts. Nothing leaves the Mac. |
| Output | `audio.*`, `transcript.md`, `transcript.json` per folder | **Compatible folder format**, defaulting to `~/Documents/VoiceInk Meetings` (or an existing Meeting Scribe library folder) |

## Milestones
1. **MVP.** Menu-bar app with Record and Stop, dual-track mic + system audio capture, Parakeet transcription and diarization, and `transcript.md` / `transcript.json` output.
2. **Quality & Intelligence.** On-device summaries and titles via Apple Intelligence, shared VoiceInk dictionary replacements, speaker renaming, and on-device Speaker ID voice prints.
3. **Polish & Storage.** Audio/video file import, global hotkeys, full library browser with search and follow-along playback, HE-AAC compaction, and Opus 12 kbps neural-decoded archival.

## Dependencies & stability
- FluidAudio is **pinned** in `Package.swift` to a tested revision so upstream changes never break builds unexpectedly.
- `libopus` 1.6.1 (with OSCE / NoLACE neural enhancement) is vendored under `Sources/COpus/` for self-contained archived audio encoding and playback.

## Key considerations
- **Overlapping speech & echo:** Separate mic and system tracks allow echo suppression when using speakers instead of headphones, and clean separation of "Me" vs. remote participants.
- **Long meetings:** Chunked summarisation and memory-conscious processing handle multi-hour meetings locally.
- **Permissions:** System-audio capture requires macOS "Screen & System Audio Recording" permission. Signing local builds with a stable certificate (`scripts/build-app.sh --identity ...`) preserves permissions across rebuilds.
