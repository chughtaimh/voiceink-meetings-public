# Library compaction: migration log (2026-12-10)

## Bottom line

**The library went from 9.63 GB to 1.96 GB. 208 files were converted, verified and swapped, and nothing failed or was lost.** Every original is in the backup with a SHA-256 match, and a full APFS snapshot taken before the run is also kept. Nothing has been emptied or deleted.

- **Script:** `scripts/compact_library.py`, procedure from `docs/STORAGE_RESEARCH.md` sections 6–7.
- **Backup of every original:** `~/Library/Application Support/VoiceInk Meetings/Compaction backup/<date>/<folder>/<file>`, listed in `manifest.json` there. Undo with `compact_library.py --undo <manifest>` or with the app's Undo (0.1.22 and later reads these entries).
- **Snapshot of the whole library before the run:** `~/Library/Application Support/VoiceInk Meetings/Pre-compaction snapshot <date>/`. It's an APFS clone: 1,027 files, 9,628,050,659 bytes, identical to the library before compaction.
- **Disk space isn't freed yet.** The backup and the snapshot still hold the original blocks, so about 9.6 GB comes back only once both are emptied, after you've listened.

## Listen to these before emptying anything

1. **Meeting 1 (imported partner call)**: a Meeting Scribe recording, 247 kbps → HE-AAC 32.
2. **Meeting 2 (converted WebM)**: a converted WebM, one of the two with timestamp gaps (see below). Click a transcript line near the end and check it lines up.
3. **Meeting 3 (recorded stereo mix)**: a VoiceInk Meetings recording (stereo mix, decoded through ffmpeg).

Optional: **Meeting 4 (compact HEVC video)**, the compact HEVC video.

## What was done

| Kind | Files | Hours | Before | After |
|---|---:|---:|---:|---:|
| `audio.m4a` 247 kbps → mono HE-AAC v1 32 kbps 48 kHz | 127 | 65.6 | 7.30 GB | 0.99 GB |
| `audio.webm` → `audio.m4a` (HE-AAC 32), `audio_file` updated | 72 | 47.1 | 0.97 GB | 0.71 GB |
| Duplicate import `system.m4a` → backup, `engine.tracks.system` = `"audio.m4a"` | 7 | 5.3 | 0.59 GB | 0 |
| `audio.mp4` → HEVC `hvc1`, ≤1080p, 5 fps, HE-AAC 32 | 2 | 1.0 | 0.60 GB | 0.10 GB |
| **Total** | **208** | | **9.46 GB** | **1.79 GB** |

Library after: 199 `audio.m4a` (all HE-AAC 32), 2 `audio.mp4`, 0 `audio.webm`, 0 `system.m4a`. The 4 recordings' `mic.caf` and `system.caf` were left alone (they're inside the 30-day window).

**Each file was verified before its swap:**
- `afinfo` shows `1 ch, 48000 Hz, aach`;
- the duration is within 0.1 s of the original;
- a full decode to WAV succeeds;
- the 10-second RMS envelopes at 10/50/90% correlate above 0.9 with the original's. The lowest of all 624 was **0.995**.

Duplicates were checked against `audio.m4a` the same way (duration and envelopes), and the videos were also checked for codec, size and frame rate, with a full decode. Every swap is a rename on the same volume. `transcript.json` edits are one-key textual replacements, checked by re-parsing and written atomically, with the old JSON copied into the backup first.

**Run:** a pilot on 3 meetings, then `--jobs 6` under `nice -n 10`. The 198-file batch took 24 minutes; the videos took 2 minutes.

## Skipped, failed, fixed

- **Skipped:** 195 folders had no audio to convert:
  - 100 ChatGPT imports (transcript only);
  - 90 Meeting Scribe folders whose `audio.m4a` was already missing before the migration;
  - 5 whose `audio.mp4` was already missing.

  Folders changed in the last hour were held back and done once they were an hour old.
- **Failed, then fixed:** VoiceInk Meetings' recorded mixes are stereo with no channel layout, so `afconvert` refuses them (`'cclo'`). The same is true of the MP4 audio. These are decoded with ffmpeg to mono WAV first. One file hit this; its original was untouched and it was redone.
- **Found and fixed: WebM timestamp gaps.** Two WebMs had about 7 s of frames dropped by MediaRecorder. A plain decode closed the gaps, which would have put later transcript timestamps up to 7 s early. Both were undone and redone with `aresample=async=1`, which fills the gaps with silence. They now match the transcripts' `duration_s` exactly. The script now fails any WebM whose decode differs from `duration_s` by more than 1 s.
- **Undo tested:** the pilot WebM was undone (original back, `transcript.json` byte-identical) and redone. The manifest has 3 entries marked `undone_at` from these redos.

## Meeting Scribe

- Its server wasn't running.
- Its `index.db` keeps `audio_file` per recording, and its `/api/reindex` wipes every search vector and re-embeds through OpenAI. So instead, `--fix-scribe-index` backed `index.db` up into the backup folder, then pointed the 71 indexed WebM rows at `audio.m4a`.
- The 72nd WebM folder (a short test recording) was never in its index.

## Final audit (`compact_library.py --audit`)

- 208 backups verified by SHA-256, 0 problems.
- 201 folders with audio, and all open with `afinfo`.
- 0 durations differ from the transcript's `duration_s` by more than 1 s.

## Manifest format

`manifest.json` is a JSON array. Each entry has the keys the brief asked for: `folder`, `file`, `backup_path`, `old_bytes`, `new_bytes`, `old_sha256`, `old_duration`, `new_duration` and `migrated_at`. It also has the app's `Compactor.Entry` keys in snake_case:
- `kind`, `meeting_id`;
- `new_file`, `new_sha256`;
- `old_duration_s`, `new_duration_s`;
- `correlations`;
- `old_audio_file`, `new_audio_file`;
- `at`, `undone_at`.

So the app's Audit and Undo read it too.
