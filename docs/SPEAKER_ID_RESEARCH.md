# Speaker ID: can VoiceInk Meetings tag recurring speakers automatically?

Research only, 2026-12-14. No app code, no library file and no `transcript.json` was changed.

## Bottom line

1. **Yes, and it costs the transcript nothing.** FluidAudio's diarizer already computes a voice vector for every
   speaker it finds. It hands that vector back today (`DiarizationResult.speakerDatabase`) and the app throws it away.
   Matching it against stored voice prints takes **0.04 ms per meeting**, so tagging adds **0 seconds** to
   transcription. No second model and no config change are needed.
2. **Auto-tag one person now: you.** On meetings the system had never seen, your voice print auto-tagged you
   **41 times out of 41 with 0 errors**, and caught 41 of your 46 clusters. That is 100% measured precision, with a 95%
   lower bound of 91.4%.
3. **For colleagues, suggest a name and let you confirm.** Nobody is wrong yet, but nobody has enough meetings to prove
   it:

   | Person | Auto-tags | Errors |
   |---|---|---|
   | Speaker A | 7 | 0 |
   | Speaker B | 4 | 0 |
   | Speaker C | 3 | 0 |
   | Speaker D | 2 | 0 |
   | Speaker E | 2 | 0 |
   | Speaker F | 1 | 0 |
   | Speaker G | 1 | 0 |

   - Speaker G is almost never auto-tagged: their voice sits just under the strict threshold.
   - **No one, you included, has statistically proven the 99.5% bar yet.** Proving it takes about 600 clean tags per
     person with no errors; you have 41, and each colleague has 1–7.
4. **Unknown voices were never mistaken for a known person.**
   - 0 false accepts on 21 test clusters (40 across all later meetings) from people who had no voice print yet.
   - 0 of 37 when each person's own print was removed and someone else had to resist claiming their voice.
5. **The only wrong tag in the whole study was almost certainly a labelling slip, not a model error.**
   - In *Meeting 1 (quarterly review)*, both transcript labels B and C were named as the microphone owner.
   - Label C addresses the microphone owner directly by name, so it isn't them.
   - All five models score that cluster as Speaker B (0.83–0.89) and as the microphone owner at 0.05–0.16.
   - Worth a 10-second listen; if it's Speaker B, the error count is zero.
6. **Use FluidAudio's own model (the one already in the app).** Of the 16 open models tested on cloud GPUs, none was clearly
   more accurate on this data.
   - Every confidence interval overlaps, and the best ones would add at most 3 correct tags on the test meetings.
   - They are 17–950× slower on the Mac.
7. **Bonus, immediately useful: it fixes VoiceInk's automatic "Me".** Your voice print scored:
   - 0.91–0.95 on every "Me" that really was you;
   - −0.06 to 0.20 on every "Me" that was someone else or speaker echo (7 meetings).

   It also split one "Me" that had merged you and Speaker F.
8. **Each colleague needs about 5–10 minutes of confirmed speech.** Beyond 10 minutes, recall stops improving
   (about 87–89%). Precision is set by the threshold and by label errors, not by more minutes.

**Conviction**
- High: inline costs nothing and is as accurate as a separate pass; FluidAudio's model is the right one.
- High: no one is *proven* at 99.5%.
- Medium: the per-colleague point estimates, which rest on 1–9 test meetings each, with some label noise.

## Who can be auto-tagged

Voice prints are built only from earlier meetings. The threshold was chosen only on meetings up to 2026-09-15; "test"
means the meetings after that date.

