# Speaker-tag prototype (research only)

Proposes names for the speakers of a new meeting by matching FluidAudio's own diarizer clusters against voice
prints built from meetings the user has already named. It never writes the meeting folder, the transcript or the
library; it only writes a report (`<meeting id>.md` / `.json`) into the output folder you give it.

## Files

| File | What |
|---|---|
| `build_voiceprints.py` | Builds a voice-print store from named meetings **strictly before** a cutoff time |
| `speaker_tag.py` | Tags one meeting folder with a store; writes the report |
| `spktag_common.py` | Shared code: meeting/transcript parsing, running the diarizer, cluster-to-label matching |
| `config.example.json` | Paths and thresholds (no names, no voice prints) |

No voice prints, embeddings, names or audio are kept in this folder. The store, the reports and any cache live
wherever the config / command line point.

## How it works

1. **Diarize like the app.** Each audio file the app would diarize (VoiceInk recordings: `mic.caf` and `system.caf`
   separately; imports and Meeting Scribe meetings: the single file) is decoded to 16 kHz mono in `scratch_dir`
   (deleted right after) and run through `fa-diarize`, a tiny harness that calls FluidAudio's
   `OfflineDiarizerManager.process` with the app's default config plus `exposeChunkEmbeddings = true`.
   With `fa_cache_dir` set, earlier outputs of the same harness are reused; `cache_only: true` never runs it.
2. **Inline voice vector per cluster.** The mean of the diarizer's own L2-normalised chunk embeddings of that cluster
   (`embedding: "m256"`), or FluidAudio's `speakerDatabase` centroid (`"c256"`). No second model pass.
3. **Voice prints.** One prototype per (earlier meeting, diarizer cluster) whose transcript label carries a name the
   user typed (>= 80 % of the cluster's labelled time on that label, >= 3 s). Mic clusters that mostly coincide with
   system-track speech (loudspeaker echo) are skipped. A person's print = normalised mean of their prototypes.
4. **Decision per cluster.** cosine to every person's print; `auto` if score >= `tau`, margin over the 2nd-best person
   >= `delta` and cluster speech >= `min_speech_s`; `suggest` if score >= `suggest_tau`; else `none`. At most one auto
   tag per person per meeting. `P(correct)` comes from a logistic calibration fitted on earlier meetings only.

## Usage

```bash
python build_voiceprints.py --config config.json --library "<Transcripts dir>" \
    --before 2026-12-11T10:34:17 --out <store dir> [--identity-map identity_map.json]
python speaker_tag.py --config config.json --meeting "<Transcripts dir>/<meeting folder>" \
    --store <store dir> --out-dir <reports dir>
```

`speaker_tag.py` refuses a store built from meetings after the meeting being tagged.
Requirements: Python 3.12 with numpy and scipy; ffmpeg; the `fa-diarize` binary (Swift package depending on
FluidAudio at the app's pinned revision) and a copy of FluidAudio's offline diarizer models (`models_dir`).

## Config keys

`fa_diarize_bin`, `models_dir`, `scratch_dir` (required); `fa_cache_dir`, `cache_only`, `identity_map` (optional
display-name -> canonical-identity map: `{"names": {display: {"identity": ..., "label_class": ...}}}`);
`embedding` (`m256` | `c256`); `thresholds` {`tau`, `delta`, `min_speech_s`, `suggest_tau`}; `calibration`
{`w`, `mu`, `sd`, `margin_cap`}. The thresholds in `config.example.json` are the operating point chosen in the
evaluation (see the research write-up); they are only valid for the same embedding and method.
