# Meeting audio storage, round 2: going below HE-AAC 32

Measured on 2026-12-10/11 on the MacBook Air (M4, 16 GB, macOS 27.2.1), on top of `docs/STORAGE_RESEARCH.md` (round 1) and the HE-AAC 32 compaction that shipped the same day. Nothing in the library, in `~/Library/Application Support/VoiceInk Meetings/` or in the installed app was changed. All tests ran on copies in a scratch folder, one at a time, under `taskpolicy -b nice -n 20`, paused while `recording.lock` existed (two live meetings did pause them). No audio was played aloud.

## Bottom line

**Adopt next, as a small step: an archive tier in Opus 12 kbps.**

| | |
|---|---|
| **Format** | mono Opus, libopus 1.6.1 (voip, VBR, complexity 10, 20 ms frames), in an Ogg file `audio.opus` |
| **When** | for meetings older than **90 days** |
| **Size** | **5.6 MB/h** instead of 15.0 (**−63%**) |
| **Re-transcription** | ΔWER **+0.29 / +0.75 / +0.44**, the same as HE-AAC 32's +0.40 / +0.36 / +0.17. The same speakers are found, with 98.9% speaker agreement. |
| **Playback** | Plays natively in AVAudioFile, AVPlayer, WebKit and Chrome. Meeting Scribe already serves `.opus` as `audio/ogg`. |
| **What changes** | No new player, no model and no Python. The only changes are a bundled C library and the writer. |

The fine print on that recommendation:
- **Library:** 1.9 GB today → **about 1.1 GB**. Growth drops from ≈3.3 GB a year to ≈1.2 GB a year, plus a constant ≈0.8 GB of recent meetings in HE-AAC 32.
- **Absolute savings are small:** about 0.8 GB now and 2 GB a year. It's worth doing only because it's cheap and keeps a standard, playable format. If disk space doesn't matter to you, staying on HE-AAC 32 is a fine answer.
- **Listening:** in the app, decoding through libopus 1.6's built-in neural enhancer (NoLACE plus bandwidth extension) brings the sound back level with HE-AAC 32. Its no-reference quality (DNSMOS 2.74) equals the original's (2.73), and the upper band is restored to 8.3 kHz. Every other player gets clean 8 kHz-wide "HD voice".
- **Transcription must read the plain decode,** which AVAudioFile does by default. The enhancer didn't help word accuracy, and on one meeting it merged two speakers.
- **Make each meeting's archive file from the original tracks** when the meeting is processed, not later from HE-AAC 32.
- **For today's library the originals are gone** (see Risks), so the migration has to transcode from HE-AAC 32. That costs a little more: ΔWER +0.84 / +0.49 / +0.44, and the 5-speaker meeting was diarized as 4 speakers. That's acceptable at 12 kbps, but don't go lower: re-encoding Opus 9 from HE-AAC 32 cost up to +2.4 points.

**The "another 80%" target is reachable only with a neural codec. Don't adopt one now.**

| | DAC 16 kHz at 6 kbps | Mimi with 32 codebooks |
|---|---|---|
| Size | 2.7 MB/h (−82%) | 2.0 MB/h (−87%) |
| ΔWER (m3 / m4 / m5) | +1.07 / +0.13 / −0.09 | +1.10 / +0.95 / +1.25 |

Both get there, but:
- they need a private file format that no player reads;
- they need a 280–390 MB model that must exist, unchanged, for as long as you want to hear the recording;
- on the GPU at background priority they decode at only 5–22× real time;
- Meeting Scribe's browser library would need server-side decoding.

Their extra saving over Opus 12 is about 0.25 GB now and 0.6 GB a year. That doesn't justify putting the recordings behind a model. Revisit yearly.

**Nothing classic goes below about 9 kbps safely:**

| Candidate | ΔWER (m3 / m4 / m5) | What went wrong |
|---|---|---|
| Opus 6 | +4.7 to +8.3 | libopus switches to 4 kHz narrowband, where the ML decoder enhancement doesn't apply |
| Opus 6, forced to wideband | +8 to +18 | |
| Apple's own Opus encoder, 8 kbps | +2.1 to +3.9 | |
| HE-AAC 12 | up to +3.1 | |
| Codec2 3200 | up to +25 | collapsed one meeting to a single speaker |

