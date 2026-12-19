# Meeting audio storage: research and recommendation

Measured on 2026-12-10 on the MacBook Air (M4, macOS 27.2.1) against real meetings from the shared library. Nothing in the library was changed. Test files lived in a scratch folder and were deleted afterwards.

## Bottom line

**Store every meeting's playback audio as mono HE-AAC (v1), 32 kbps, 48 kHz, in the same `audio.m4a` file name. Keep a recording's separate mic and call tracks exactly as recorded for 30 days, then delete them. Don't keep the duplicate `system.m4a` that imports make.**

- **Size.** 15 MB per hour, down from 111 MB per hour today (7.4× smaller). A recorded call now costs 186 MB per hour (mix plus both tracks); once its 30 days are up it costs 15 MB per hour.
- **Library.** It goes from **9.4 GB to about 1.9 GB**. Most of that comes from shrinking the 247 kbps `audio.m4a` files.
- **Playback.** These files play and seek in AVPlayer and AVAudioPlayer, are readable by AVAudioFile, and play in WebKit (Safari, and the app's web view) and in Chrome. That makes it the only option tested that works in every place that reads this library. The app, Meeting Scribe's web library and its JSON don't need to change, because the file name stays the same.
- **Re-transcription.** It's still safe. Against an independent reference (Meeting Scribe's OpenAI transcripts), Parakeet's word error rate on HE-AAC 32 copies was within **+0.06 to +0.41 points** of the original. That is inside the ±0.6-point run-to-run noise of a near-lossless control. Speaker labels matched the original's on **98.7–99.9%** of speech time, and the same number of speakers was found every time.
- **Built-in tools only.** AVAssetWriter, AVAudioFile and `afconvert` all encode it. It doesn't need ffmpeg and doesn't need a network connection. It encodes at about 340× real time.
- **Not worth doing:** xHE-AAC (macOS can't encode it), Opus (each container fails somewhere: see the table), silence trimming (saves at most 4%), APFS compression (0.1%) and an archive tier (after compaction the library is about 2 GB).
- **Video.** By default keep audio only, as imports do today. As a per-import option, offer "Keep video (compact)": HEVC, at most 1080p, 5 fps, about 96 MB per hour with audio. That's 6× smaller than the two existing videos, and slide text stays sharp.

## Where the space goes today

| What | Files | Hours | Size | Bitrate |
|---|---:|---:|---:|---:|
| Meeting Scribe `audio.m4a` (Safari MediaRecorder) | 116 | 58.4 | 6.49 GB | 247 kbps |
| VoiceInk Meetings `audio.m4a` (the mix) | 8 | 5.7 | 0.64 GB | 247 kbps |
| VoiceInk Meetings `system.m4a` (import copy, same sound as `audio.m4a`) | 7 | 5.3 | 0.59 GB | 247 kbps |
| VoiceInk Meetings `mic.caf` + `system.caf` | 1 + 1 | 0.5 | 0.03 GB | 66 + 103 kbps |
| Meeting Scribe `audio.webm` (Opus, stereo but L = R) | 72 | 47.1 | 0.97 GB | 46 kbps |
| Meeting Scribe `audio.mp4` (H.264 video) | 2 | 1.0 | 0.60 GB | 1,283 kbps |
| Transcripts and other files | | | 0.06 GB | |
| **Library total** (392 folders) | | 112 | **9.38 GB** | |

Why the files are so big:
- `Pipeline.exportMix` and `Importer.stage` use `AVAssetExportPresetAppleM4A`. That preset gives no control over bitrate and writes 247 kbps mono.
- Safari's MediaRecorder ignored Meeting Scribe's `audioBitsPerSecond: 48000` and wrote 247 kbps too.
- Imports keep the same sound twice: `system.m4a` (the pipeline's input) and `audio.m4a` (the "mix" of that one track).

## 1. Codec and bitrate

Five real meetings were used, each encoded in full:
- **m1:** a 27-minute recorded 1:1 call, with separate mic and call tracks and a lot of echo.
- **m2:** a 92-minute imported QBR, the long one.
- **m3:** a 74-minute Meeting Scribe room meeting with 19 speakers.
- **m4:** a 45-minute in-person meeting.
- **m5:** a 26-minute Meeting Scribe WebM.

Each copy was then re-transcribed with the app's own pipeline: `VoiceInkMeetings --process --no-notes`, Parakeet Ultra plus the FluidAudio offline diarizer. m1 and m5 were transcribed in full; the others as 20-minute excerpts (10:00–30:00).

How to read the columns:
- **ΔWER vs OpenAI** is the change in word error rate against Meeting Scribe's stored OpenAI transcript (an independent reference). It's given in percentage points against Parakeet on the uncompressed original, for m3, m4 and m5. This is the real "did it get worse" number.
- **Diff vs original** is the share of words that differ from Parakeet's transcript of the original, averaged over m1–m5. Parakeet is deterministic: running the original twice gave identical output. But any change to the input flips a few uncertain words in both directions, so the near-lossless AAC 48/64 controls show the noise floor.
- **Speaker agreement** is the worst case over the five meetings: the share of speech time whose speaker label matches the original's, after the best one-to-one mapping of labels.
- **Upper band** is read from spectrograms. No audio was played aloud, so the quality notes come from measurements, not listening.

| Option (mono) | MB per hour | AVFoundation | WebKit / Safari | Chrome | Built-in encoder | ΔWER vs OpenAI (m3 / m4 / m5) | Diff vs original | Speaker agreement | Upper band, notes |
|---|---:|---|---|---|---|---|---:|---:|---|
| Today: AAC-LC 247 kbps | 111 | ✅ | ✅ | ✅ | ✅ | baseline | 0 | 100% | ~11 kHz |
| AAC-LC 64 (control) | 29.5 | ✅ | ✅ | ✅ | ✅ | (m1 only) | 2.4% | 99.1% | near lossless |
| AAC-LC 48 (control) | 22.4 | ✅ | ✅ | ✅ | ✅ | −0.13 / +0.58 / −0.14 | 3.4% | 98.6% | full band |
| AAC-LC 32 | 14.9 | ✅ | ✅ | ✅ | ✅ | +0.26 / +0.68 / +0.45 | 4.5% | 98.6% | low-pass ~7 kHz, dull |
| AAC-LC 24 | 11.3 | ✅ | ✅ | ✅ | ✅ | not run | — | — | low-pass ~4.5 kHz, muffled |
| **HE-AAC v1 32** | **15.0** | ✅ | ✅ | ✅ | ✅ | **+0.38 / +0.06 / +0.41** | **4.1%** | **98.7%** | **full band (SBR)** |
| HE-AAC v1 24 | 11.3 | ✅ | ✅ | ✅ | ✅ | +0.10 / +0.24 / +0.84 | 5.1% | 98.7% | full band (SBR) |
| HE-AAC v1 16 | 7.4 | ✅ | ✅ | ✅ | ✅ | +0.29 / +0.65 / +0.68 | 6.2% | 97.3% | ~10 kHz |
| HE-AAC v2 (PS) | — | | | | | | | | stereo only; asking for mono gives v1 |
| xHE-AAC (USAC) | — | decodes | `canPlayType` "probably" | `canPlayType` "probably" | ❌ **no encoder** | | | | `afconvert` and AVAudioFile both fail (`fmt?`); the encoder list has no `usac` |
| Opus 32, CAF | 14.8 | ✅ | ✅ | ❌ | ✅ | (m1 only) | 2.9% (m1) | 99.0% | ~12 kHz |
| Opus 24, CAF | 11.0 | ✅ | ✅ | ❌ | ✅ | +0.42 / −0.49 / −0.02 | 4.4% | 98.8% | ~12 kHz |
| Opus 16, CAF | 7.3 | ✅ | ✅ | ❌ | ✅ | +0.38 / −0.24 / +0.45 | 5.0% | 98.2% | 8 kHz wideband |
| Opus 12, CAF | 5.5 | ✅ | ✅ | ❌ | ✅ | (m1 only) | 6.6% (m1) | 98.0% | 4 kHz, telephone quality |
| Opus 24, WebM / Ogg | 11.8 / 11.2 | ❌ WebM, ✅ Ogg | ✅ | ✅ | ffmpeg only | | | | |
| Opus 24, MP4/M4A | 11.6 | ⚠️ AVPlayer works, **AVAudioFile length = 0** | ✅ | ✅ | ✅ `afconvert` | | | | the pipeline would see "no audio" |

Notes:
- **ffmpeg** 9.1 is installed through Homebrew, and Meeting Scribe bundles imageio-ffmpeg. The app must not depend on either. Apple's own encoders cover AAC-LC, HE-AAC v1/v2 and Opus (`kAudioFormatProperty_EncodeFormatIDs`: `aac aach aacp opus …`, with no `usac`).
- **How playback was checked.** Every file was loaded, then seeked to 80%:
  - AVFoundation: AVAudioPlayer, AVAudioFile, and an AVPlayerItem reaching `readyToPlay`.
  - WebKit: a WKWebView, which is the engine the app uses for WebM.
  - Chrome: headless Chrome 158 with a throwaway profile.

  Files were served by a Range-capable server that sends `Content-Type` the way Meeting Scribe's Flask `send_file` does. That's `mimetypes`, which says `audio/mp4a-latm` for `.m4a`; both browsers still played the files.
- **The proposed writer path itself was tested.** `AVAssetReaderAudioMixOutput` mixes mic and system with their offsets, and `AVAssetWriter` writes HE-AAC 32 to `.m4a`. The output plays and seeks in all three players. It lines up with today's `audio.m4a` to within 0.1 ms. It took 10–19 s for the 27-minute two-track meeting.
- **HE-AAC 32 rather than 24.** Both re-transcribe safely; 24 is the measured lowest bitrate with full margin, and 16 is the floor. 32 costs 3.7 MB more per hour, about 0.8 GB a year at ~220 hours, and gives more headroom for listening and for future models. Offer 24 as a "Compact" setting.

## 2. Is it still good enough to transcribe again?

Yes, down to 16 kbps HE-AAC or Opus. Each result below holds across all five meetings.

- **No real loss in accuracy.** Against the OpenAI reference, every compressed copy was within **−0.5 to +0.8 points** of the original's word error rate. The noise between near-lossless runs is ±0.6. Absolute WER against OpenAI is about 22–24%, mostly because of how the two transcribe fillers and false starts; only the differences matter here.
- **The disagreement with the original's transcript grows slowly with compression:** from 3.4% for the AAC 48 control, to 4.1% for HE-AAC 32 and 6.2% for HE-AAC 16. These are words that flip both ways, not a drift towards errors: the reference WER doesn't move.
- **Diarization is unaffected.** The same number of speakers was found in every run (2, 5, 2, 2 and 2), and speaker agreement was ≥98.5% down to 24 kbps (97.3% at HE-AAC 16).
- **Lowest safe bitrate: HE-AAC 24 kbps,** or 16 with a small cost. The recommendation is 32 for the margin.

## 3. Tracks: mix, separate tracks, or both?

Measured on m1, the only library meeting that still has `mic.caf` and `system.caf`:

| Re-processing input | Call-track words vs original tracks | Mic-track words vs original tracks |
|---|---:|---:|
| Tracks re-encoded AAC-LC 64 (control) | 1.5% | 0.6% |
| AAC-LC 48 | 2.2% | **20.0%** |
| HE-AAC 32 | 2.8% | 5.7% |
| HE-AAC 24 | 3.4% | 6.4% |
| HE-AAC 16 / Opus 24 / Opus 16 | 5.4% / 2.5% / 3.9% | 21.5% / 26.2% / 23.4% |

- **What the tracks are for.** They are what gives "Me" a reliable label, and what removes call echo from the mic. A playback-only mix doesn't need them. And re-transcribing from the mix behaves like an import: everyone is diarized, and nobody is "Me" automatically.
- **The mic-track swings don't follow bitrate.** AAC 48 swings more than HE-AAC 24. The cause is `Pipeline.markEcho`: on a call heard through speakers, the mic carries about 2,000 echo words, and the 50% rule keeps or drops whole stretches. A small change in the input flips entire stretches between "Me"/"Room 1" and removed. A new model version would do the same. **So re-encoded tracks don't reproduce the original mic transcript.** The tracks are only worth keeping bit-exact, as recorded.
- **Cost.** The tracks as recorded take 75 MB per hour (mic 29, call 46). Kept forever, they would multiply the long-term cost 6×.
- **Recommendation:**
  - Keep the **mix** permanently (HE-AAC 32).
  - Keep the **tracks as recorded for 30 days**: that's the window for re-processing after speaker renames, dictionary fixes or pipeline updates. Then delete them, unless the meeting is pinned with "Keep tracks".
  - Later re-transcription uses the mix. Planned voice profiles (CampPlus embeddings) can label "Me" there.
  - For **imports**, don't copy `system.m4a` into the library: `audio.m4a` already holds that sound.

  A single `.m4a` with three audio tracks (mix, mic, system) was considered. Browsers play only the first track, so it would work, but AVAudioFile reads only the first track as well. That saves no bytes and adds complexity.

## 4. Silence

- Across 196 meetings with audio (112 hours), gaps of 2 s or more, keeping 0.25 s on each side, add up to **4.1%** of the time. Gaps of 30 s or more add up to 2.3%.
- Silence at the start is 0.1% of the time; after the last word it's 1.1%.
- Trimming the middle saves at most 4% and would need a time map so that transcript timestamps still jump to the right place. **Don't do it.**
- One exception is cheap and safe. When a recording "kept running after the meeting ended" (the app already detects this), offer **"Trim the end"**. Cutting only after the last word leaves every timestamp unchanged.

## 5. Video

Tested on a 10-minute excerpt of the 57-minute screen-share meeting (1080p24, H.264, 1.14 Mbps). Sizes include audio.

| Option | Size per hour | Quality against the original (SSIM) | Text legibility | Plays in AVFoundation / WebKit / Chrome |
|---|---:|---:|---|---|
| Original H.264 1080p24 | 580 MB | 1.000 | sharp | ✅ / ✅ / ✅ |
| **HEVC (`hvc1`) 1080p, 5 fps, VideoToolbox q=50 + 32 kbps audio** | **96 MB** | **0.991** | **sharp, matches the original** | ✅ / ✅ / ✅ (Chrome decodes the frames: readyState 4) |
| HEVC 720p, 5 fps | 57 MB | 0.967 | readable, blurry on coloured cells | ✅ / ✅ / ✅ |
| HEVC 720p, 10 fps | 94 MB | 0.966 | same as above | |
| H.264 720p, 5 fps | 66 MB | 0.969 | readable, softer | ✅ / ✅ / ✅ |
| Slides only (a JPEG on each scene change, at most 1 per 2 s) | 36 MB | — | sharp | needs a custom viewer; loses the webcam and motion |

**Default:** audio only, as the importer does now. **Per-import option:** "Keep video (compact)" → HEVC `hvc1`, the source resolution capped at 1080p, 5 fps, with HE-AAC 32 audio, saved as `audio.mp4`, which Meeting Scribe plays in a `<video>` element. Slides-only saves little over 5-fps HEVC and needs a new viewer, so skip it.

## 6. Lifecycle, archive, APFS

- **Mix: shrink when it's written. Don't hold a high-quality copy.** For recordings the mix is never what gets transcribed, and re-transcribing from HE-AAC 32 is measured safe.
- **Tracks:** keep them as recorded for 30 days, then delete them (see section 3). This is time-based, with a per-meeting pin. It never deletes tracks of a meeting that failed or is waiting to be processed.
- **No archive tier.** After compaction the library is about 1.9 GB and grows about 3.3 GB a year, plus a rolling ≤1.4 GB of tracks inside the 30-day window. iCloud "Optimize Storage" would evict whole folders, so playback, AVAudioFile reads and Meeting Scribe's `send_file` would stall or fail offline. Keep the library folder out of iCloud Drive. If an archive tier is ever needed, "Move audio older than N months to…" can come later.
- **APFS compression doesn't help.** LZFSE shrinks the 247 kbps `audio.m4a` by 0.1% and an HE-AAC file by 3%: AAC is already entropy-coded.
- **APFS clones don't help either.** `Processor` already copies the staging tracks into the library as a clone (same volume), and that space returns once staging is deleted. `system.m4a` and `audio.m4a` hold different bytes, so they can't be deduplicated.

## 7. Migrating the existing library

### Projected size

| Item | Now | After |
|---|---:|---:|
| Meeting Scribe `audio.m4a`, 58.4 h → HE-AAC 32 | 6.49 GB | 0.88 GB |
| VoiceInk Meetings `audio.m4a`, 5.7 h → HE-AAC 32 | 0.64 GB | 0.09 GB |
| `system.m4a` import duplicates (7) → removed | 0.59 GB | 0 |
| `mic.caf` + `system.caf` (1 meeting, inside its 30 days) | 0.03 GB | 0.03 GB, then 0 |
| `audio.webm`, 47.1 h → HE-AAC 32 `audio.m4a` | 0.97 GB | 0.71 GB |
| `audio.mp4`, 1.0 h → compact HEVC | 0.60 GB | 0.10 GB |
| Transcripts and other files | 0.06 GB | 0.06 GB |
| **Total** | **9.38 GB** | **≈1.87 GB (−80%)** |

With "Compact" (HE-AAC 24) the total is about 1.4 GB. If the WebM files are left as they are, it's about 2.1 GB.

**The WebM files: convert them.** It only saves 0.26 GB. The real reason is that AVFoundation can't read WebM:
- The app can't re-transcribe these 72 meetings today; its importer rejects WebM.
- It plays them only through the WKWebView workaround.

After conversion all 392 folders hold the same format. The second generation of encoding was measured: m5 converted from WebM to HE-AAC 32 scored +0.41 points against OpenAI. The WebM content is mono stored as stereo (L − R is −63 dB), so downmixing loses nothing. The app can't decode WebM itself, so this is a **one-time script** using the installed ffmpeg to decode (`ffmpeg -i audio.webm -ac 1 -ar 48000 x.wav`) and `afconvert -f m4af -d aach -b 32000` to encode. It updates `audio_file` in `transcript.json`, then calls Meeting Scribe's `POST /api/reindex`.

### Safe procedure (per folder, verify then swap)

1. **Skip** a folder if:
   - `recording.lock` names a live process;
   - `transcript.json` `status` isn't `done`;
   - the folder changed in the last hour;
   - the audio is already ≤64 kbps.
2. **Encode** to `audio.compact.m4a` in the same folder.
3. **Verify** before touching the original:
   - the file opens with AVAudioFile;
   - its duration is within 0.1 s of the original's;
   - the whole file decodes without errors;
   - at 10%, 50% and 90%, a 10-second loudness envelope matches the original's (correlation above 0.9). That catches silence, misalignment and truncation.
4. **Swap:**
   - Move the original into `~/Library/Application Support/VoiceInk Meetings/Compaction backup/<date>/<folder name>/`. That's a rename on the same volume, so it needs no extra space and is outside both apps' library scans.
   - Then move the compact file into place as `audio.m4a`.
   - Append to `manifest.json`: path, old and new size, old SHA-256, both durations.
5. **Keep the backup** until the user has spot-checked a few meetings. Then "Empty backup" moves it to the Trash. It never hard-deletes. "Undo" restores from the manifest.

Disk needed while it runs: about 15% of one file at a time. Time: about 340× real time, so 112 hours take about 20 minutes.

## Implementation plan for the app

1. **New `AudioStore.swift`.** It holds `writeSpeechM4A(tracks: [(URL, offset)], to:, bitrate:)`, as prototyped:
   - `AVMutableComposition` → `AVAssetReaderAudioMixOutput` (48 kHz mono float) → `AVAssetWriter(fileType: .m4a)`;
   - output settings `[AVFormatIDKey: kAudioFormatMPEG4AAC_HE, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000]`;
   - `expectsMediaDataInRealTime = false`.
2. **`Pipeline.exportMix`** uses `AudioStore` instead of `AVAssetExportPresetAppleM4A`. The file name stays `audio.m4a`.
3. **`Processor.process`:**
   - For imports, stop copying `system.m4a`, and set `engine.tracks.system` to `"audio.m4a"` so re-processing reads the mix.
   - For recordings, keep copying `mic.caf` and `system.caf`, and write `engine.tracks.keep_until` (created + 30 days).
   - Optional: record the call track in mono (`aacSettings` channels 1), which saves 23 MB per hour during the window.
4. **Housekeeping.** At launch and once a day, while not busy:
   - delete expired tracks unless `keep_tracks: true`, and set `engine.tracks.mic/system` to `null` with `tracks_removed_at`;
   - auto-compact any finished folder whose `audio.m4a` is above 64 kbps and older than a day. That also catches new Meeting Scribe recordings, which keep arriving at 247 kbps.
5. **Importer "Keep video (compact)"** writes `audio.mp4` with `AVAssetWriter`: HEVC, `AVVideoCodecType.hevc`, 5 fps through `AVAssetReader` frame dropping, at most 1080p, plus HE-AAC 32.
6. **Migration:**
   - CLI `--compact-library [--dry-run] [--include-video]`, using the procedure above;
   - in Settings, "Compact older recordings…": it shows the dry-run savings first, then progress, then "Empty backup" and "Undo";
   - WebM through the one-time ffmpeg script described above, for example in `scripts/`.
7. **Settings → Storage:**
   - Audio quality: **Standard (HE-AAC 32, ~15 MB/h, default)**, Compact (24, ~11 MB/h), High (AAC-LC 64, ~29 MB/h).
   - Keep separate mic and call tracks: **30 days (default)**, Forever, Don't keep.
   - Imported video: **Audio only (default)**, Keep compact video.
   - A library size readout and the Compact button.
   - Per meeting: "Keep tracks", "Keep video", "Trim the end".
8. **Player:** once the WebM files are converted, `MeetingPlayer`'s WebKit path is only needed for folders that weren't converted.

## Risks

- **Lossy and permanent once the backup is emptied.** The mitigations are verify-then-swap, the backup folder with undo, and a spot-check before emptying. No audio was played during this research (per your rule); please listen to two or three compacted meetings before emptying the backup.
- **SBR artefacts.** HE-AAC can sound slightly "metallic" on music or very noisy rooms. That's acceptable for speech, and the High setting exists for exceptions.
- **Concurrency.** Meeting Scribe and the app write into the same folders. Compaction only touches folders that are `done` and idle, and it swaps by rename.
- **Mic-track echo instability (found during this research).** Re-processing a two-track call gives different "Me"/"Room" text after any small change to the input. That's why tracks are kept bit-exact or not at all. It's also a pipeline fix worth doing: make `markEcho` decide per word or per short window, not per stretch.
- **Diarizer GPU timeout (found during this research).** One of about 60 runs failed with `kIOGPUCommandBufferCallbackErrorTimeout` in FluidAudio segmentation while the Mac was busy; a retry passed. The app should retry diarization once before failing a meeting.
- **Formats to avoid** (from the table): Opus-in-MP4 (AVAudioFile reads 0 frames), CAF (Chrome can't play it), WebM (AVFoundation can't read it).