| Person | Inline test: right / own clusters, wrong | After-transcript test: right / own, wrong | All later meetings: right / own, wrong | 95% CI on precision | Verdict |
|---|---|---|---|---|---|
| You | 10 / 12, 0 | 18 / 21, 0 | **41 / 46, 0** | 0.914–1.000 | **Auto-tag now** (point estimate meets the bar) |
| Speaker A | 3 / 3, 0 | 2 / 4, 0 | 7 / 9, 0 | 0.59–1.00 | Suggest; no errors so far |
| Speaker B | 3 / 4, 1* | 3 / 4, 0 | 4 / 5, 0 | 0.40–1.00 | Suggest; *the one "error" is the mislabel above |
| Speaker G | 1 / 3, 0 | 0 / 3, 0 | 0 / 6, 0 | n/a (1 tag) | Suggest; right every time as top guess, but below the threshold |
| Speaker F | 1 / 1, 0 | 0 / 1, 0 | 0 / 2, 0 | n/a | Suggest; too little data |
| Speakers C, D, E | no meetings after August | | 2/3, 3/4, 2/2; 0 wrong | n/a | Suggest; too little data |
| Everyone else (~80 people) | | | | | Not enrolled: 1–2 meetings each, or under 5 minutes |

**Supporting figures**
- "Suggest" tier (below auto): 7 of 8 right.
- Best guess: the top-ranked name was right for 33 of 37 enrolled-person clusters.
- Calibration (expected calibration error 0.02): the model's own probability on auto-tags averages 0.98, so it does
  not itself claim 99.5% per tag.

## Recommended design

**Model**
- FluidAudio's WeSpeaker ResNet34 voice vectors (256 numbers per speaker), exactly as the diarizer produces them.

**Voice print**
- The average of the person's previously confirmed clusters, compared by cosine similarity.
- Tried and rejected:
  - PLDA scoring, best-single-meeting matching and top-2 averaging were no better;
  - score normalisation (AS-norm) was much worse.

**Decision rule, per diarized speaker**

| Tier | When | Inline thresholds from this study |
|---|---|---|
| Auto | score ≥ τ AND lead over the second-best person ≥ δ | τ = 0.70, δ = 0.24 |
| Suggest | score ≥ suggest τ | suggest τ = 0.70 |
| None | otherwise | |

- At most one auto-tag per person per meeting; a diarizer split gets the second cluster as a suggestion.
- **Inline, not after the transcript:**

  | Approach | Extra time per meeting |
  |---|---|
  | Inline | 0 s |
  | After-transcript pass, 30 min | 5.5–12 s on a busy Mac, an estimated 2–4 s on a quiet one |
  | After-transcript pass, 60 min | 8–9 s on a busy Mac, an estimated 2–4 s on a quiet one |

  The after-transcript pass reads the audio a second time and gained no accuracy.

## Cost on this Mac (M4 Air)

| Item | Number |
|---|---|
| Today's processing | ~95–130 s for a 30-min meeting; ~170–182 s for 60 min (median 182 s over 14 recordings) |
| Inline tagging, extra time | **0 s.** `speakerDatabase` is already returned. Exposing the finer per-chunk vectors measured 64 vs 70 s (28 min) and 143 vs 136 s (60 min), within noise |
| Matching | 0.04 ms per meeting (100 people × 20 prints); 0.4 ms at 500 people |
| Extra memory | none measurable |
| Storage | ~1 KB per stored prototype; you after 6 months ~60–120 KB; a colleague 3–17 KB |
| After-transcript fallback | 2–12 s per meeting (FluidAudio model on the Neural Engine) |
| Best outside models, if run after the transcript | 13–39 s per minute of speech on the Mac CPU (ReDimNet-B2 / ReDimNet2-B6), unless converted to Core ML |

## Model comparison (16 open models plus FluidAudio's)

Scores are per speaker per meeting, across different meetings, using only names you typed: 152 clusters, 52 people,
61 meetings. "Deployment" means the audio the app now records: VoiceInk tracks and 32 kbps AAC.