Neural codecs at about 1 kbps did as badly: SNAC, EnCodec 1.5 and Mimi with 8 codebooks scored +6 to +24.

**The speech-aware tricks barely help.**
- Apple's HE-AAC spends the same bits on silence. Its VBR modes made a test file *larger*, by up to 20%.
- Opus already cuts its bitrate in silence, and DTX saves only 1–4% more.
- Meetings are mostly speech: round 1 found that gaps of 2 s or more add up to only 4.1% of the time.

**Two small findings:**
- **8 meetings are duplicate imports** (3.5 h). In 3 pairs the files are byte-identical; in 5 the audio matches to 37–58 dB SNR. At HE-AAC 32 that's about 50 MB: offer to merge them, don't auto-delete.
- **60 ms Opus frames** save 2% of the file and raised PESQ at 9 kbps from 3.18 to 3.35. Worth one more check before choosing the frame size.

## Test set and method

Five meetings from the library, matched to round 1's mix. Each was cut to a 20-minute excerpt and decoded to 48 kHz mono WAV from the pre-compaction originals (247 kbps AAC or WebM/Opus):

| | Meeting | Excerpt | OpenAI reference | Speakers |
|---|---|---|---|---:|
| m1 | Meeting 1 (recorded 1:1 call, mix) | 3:00–23:00 | – | 2 |
| m2 | Meeting 2 (imported quarterly review, 92 min) | 10:00–30:00 | – | 5 |
| m3 | Meeting 3 (large team sync, 19 labelled speakers) | 10:00–30:00 | ✓ | 2 |
| m4 | Meeting 4 (strategy review) | 10:00–30:00 | ✓ | 2 |
| m5 | Meeting 5 (regional planning, WebM) | 3:00–23:00 | ✓ | 2 |

The speaker counts in the last column are what Parakeet's diarizer finds on the original excerpt.

- **Re-transcription.** Each candidate was decoded and transcribed with a scratch build of the app (`--process --no-notes`, Parakeet Ultra plus the FluidAudio offline diarizer), with the decoded audio as `system.caf`. Round 1's metrics are unchanged:
  - **ΔWER vs OpenAI** is in points against Parakeet on the original, for m3, m4 and m5, over the reference turns inside the excerpt. Run-to-run noise is about ±0.6.
  - **Diff vs orig** is the share of words that differ from Parakeet's transcript of the original.
  - **Speaker agreement** is the share of speech time with the same label after the best one-to-one mapping, as a mean with the minimum in brackets. The 5-speaker m2 is the sensitive one.
  - HE-AAC 32 on this set reproduces round 1: +0.40 / +0.36 / +0.17, a 4.2% diff and 98.4% agreement.
- **Listening quality (objective).**
  - PESQ-WB and STOI against the original, on 16 loud 9-second speech windows per meeting.
  - DNSMOS P.835 overall, a no-reference score. For scale, the original scores 2.73.
  - A fullband check at 48 kHz: the frequency below which 99.9% of the energy lies (10.0 kHz for the originals), and the log-spectral distance in the 0–4, 4–8 and 8–12 kHz bands.
  - ViSQOL wasn't available and POLQA is proprietary.
  - **DNSMOS rewards anything that sounds clean.** Codec2, SNAC and Mimi 8 score 2.8–2.9, above the original, while changing 20–35% of the words. Read the quality and accuracy columns together.
- **Speed.** All speeds were measured under background QoS (efficiency cores, low GPU priority), so they are lower bounds.

## 1. Ranked shortlist

Sizes are real files: Ogg for Opus, `.m4a` for AAC, and packed tokens for neural codecs. In the first column, **(direct)** means encoded from the original, and **(from HE-AAC 32)** means re-encoded from the HE-AAC 32 copy.

