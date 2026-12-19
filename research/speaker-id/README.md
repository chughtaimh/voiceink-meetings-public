# research/speaker-id

Research code for `docs/SPEAKER_ID_RESEARCH.md` (2026-12-14). It is not part of the app build and never touches the
app, the meetings library or any `transcript.json`.

| Folder | What |
|---|---|
| `prototype/` | `build_voiceprints.py` builds a voice-print store from meetings you named *before* a cutoff; `speaker_tag.py` proposes tags (auto / suggest / none) for one meeting and writes a report to a folder you choose. It refuses to write inside the library. See `prototype/README.md`. |
| `fa-embed/` | A separate Swift package (products `fa-embed`, `fa-diarize`) that runs FluidAudio's embedder and offline diarizer exactly as the app does, outside the app. It depends on the app's pinned FluidAudio checkout by relative path (`../../../.build/checkouts/FluidAudio`). |
| `tools/` | `embed.py`: one CLI over the compared embedding models (FluidAudio via `fa-embed`, plus PyTorch/ONNX models). `decode.sh`: read-only ffmpeg decode to 16 kHz mono. Both expect `SPKID_W` to point at a scratch workspace. |

Build the harness:

```bash
cd research/speaker-id/fa-embed && taskpolicy -b nice -n 20 swift build -c release
```

Nothing biometric lives here. Voice prints, embeddings, names and audio stay in a scratch workspace, outside the repo,
and should be deleted after use. The full audit and evaluation scripts are not included because they embed colleagues'
names.