| Model | Deployment: misses at 0.1% false accepts | Library error rate (EER) [95% CI] | Mac seconds per minute of speech | Ships natively? |
|---|---|---|---|---|
| ReDimNet-B2 | 9.7% | 2.2% [0.6–3.7] | 13 (CPU) | Converted to Core ML; equivalence not yet checked |
| ReDimNet-B5 | 11.0% | 1.9% [0.4–3.4] | 31 | convertible |
| ECAPA (SpeechBrain) | 11.2% | 2.3% [0.6–4.5] | 4 | convertible |
| WeSpeaker ResNet293 | 12.9% | 1.9% [0.8–3.2] | 47 | convertible |
| **FluidAudio WeSpeaker (in app)** | **13.1%** | **1.7% [0.7–3.0]** | **0.24 (Neural Engine)** | **yes** |
| ECAPA2 | 15.5% | 2.6% | 229 | no (non-commercial licence) |
| TitaNet-L | 16.5% | 2.9% | 11 | convertible |
| ReDimNet2-B6 | 21.0% | 1.5% [0.4–2.8] | 39 (5.9 as Core ML port) | public port, fp16 drift |
| WavLM-SV, Mandarin models | 25–67% | 5–19% | — | not suitable |

- The "misses" column rests on about 2,000 impostor pairs, so a single false accept moves it by several points; the
  top group is statistically tied.
- **Audio quality barely matters at speaker level.**
  - Opus 12 kbps archives and HE-AAC 32 kbps copies of the same speech give error rates within 1 point of each other.
  - VoiceInk's separate track, the 32 kbps mix and Opus 12 re-encodes all separated speakers perfectly in the small
    test (16 / 120 pairs).
- **A single 10-second snippet is far too weak** (14–16% error rate). Always score a whole speaker cluster.

## Failure modes

1. **Wrong labels are the biggest risk, and they cap the threshold.**
   - 21 of 162 named clusters look mislabelled or merged.
   - Two are clusters labeled with the microphone owner's name that aren't them: *Meeting 2 (partner sync)* label B, and
     *Meeting 1 (quarterly review)* label C above.
   - These raise the threshold and cost recall. A confirm/reject UI cleans them over time.
2. **One global threshold is too strict for some voices.**
   - Speaker G's own clusters score 0.63–0.82 and their name is always the top guess, but the global threshold is 0.82 on the
     after-transcript path.
   - Per-person thresholds would fix this, but not until each person has enough rejected impostors to set them safely.
3. **Diarizer splits.** One person sometimes becomes two clusters in a meeting. Only one gets auto-tagged; the other
   becomes a suggestion (2 of 6 such cases were right).
4. **Echo on the mic track.** When the call plays through the laptop speakers, the mic re-records the remote voice.
   Echo clusters must never become voice prints; the prototype skips them.
5. **Recording-setup shift costs recall, not precision.**
   - Enrolling only from old Meeting Scribe mixed audio and testing on VoiceInk tracks recalled 9 of 14 clusters,
     with 0 errors.
   - Adding a few confirmed VoiceInk meetings raised that to 11 of 14.
6. **Small samples.**
   - Speakers C, D, and E have no meetings after August, so the "next meeting" test only exercises you and Speakers A, B,
     F, and G.
   - The inline path was measured on 30 meetings (15.4 h; all 15 VoiceInk recordings plus 15 older ones), because
     memory pressure from other apps stalled the run.
7. **Silent auto-naming has gone wrong before.** Meeting Scribe's June voice profiles auto-named 30 speakers, and you
   later corrected 11 of them (37%). That is the case for suggest-and-confirm plus an "auto" tier only for proven
   voices.

## Privacy notes

- **Voice prints are biometric data.**
  - Store them only on the Mac, in the app's Application Support, not in the meetings library or anything that syncs.
  - They are small: 256 numbers per prototype.
  - Keep them per person and deletable, and never upload them.
- **Enrolment needs no new recording:** voice prints come only from clusters you have named or confirmed.
  - Offer "forget this person", which deletes their prints and their auto-tag status.
  - Don't enrol anyone who has objected.
- **Many colleagues are in the UK/EU or US states with biometric laws** (e.g. Illinois' biometric privacy law, BIPA;
  GDPR treats voice prints as special-category data). Keeping prints local, purpose-limited to labelling your own
  notes, and deletable on request covers the practical path.
