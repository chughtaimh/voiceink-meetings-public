# VoiceInk Meetings

A native macOS menu-bar app that records a meeting, transcribes it on this Mac
with Parakeet V3 (FluidAudio), and works out who said what. No account, no
cloud, no external AI APIs at runtime. See `PROJECT_BRIEF.md` for the architecture and design overview.

## The app
Open it from Launchpad or Spotlight. It lives in the menu bar; the window
(modelled on VoiceInk's) shows in the Dock while open.
- **Record**: big record button, live mic and call-audio meters, stats, recent meetings.
- **Import**: drop an mp4/mov/m4a/mp3/wav (or use ⌘O, the Dock icon, Open With);
  it is transcribed, split by speaker and given notes like a recording.
- **Meetings**: every meeting in the library, Meeting Scribe's included, grouped by
  day. Full-text search (⌘F), filters, a player (Space to play/pause; WebM via
  WebKit), click any line to play from there, follow-along highlighting, summary,
  rename speakers and titles (only those values change in the files), Trash.
- **Settings**: global shortcuts (default ⌃⌥⌘M start/stop; Carbon hotkeys, no
  Accessibility permission), meetings folder, open at login, permissions, models.

## How it works
1. **Record** (menu bar → Record Meeting). Two tracks are captured separately:
   - `mic.caf`: your microphone, always labelled **Me**;
   - `system.caf`: everything the Mac plays (Zoom, Meet, Teams…) via a
     Core Audio process tap (macOS 14.2+). No BlackHole or other driver.
   Tracks are written as AAC-in-CAF to
   `~/Library/Application Support/VoiceInk Meetings/Recordings/<timestamp>/`,
   readable even if the app quits mid-recording.
2. **Stop.** Then, on this Mac:
   - Parakeet Ultra (V3 post-trained by Moondream; the model VoiceInk's
     Enhancement mode uses) transcribes both tracks with word timestamps,
     from `~/Library/Application Support/FluidAudio/Models` (falls back to V3);
   - FluidAudio's offline diarizer (pyannote community-1) separates the
     speakers on the system track (one-time ~21 MB model download on first use);
   - each word goes to the diarizer segment it overlaps most;
   - mic words that echo the call (speakers instead of headphones) are dropped;
   - the mic track is diarized too, for in-person meetings: the loudest
     voice (closest to the mic) is **Me**, other people in the room become
     **Room 1, Room 2…**; people on the call are **Speaker 1, Speaker 2…**
     (`engine.mic_clusters` in transcript.json shows the levels behind the choice);
   - words become speaker turns;
   - Apple's on-device model (Apple Intelligence) writes the meeting notes:
     overview, key points, decisions, action items, plus a title. Long
     meetings are summarised in parts, then combined. Nothing leaves the Mac.
3. **Output** goes to `~/Documents/VoiceInk Meetings` by default (or an
   existing Meeting Scribe library folder; change it in Settings), in a
   compatible per-meeting folder format: `YYYY-MM-DD HH.MM - Meeting/` with
   `audio.m4a` (mixed), `transcript.md`, `transcript.json` (plus `engine` and
   word-level `words`), and the two source tracks.

## Storage
See `docs/STORAGE_RESEARCH.md`. In short:
- `audio.m4a` is mono HE-AAC 32 kbps (about 15 MB an hour). Settings ›
  Storage offers Compact (24 kbps) and High (AAC 64 kbps).
- A recording's `mic.caf` and `system.caf` are kept, as recorded, for 30 days
  (`engine.tracks.keep_until`), then go to the Trash. The pin button on a
  meeting keeps them (`keep_tracks`). Imports keep only `audio.m4a`.
- Imported video: audio only by default; "Keep compact video" saves
  `audio.mp4` as HEVC, at most 1080p, 5 frames a second.
- Once a day, while idle, the app compacts finished folders still above
  64 kbps (new Meeting Scribe recordings), after a one-day wait.
- Archive tier (`docs/STORAGE_RESEARCH_2.md`): meetings older than 90 days
  (Settings: 30 days, 1 year, Never) switch to `audio.opus`, Opus 12 kbps in
  Ogg, about 5.6 MB an hour. The copy is made from the original tracks while
  a meeting is processed; older meetings are transcoded from `audio.m4a`.
  Same verify, swap and backup as compaction; Meeting Scribe's index row is
  updated so its player follows. libopus 1.6.1 is bundled (`Sources/COpus`).
  In the app, archived meetings play through libopus's NoLACE and bandwidth
  extension decoder; transcription always reads the plain decode.
- Compacting never deletes anything. Each file is encoded next to the
  original and checked: it opens, its duration is within 0.1 s, it decodes
  fully, and its loudness at 10/50/90% matches the original's. Only then is
  it swapped in by rename. The original moves to
  `~/Library/Application Support/VoiceInk Meetings/Compaction backup/<date>/`
  with a `manifest.json` (SHA-256s). Undo and Empty Backup (to the Trash)
  are in Settings.

If processing fails, the recording stays in the staging folder and the menu
offers **Process Pending Recordings**.

## Permissions
First recording asks for **Microphone** and **System Audio Recording**. If you
sign local builds with a stable local signing certificate (`--identity`), macOS
keeps these permission grants across rebuilds.

## Build
Requires macOS 15+ (Apple Silicon) and Xcode / Swift 6.2+.

```bash
git clone https://github.com/chughtaimh/voiceink-meetings-public.git
cd voiceink-meetings-public
scripts/build-app.sh            # -> build/VoiceInk Meetings.app (ad-hoc signed)
```

To sign with your own local certificate so macOS preserves permissions across
rebuilds:

```bash
scripts/build-app.sh --identity "<certificate name or SHA-1>"
```

Copy `build/VoiceInk Meetings.app` to `/Applications` and open it from
Spotlight or Launchpad.

FluidAudio is **pinned** in `Package.swift` to a tested revision (`5be40c5`).
Bump it deliberately after testing.

## Command line
```
"/Applications/VoiceInk Meetings.app/Contents/MacOS/VoiceInkMeetings" \
    --process <folder with mic.caf/system.caf> [--out <library>] [--keep]
"/Applications/VoiceInk Meetings.app/Contents/MacOS/VoiceInkMeetings" \
    --rename-speaker <meeting folder> <label> <new name>
    --notes <meeting folder>            # (re)write notes for a meeting
    --import <audio or video file> [--out <library>]
    --asr v3                            # with --process/--import: plain V3 instead of Ultra
    --compact-library [--dry-run] [--include-video] [--limit N] [--only <folder name>]
    --audit-compaction                  # every backed-up original exists, SHA-256 matches
    --undo-compaction                   # put every original back
    --archive-library [--days 90] [--dry-run] [--limit N] [--only <folder name>]
    --encode-opus <audio file> <out.opus>
open voiceinkmeetings://start   # also: stop, toggle, show, process-pending
```

## Inspiration
VoiceInk Meetings is inspired by the original
[VoiceInk](https://tryvoiceink.com) application
([GitHub](https://github.com/Beingpax/VoiceInk)).