| # | Option | MB/h | vs HE-AAC 32 | ΔWER m3 / m4 / m5 | Diff | Speaker agreement (min) | Speakers m1–m5 | PESQ-WB | STOI | DNSMOS | Upper band | Playback architecture |
|---|---|---:|---:|---|---:|---|---|---:|---:|---:|---:|---|
| – | **HE-AAC 32 (today)** | 15.0 | – | +0.40 / +0.36 / +0.17 | 4.2% | 98.4% (95.5) | 2 5 2 2 2 | 4.07 | 0.978 | 2.68 | 9.5 kHz | native everywhere |
| **1** | **Opus 12, libopus 1.6.1 (direct)** | **5.55** | **−63%** | **+0.29 / +0.75 / +0.44** | 6.7% | **98.9% (97.9)** | 2 5 2 2 2 | 3.94 | 0.947 | 2.65 | 8 kHz | **native everywhere** (Ogg Opus) |
| 1e | … in-app decode with NoLACE + BWE | 5.55 | | (use the plain decode) | | | | 3.89 | 0.943 | **2.74** | **8.3 kHz** | bundled libopus → AVAudioEngine |
| 1t | Opus 12 (from HE-AAC 32) | 5.56 | −63% | +0.84 / +0.49 / +0.44 | 7.2% | 97.3% (90.2) | 2 **4** 2 2 2 | 3.59 | 0.933 | 2.59 | 8 kHz | as 1 |
| 2 | DAC 16 kHz, 12 codebooks (6 kbps) | 2.70 | −82% | +1.07 / +0.13 / −0.09 | 6.1% | 98.6% (97.2) | 2 5 2 2 2 | 3.85 | 0.944 | 2.75 | 6.5 kHz (16 kHz model) | private tokens → GPU model → PCM |
| 3 | Mimi, 32 codebooks (4.4 kbps) | 1.98 | −87% | +1.10 / +0.95 / +1.25 | 8.1% | 98.6% (97.7) | 2 5 2 2 2 | 3.41 | 0.918 | 2.83 | 7.8 kHz | private tokens → GPU model (MLX Swift exists) |
| 4 | Opus 9 (direct) | 4.24 | −72% | +2.19 / +0.23 / +1.33 | 8.7% | 98.4% (96.8) | 2 5 2 2 2 | 3.17 | 0.905 | 2.55 (2.74 enhanced) | 7.4 (8.5 enhanced) | as 1 |
| 5 | HE-AAC 16 | 7.53 | −50% | +0.55 / +1.11 / +1.13 | 6.7% | 99.0% (98.2) | 2 5 2 2 2 | 3.32 | 0.957 | 2.64 | 9.3 kHz | native everywhere, no new code |
| 6 | EnCodec 24 kHz, 6 kbps | 2.70 | −82% | +1.70 / +1.73 / +0.96 | 8.7% | 98.4% (96.4) | 2 5 2 2 2 | 2.93 | 0.895 | 2.49 | 9.2 kHz | private tokens → model |
| 7 | Qwen3-TTS-Tokenizer-12Hz (2.2 kbps) | 0.99 | −93% | +2.71 / +0.33 / +1.13 | 8.9% | 96.1% (89.9) | 2 **4** 2 2 2 | 2.51 | 0.889 | 2.86 | 8.4 kHz | private tokens → 650 MB model |
| ✗ | HE-AAC 12 (Apple's floor; asks for 10 → gets 11.2 kbps) | 5.66 | −62% | +1.18 / +1.28 / +3.05 | 9.1% | 98.2% (96.6) | 2 5 2 2 2 | 2.90 | 0.943 | 2.58 | 5.8 kHz | worse than Opus 12 at the same size |
| ✗ | Opus 9 (from HE-AAC 32) | 4.24 | | +2.31 / +1.01 / +2.38 | 9.8% | 97.7% (95.8) | 2 5 2 2 2 | 2.97 | 0.894 | 2.70 | 8.6 kHz (enhanced) | |
| ✗ | Apple's Opus encoder, 8 kbps (CAF) | 3.55 | | +3.90 / +2.06 / +3.94 | 11.7% | 96.5% (91.4) | 2 4 2 2 2 | 3.19 | 0.917 | 2.58 | 3.4 kHz | narrowband |
| ✗ | Opus 6 (libopus picks narrowband; OSCE inactive) | 2.81 | | +8.26 / +4.65 / +7.98 | 17.3% | 87.7% (52.8) | 2 4 2 2 **1** | 2.34 | 0.849 | 2.41 | 2 kHz | |
| ✗ | Opus 6, forced wideband | 2.99 | | +16.98 / +8.01 / +18.07 | 27.2% | 94.8% (90.1) | | 1.42 | 0.663 | 1.76 (2.58 enhanced) | | |
| ✗ | Mimi, 8 codebooks (1.1 kbps) | 0.50 | | +12.73 / +6.38 / +10.85 | 21.6% | 96.3% | 2 4 2 2 2 | 2.13 | 0.822 | 2.90 | | |
| ✗ | Codec2 3200 | 1.44 | | +11.26 / +9.65 / +24.94 | 26.3% | 86.5% (57.0) | 2 3 2 2 1 | 1.74 | 0.713 | 2.74 | 3.1 kHz | |
| ✗ | EnCodec 1.5 kbps | 0.68 | | +19.87 / +22.64 / +23.64 | 35.3% | 87.1% (51.5) | 2 4 2 2 1 | 1.66 | 0.773 | 2.03 | | |
| ✗ | SNAC 24 kHz (0.98 kbps) | 0.44 | | +23.79 / +10.53 / +22.42 | 32.5% | 86.3% (53.6) | 2 3 2 2 1 | 1.78 | 0.789 | 2.79 | | |
| ✗ | DAC 44 kHz, 9 codebooks (7.7 kbps), m1 and m3 only | 3.49 | | +1.30 (m3) | 5.8% | 98.2% | | 3.78 | 0.938 | 2.56 | | 1.2–1.8× real-time decode: impractical |

**Not tested:**
- **NeuCodec:** its weights are login-gated.
- **Lyra v2:** there's no maintained macOS build. It's a SoundStream codec at 3.2–9.2 kbps; EnCodec and DAC cover the same design.
- **LPCNet and FARGAN:** these are 1.6 kbps vocoders, so expect Codec2/SNAC-like word errors. libopus 1.6 does include FARGAN, but only for loss concealment and DRED.
- **DRED** adds redundancy for lost packets, so it adds bits and doesn't help a file.
- **xHE-AAC:** macOS still can't encode it (round 1).

### Why Opus 12 rather than 9 or 16

Accuracy falls off sharply below 12 kbps:
- At 12 kbps, libopus codes SILK wideband (8 kHz audio) with enough bits.
- At 9 kbps, ΔWER rises to as much as +2.2.
- At 6 kbps it switches to narrowband, and accuracy collapses.

16 kbps would add 25% to the file size for no measurable accuracy gain: 12 is already inside the noise. The NoLACE decoder brings Opus 9 and 12 up to the original's DNSMOS. Bandwidth extension (BWE) restores the 8–12 kHz band: the log-spectral distance there drops from 14.8 to 8.5 dB, against HE-AAC 32's 6.6. Neither changes word accuracy, so use them only for listening.

## 2. Playback architecture each one needs

### Opus 12 in Ogg (recommended)
- **Reading.** AVAudioFile reads it with the correct length, and seeking to 80% plus reading 1 s takes **2–5 ms**, the same as HE-AAC. AVPlayer plays it, and so do WKWebView and Chrome (round 1, Ogg Opus).
- **Meeting Scribe.** Its server `send_file`s whatever `audio_file` names, with Range support, and maps `.opus` to `audio/ogg`. So it plays with **no server change**. Its upload allow-list already includes `.opus`.
- **Re-transcription.** It's unchanged: `Pipeline.transcribe` reads the file through AVAudioFile.
- **Enhanced listening in the app (optional).**
  - Decode with libopus 1.6.1 built with OSCE, at decoder complexity 7 plus `OPUS_SET_OSCE_BWE(1)`, into an `AVAudioSourceNode`.
  - Speed on one efficiency core at background priority: **257×** real time plain, **34×** with NoLACE, **17×** with NoLACE and BWE. A seek re-primes from the Ogg page before the target (≤1 s of audio), which takes **≤ 60 ms**.
  - Cost: libopus with all its ML features is 5.2 MB as a static library. The models inside are about 2.3M weights (NoLACE 1.6M, BWE 0.66M). There's no Core ML, and nothing to download.
- **Encoding.** libopus is plain C (BSD), so it can go in as a SwiftPM C target. Writing Ogg takes about 100 lines; the prototype here took 60 in Python. Getting the pre-skip and end-trim granules right means durations match. The encoder runs at 30–50× real time at complexity 10 under background QoS, about 1–2 min per meeting hour.

### Neural codecs (not recommended now)
- **Storage.** They'd need a private container: a header with the codec, the model hash and the sample rate, then packed codes in blocks of about 1 s for seeking. Entropy-coding the tokens saves only 2–17% (order-0 bound: DAC 2%, Mimi 32 7%, EnCodec 12–17%).
- **Playback** means decoding near the playhead in chunks of about 10 s:

  | | Decode speed | Seek latency | Full decode of a 1 h meeting | Model |
  |---|---:|---:|---:|---|
  | Mimi | ~22× | ~0.5 s | ~2.7 min | 385 MB. A streaming, causal design, with MLX-Swift ports (kyutai moshi-swift, mlx-audio-swift). |
  | DAC 16 kHz | 5.6× | ~2 s | ~11 min | 283 MB fp32. Not causal; no Swift or Core ML port exists, so a conversion would have to be built and validated. |
  | Qwen3 | 4.6× | | | 650 MB |

  Decode speeds are on the GPU at background priority.
- **Meeting Scribe** couldn't play these files at all. Its Flask server would need a decode endpoint that calls the app's CLI and caches a temporary `.m4a`. The first play of a long meeting would wait minutes.
- **Re-transcription** would need a full decode to a temporary file first.
- **Native path.** None of these has an Apple-supported encoder or decoder. Each would add a 0.3–0.7 GB model to the app, and that exact model would be needed forever to hear the archive.

## 3. Tiering by age: N = 90 days

- **Two copies only while they overlap.** Days 0–90 keep `audio.m4a` (HE-AAC 32: fullband in every player, the most accuracy headroom). The Opus 12 file is written at processing time from the original tracks and kept alongside. At day 90 housekeeping verifies `audio.opus`, switches `audio_file` and retires `audio.m4a`.
- **Why 90 days:**
  - It covers the 30-day track window, when re-processing actually happens.
  - It covers the follow-ups and quarterly reviews that send people back to recent meetings.
  - The cost of the longer hot tier is small and doesn't grow: about 55 hours × 15 MB = 0.8 GB, or 0.55 GB more than N = 30.
  - N = 365 would hold about 3.3 GB in the hot tier for very little benefit.
- **Make it a setting:** Archive older meetings after **90 days** (default), 30 days, 1 year, or Never.
- **Optional third tier: not now.** A neural tier after 1–2 years would save about 0.6 GB a year.

## 4. Speech-aware tricks and other ideas

| Idea | Result |
|---|---|
| VBR in silence, keeping every timestamp | Apple HE-AAC: on a 60 s test, CBR 248,605 B, ABR 253,713, constrained VBR 275,609, VBR 297,463. Silence costs full rate in every mode. Opus VBR already spends little on silence, and DTX saved 1.0–4.1% more with timing exact (packets are still there). Not worth custom work. |
| Lower bandwidth for single-speaker stretches, per-speaker settings | Not built: the codecs already allocate bits to whoever is talking. With speech density this high, the ceiling is the same few percent as above, and switching bandwidth mid-file risks audible jumps. |
| HE-AAC tuning | At equal bitrate, a 24 kHz or 16 kHz input gives the same file size as 48 kHz. The only knob is the strategy (above). The floor is 10 kbps requested, giving 11.2 kbps; 6 and 8 are refused. |
| Container overhead | `.m4a` HE-AAC 32 measures 33.4 kbps, about 4% over nominal (sample tables). Ogg Opus adds 0.62 kbps at 20 ms frames and 0.36 kbps at 60 ms. |
| Opus 60 ms frames | −2% size at 12 kbps. At 9 kbps PESQ went up from 3.18 to 3.35 at −4% size. Worth one transcription check before choosing it. |
| Duplicate imports | 8 pairs, 3.5 h. In 3 pairs `audio.m4a` is byte-identical; in 5 the audio matches to 37–58 dB SNR. Each pair has a different title and transcript. Offer "Merge duplicates", or at least APFS-clone the identical ones (21 MB). Never delete one automatically. |

## 5. Risk and complexity against HE-AAC 32

| | HE-AAC 32 (shipped) | + Opus 12 tier | + neural tier |
|---|---|---|---|
| Library now (115.7 h with audio) | 1.9 GB | ≈1.1 GB | ≈0.9 GB |
| Growth (≈220 h a year) | ≈3.3 GB/yr | ≈1.2 GB/yr + 0.8 GB hot | ≈0.6 GB/yr + 0.8 GB hot |
| Players | all, built in | all, built in (8 kHz band outside the app) | the app only, through a model; Meeting Scribe needs a server change |
| Code to add | – | libopus C target, Ogg writer, one housekeeping step, a setting; optional enhanced player | above, plus a model runtime, a private container, chunked GPU decode, a Meeting Scribe decode endpoint |
| What can make a recording unplayable | nothing | nothing realistic: Opus is an IETF standard (RFC 6716) with decoders everywhere | losing or changing the model |
| Re-transcription cost | baseline | within noise (direct); ≈+0.4 (from HE-AAC 32) | +0.4 to +1.1 |
| Reversible | – | until the HE-AAC copy is emptied | same |

The Opus tier's real risks are small and checkable:
- **The Ogg writer.** Verify duration and loudness envelopes before each swap, exactly as `compact_library.py` does now.
- **Generation loss** for the existing library: measured, about half a point of ΔWER, and a speaker-count wobble on the hard 5-speaker meeting.
- **A bundled C library** has to be kept up to date.

## 6. Recommendation and migration path

1. **App (new meetings):**
   - Add libopus 1.6.1 (OSCE on) as a C target.
   - Add `AudioStore.writeOpus(tracks:offsets:to:bitrate: 12_000)` with application voip, VBR, complexity 10 and 20 ms frames. It reuses `AudioStore`'s mixing, and the Ogg writer sets pre-skip and end trim.
   - Write `audio.opus` at processing time, **from the original tracks** (or from an import's source file), next to `audio.m4a`. It adds about 2 min of background encoding per meeting hour.
2. **Housekeeping at 90 days:**
   - Verify `audio.opus`, with the same checks the Compactor uses for `audio.m4a`.
   - Set `audio_file` to `"audio.opus"`.
   - Move `audio.m4a` to `Compaction backup/`, using the existing manifest and undo.
   - Skip pinned meetings ("Keep tracks" or a new "Keep full quality").
3. **Existing library** (≈82 h older than 90 days, plus the rest as it ages):
   - **The originals can no longer be the source** (see Risks), so transcode the HE-AAC 32 files to Opus 12.
   - The measured generation loss at 12 kbps is +0.84 / +0.49 / +0.44 points against direct encoding's +0.29 / +0.75 / +0.44. PESQ drops from 3.94 to 3.59.
   - **Never do this at 9 kbps:** that was +2.3 / +1.0 / +2.4.
   - If the 2026-12-10 backup or snapshot still exists somewhere, encode from it instead.
4. **Player (optional, later):** add an "Enhanced voice" decode path through the bundled libopus, with NoLACE and BWE. Transcription keeps using AVAudioFile's plain decode.
5. **Settings → Storage:** add "Archive older meetings: after 90 days / 30 days / 1 year / Never" and show the projected saving.
6. **Not now:** neural codecs. Re-test yearly with this same harness. The trigger to reconsider would be a codec with an Apple- or IETF-standard decoder, or ΔWER within noise at 2–3 kbps.

## Risks and caveats found during this research

- **Pre-compaction originals.** If the pre-compaction backup or snapshot has already been emptied, any future Opus 12 migration for existing meetings must transcode from the HE-AAC 32 files (carrying the measured generation loss above). Keep a backup before emptying if you expect to re-encode from the originals.
- **Core ML errors under load.** "Unable to compute the asynchronous prediction using ML Program" failed 4 of 111 `--process` attempts. They came in one busy stretch, two attempts each on two meetings. Both meetings passed when retried later, so it's load-related, not the input. The app's one in-process retry (e77d5d7) wasn't enough there, because both of the CLI's attempts failed back to back. A delayed retry, or a CPU-only fallback for the last attempt, would cover it.
- **The m2 speaker count is the canary.** The 5-speaker meeting dropped to 4 under six candidates: Opus 9 enhanced, Opus 12 from HE-AAC 32, Apple Opus 8, Qwen3, Opus 6 and Opus 6 wideband. Watch it in any future codec change.
- **Metrics.** PESQ, STOI and DNSMOS stand in for listening, not replace it. Before switching any meeting's `audio_file`, listen to one Opus 12 file in Meeting Scribe (plain decode) and one in the app.