- **How this research handled the data:**
  - Heavy extraction for the comparison models ran on private, ephemeral cloud GPU VMs with local scratch disks only (no
    shared cloud storage).
  - All ephemeral VMs were wiped and terminated after extraction.
  - FluidAudio's models ran only on the Mac.
  - The scratch caches (voice vectors, decoded audio) are deleted at the end of the project.

## How it could fit into the app (sketch; not built)

1. **Collect.** After diarization, keep each cluster's `speakerDatabase` vector (and the track it came from) next to
   the meeting, e.g. a `speakers_meta` block in `transcript.json`. This needs no extra compute.
2. **Match.**
   - Score each cluster against the local voice-print store.
   - Skip echo-suspect mic clusters.
   - Always score your own print on the mic track, so the automatic "Me" is set by voice instead of loudness.
3. **Show, never silently overwrite.**
   - **Auto tier**, only for people who have "graduated": the name appears with a small "auto" badge and one-click undo.
   - **Suggest tier:** a chip next to "Speaker 2" reading "Speaker G? ✓ ✗".
   - **A name you typed is never changed.**
   - Record where each name came from (typed / confirmed / auto) so this evaluation can be rerun on clean labels.
4. **Learn.**
   - ✓ adds the cluster as a new prototype.
   - ✗ records a negative, which is what per-person thresholds need.
   - Undoing an auto-tag demotes that person back to "suggest".
5. **Graduation rule** (your call): a person moves to auto after N confirmed suggestions in a row with 0 rejections.
   - N = 20 gives a 95% lower bound of about 86%.
   - N = 60 gives about 95%.
   - Proving 99.5% takes about 600. Start with you only.
6. **Backfill (optional).**
   - Run the same matching over the 152 unlabelled archive meetings, at about 0.24 s per minute of speech on the Neural
     Engine, to generate suggestions.
   - This is the fastest way to collect confirmations for colleagues.

## How it was tested

- **Data**
  - 408 meetings, 213 with audio (119.7 h); 61 meetings carry names you typed; 87 people.
  - 8 people pass the bar of at least 3 meetings and 5 clean minutes: you and Speakers A–G.
  - Only names you typed count as truth. VoiceInk's automatic "Me" and Meeting Scribe's June auto-profiles don't.
  - Duplicate imports (15 groups) are treated as one meeting.
- **"Next meeting" protocol**
  - Meetings were processed in date order. Each one was scored using voice prints built only from earlier meetings
    (never its own duplicates).
  - Thresholds were chosen only on meetings up to 2026-09-15 and applied unchanged afterwards. "All later meetings"
    re-chooses them before each meeting from the past only.
- **Unknowns**
  - People you named but who weren't enrolled yet.
  - Leave-one-person-out tests.
  - Unnamed "Speaker X" clusters were never counted as negatives: they often contain known people. 174 such hits are
    listed for review, mostly you.
- **Inline path:** FluidAudio's offline diarizer with the app's default config, run in a separate harness (never the
  app), on the same files the app diarizes (mic and system tracks separately for VoiceInk recordings).
- **Audio formats:** the Opus 12 kbps archives were also compared against their HE-AAC 32 kbps originals.

**Coverage at write-up:** FluidAudio's own after-transcript vectors were 93% extracted; the last 20 files were stalled by
memory pressure from other apps. All 16 comparison models were 100% extracted.

## Reproducing it

- **Code:** `research/speaker-id/`
  - the prototype (`prototype/`): proposes tags for one meeting into a separate report and refuses to write inside the
    library;
  - the Swift harness that runs FluidAudio's diarizer and embedder outside the app (`fa-embed/`);
  - the embedding wrapper (`tools/`).
- **Not in the repo:** voice prints, embeddings, names and audio. The full analysis scripts contain colleagues' names,
  so they were kept out of the repo.
