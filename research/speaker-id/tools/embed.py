#!/usr/bin/env python3
"""One interface for every speaker-embedding candidate.

    $W/env/spk/bin/python -I $W/tools/embed.py --model <name> --wav <16k mono wav> \
        --segments <json> --out <npz> [--device cpu|mps|cuda|coreml|ane] [--threads 4]

Portable: on Linux/CUDA run with --device cuda after tools/fetch_weights.py; the workspace
root defaults to this file's parent's parent (override with SPKID_W). fa-* and *-coreml models are macOS-only.
Many meetings x many models with one model load each: tools/embed_batch.py.

--segments: JSON array of [start_s, end_s] pairs (or objects with "start"/"end", or a .jsonl
of such objects). Rows of the output are in input order.

Output .npz:
  emb       float32 [N, D]  raw embeddings (NOT normalised; L2-normalise before cosine). NaN rows
                            where valid == False.
  valid     bool    [N]     False when the segment is shorter than --min-seg-s or out of range.
  dur       float32 [N]     clamped segment duration in seconds.
  n_pieces  int16   [N]     number of <= --max-chunk-s pieces averaged.
  model     str, meta str (JSON: policy, timings, versions).

Segment policy (identical for every Python model; FluidAudio models follow FluidAudio, see
README): segments < --min-seg-s (default 0.5 s) are not embedded. Segments longer than
--max-chunk-s (default 10 s) are split into the fewest equal pieces <= max-chunk-s; the raw
piece embeddings are averaged (what FluidAudio's embedSpans does). Pieces shorter than
max(--min-tile-s, the model's hard minimum) are tiled (repeated end to end) up to it.
"""
from __future__ import annotations

import argparse
import json
import math
import os
import subprocess
import sys
import time

W = os.environ.get("SPKID_W") or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))  # research workspace
M = os.environ.get("SPKID_MODELS") or f"{W}/models"
IS_MAC = sys.platform == "darwin"
os.environ.setdefault("HF_HOME", f"{M}/hf")
os.environ.setdefault("TORCH_HOME", f"{M}/torch")
os.environ.setdefault("XDG_CACHE_HOME", f"{M}/cache")
os.environ.setdefault("HF_HUB_OFFLINE", "1")          # weights are pre-fetched; never phone home
os.environ.setdefault("HF_HUB_DISABLE_TELEMETRY", "1")
os.environ.setdefault("TRANSFORMERS_OFFLINE", "1")
os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")

import numpy as np  # noqa: E402
import soundfile as sf  # noqa: E402

SR = 16000
FA_BIN = f"{W}/tools/fa-embed/.build/release/fa-embed"

# name -> spec. src/license recorded in models.csv too.
MODELS: dict[str, dict] = {
    # FluidAudio (Core ML, Swift harness)
    "fa-wespeaker": dict(kind="fa", fa="wespeaker", dim=256),
    "fa-wespeaker-plda": dict(kind="fa", fa="wespeaker-plda", dim=128),
    "fa-campplus": dict(kind="fa", fa="campplus", dim=192),
    # sherpa-onnx exports (ONNX Runtime; sherpa computes each model's own fbank front end)
    "wespeaker-r34-lm": dict(kind="sherpa", file="wespeaker_en_voxceleb_resnet34_LM.onnx"),
    "wespeaker-r293-lm": dict(kind="sherpa", file="wespeaker_en_voxceleb_resnet293_LM.onnx"),
    "wespeaker-campplus-lm": dict(kind="sherpa", file="wespeaker_en_voxceleb_CAM++_LM.onnx"),
    "titanet-l": dict(kind="sherpa", file="nemo_en_titanet_large.onnx"),
    "titanet-s": dict(kind="sherpa", file="nemo_en_titanet_small.onnx"),
    "3ds-eres2net-vox": dict(kind="sherpa", file="3dspeaker_speech_eres2net_sv_en_voxceleb_16k.onnx"),
    "3ds-eres2netv2-zh": dict(kind="sherpa", file="3dspeaker_speech_eres2netv2_sv_zh-cn_16k-common.onnx"),
    "3ds-campplus-zhen": dict(kind="sherpa", file="3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx"),
    # PyTorch
    "ecapa-sb": dict(kind="speechbrain", repo="speechbrain/spkrec-ecapa-voxceleb"),
    "redimnet-b2": dict(kind="redimnet", hub="ReDimNet", entry="ReDimNet", kw=dict(model_name="b2", train_type="ft_lm", dataset="vox2")),
    "redimnet-b5": dict(kind="redimnet", hub="ReDimNet", entry="ReDimNet", kw=dict(model_name="b5", train_type="ft_lm", dataset="vox2")),
    "redimnet2-b2": dict(kind="redimnet", hub="redimnet2", entry="redimnet2", kw=dict(model_name="b2", train_type="lm", dataset="vox2")),
    "redimnet2-b3-mix": dict(kind="redimnet", hub="redimnet2", entry="redimnet2", kw=dict(model_name="b3", train_type="lm", dataset="vb2+vox2+cnc2_v0")),
    "redimnet2-b6-vb2": dict(kind="redimnet", hub="redimnet2", entry="redimnet2", kw=dict(model_name="b6", train_type="lm", dataset="vb2+vox2_v0")),
    "redimnet2-b6-coreml": dict(kind="coremlc", path=f"{M}/coreml/redimnet2-b6-aufklarer/ReDimNet2B6.mlmodelc",
                                inp="audio", out="embedding", fixed=96000, max_chunk_s=6.0),
    "ecapa2": dict(kind="ecapa2", repo="Jenthe/ECAPA2"),
    "wavlm-sv": dict(kind="wavlm", repo="microsoft/wavlm-base-plus-sv"),
}
# Hard minimum piece length (s) each backend needs to produce an embedding; shorter pieces are tiled.
HARD_MIN_S = {"coremlc": 6.0, "sherpa": 0.5, "speechbrain": 0.25, "redimnet": 0.5, "ecapa2": 0.5, "wavlm": 0.25, "fa": 0.0}


def hf_snapshot(repo: str) -> str:
    from huggingface_hub import snapshot_download
    return snapshot_download(repo)


def tile(x: np.ndarray, n: int) -> np.ndarray:
    if len(x) >= n or len(x) == 0:
        return x
    return np.tile(x, math.ceil(n / len(x)))[:n]


class Backend:
    dim: int
    params: int | None = None
    files: list[str] = []

    def embed(self, pieces: list[np.ndarray]) -> np.ndarray:  # [P, D]
        raise NotImplementedError


class Sherpa(Backend):
    def __init__(self, spec, device, threads):
        import sherpa_onnx
        path = f"{M}/sherpa/{spec['file']}"
        provider = {"coreml": "coreml", "cuda": "cuda"}.get(device, "cpu")
        cfg = sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=path, num_threads=threads, provider=provider)
        if not cfg.validate():
            raise RuntimeError(f"bad sherpa config for {path}")
        # The PyPI sherpa-onnx wheel is CPU-only on Linux; a 'cuda' provider it lacks falls back to CPU inside
        # sherpa (with a warning). Small models: CPU on the VM is fine.
        self.ex = sherpa_onnx.SpeakerEmbeddingExtractor(cfg)
        self.provider = provider
        self.dim = self.ex.dim
        self.files = [path]
        try:
            import onnx
            m = onnx.load(path)
            self.params = int(sum(np.prod(t.dims) for t in m.graph.initializer))
        except Exception:
            self.params = None

    def embed(self, pieces):
        out = []
        for p in pieces:
            s = self.ex.create_stream()
            s.accept_waveform(sample_rate=SR, waveform=p)
            s.input_finished()
            if not self.ex.is_ready(s):
                raise RuntimeError(f"sherpa: piece of {len(p)/SR:.2f}s too short")
            out.append(np.asarray(self.ex.compute(s), dtype=np.float32))
        return np.stack(out)


class Torch(Backend):
    def __init__(self, device, threads):
        import torch
        torch.set_num_threads(threads)
        self.torch = torch
        if device == "cuda" and not torch.cuda.is_available():
            raise SystemExit("--device cuda requested but torch.cuda.is_available() is False")
        self.dev = torch.device(device if device in ("mps", "cuda") else "cpu")

    def count(self, module):
        self.params = int(sum(p.numel() for p in module.parameters()))

    def sync(self):
        if self.dev.type == "mps":
            self.torch.mps.synchronize()
        elif self.dev.type == "cuda":
            self.torch.cuda.synchronize()


class SpeechBrainECAPA(Torch):
    def __init__(self, spec, device, threads):
        super().__init__(device, threads)
        from speechbrain.inference.speaker import EncoderClassifier
        src = hf_snapshot(spec["repo"])
        self.m = EncoderClassifier.from_hparams(source=src, savedir=f"{M}/sb/ecapa", run_opts={"device": str(self.dev)})
        self.m.eval()
        self.count(self.m.mods.embedding_model)
        self.dim = 192
        self.files = [f"{src}/embedding_model.ckpt"]

    def embed(self, pieces):
        # One piece at a time: padded batches (relative wav_lens) hit a pathological slow conv path on
        # this arm64 torch build (16 x 5 s did not finish in 10 min; 1 x 5 s takes ~1 s).
        torch = self.torch
        out = []
        with torch.inference_mode():
            for p in pieces:
                x = torch.from_numpy(p)[None].to(self.dev)
                out.append(self.m.encode_batch(x, torch.ones(1, device=self.dev)).reshape(-1).float().cpu().numpy())
        return np.stack(out)


class ReDimNet(Torch):
    def __init__(self, spec, device, threads):
        super().__init__(device, threads)
        torch = self.torch
        self.m = torch.hub.load(f"{M}/hub/{spec['hub']}", spec["entry"], source="local", **spec["kw"])
        self.m.eval().to(self.dev)
        self.count(self.m)
        with torch.inference_mode():
            self.dim = int(self.m(torch.zeros(1, SR * 2, device=self.dev)).shape[-1])
        kw = spec["kw"]
        name = f"{kw['model_name']}-{kw['dataset']}-{kw['train_type']}.pt"
        self.files = [f"{M}/torch/hub/checkpoints/{name}"]

    def embed(self, pieces):
        # No padding masks in ReDimNet's pooling, so pieces run one at a time (exact lengths).
        torch = self.torch
        out = []
        with torch.inference_mode():
            for p in pieces:
                out.append(self.m(torch.from_numpy(p)[None].to(self.dev)).float().cpu().numpy()[0])
        return np.stack(out)


class ECAPA2(Torch):
    def __init__(self, spec, device, threads):
        super().__init__(device, threads)
        torch = self.torch
        path = f"{hf_snapshot(spec['repo'])}/ecapa2.pt"
        # The profiling JIT executor re-optimises the graph for every new input length (~20 s each).
        torch._C._jit_set_profiling_executor(False)
        self.m = torch.jit.load(path, map_location=self.dev)
        self.m.eval()
        self.count(self.m)
        with torch.inference_mode():
            self.dim = int(self.m(torch.zeros(1, SR * 2, device=self.dev)).shape[-1])
        self.files = [path]

    def embed(self, pieces):
        torch = self.torch
        out = []
        with torch.inference_mode():
            for p in pieces:
                out.append(self.m(torch.from_numpy(p)[None].to(self.dev)).float().cpu().numpy().reshape(-1))
        return np.stack(out)


class WavLMSV(Torch):
    def __init__(self, spec, device, threads):
        super().__init__(device, threads)
        from transformers import AutoFeatureExtractor, WavLMForXVector
        src = hf_snapshot(spec["repo"])
        self.fe = AutoFeatureExtractor.from_pretrained(src)
        self.m = WavLMForXVector.from_pretrained(src).eval().to(self.dev)
        self.count(self.m)
        self.dim = int(self.m.config.xvector_output_dim)
        self.files = [f"{src}/pytorch_model.bin"]

    def embed(self, pieces):
        torch = self.torch
        out = []
        with torch.inference_mode():
            for p in pieces:  # one at a time: exact lengths, no padding effects
                inp = self.fe(p, sampling_rate=SR, return_tensors="pt")
                inp = {k: v.to(self.dev) for k, v in inp.items()}
                out.append(self.m(**inp).embeddings.float().cpu().numpy()[0])
        return np.stack(out)


class CoreMLCompiled(Backend):
    """Fixed-length compiled Core ML model (third-party ReDimNet2-B6 port, same checkpoint SHA as ours).
    Pieces are <= 6 s (max_chunk_s) and tiled to exactly `fixed` samples, as its model card recommends."""
    def __init__(self, spec, device, threads):
        import coremltools as ct
        cu = {"cpu": ct.ComputeUnit.CPU_ONLY, "mps": ct.ComputeUnit.CPU_AND_GPU,
              "ane": ct.ComputeUnit.CPU_AND_NE}.get(device, ct.ComputeUnit.ALL)
        self.m = ct.models.CompiledMLModel(spec["path"], compute_units=cu)
        self.spec = spec
        self.dim = int(self.m.predict({spec["inp"]: np.zeros((1, spec["fixed"]), np.float32)})[spec["out"]].shape[-1])
        self.files = [spec["path"]]
        self.params = 12_300_000  # model card (not countable from a compiled model)

    def embed(self, pieces):
        n = self.spec["fixed"]
        return np.stack([self.m.predict({self.spec["inp"]: tile(p, n)[None, :n].astype(np.float32)})[self.spec["out"]].reshape(-1)
                         for p in pieces])


BACKENDS = {"coremlc": CoreMLCompiled, "sherpa": Sherpa, "speechbrain": SpeechBrainECAPA, "redimnet": ReDimNet, "ecapa2": ECAPA2, "wavlm": WavLMSV}


def load_backend(name: str, device: str = "cpu", threads: int = 4) -> Backend:
    spec = MODELS[name]
    return BACKENDS[spec["kind"]](spec, device, threads)


def read_wav(path: str) -> np.ndarray:
    x, sr = sf.read(path, dtype="float32", always_2d=True)
    if sr != SR:
        raise SystemExit(f"{path}: expected {SR} Hz, got {sr} (use tools/decode.sh)")
    return x.mean(axis=1) if x.shape[1] > 1 else x[:, 0]


def read_segments(path: str) -> list[tuple[float, float]]:
    with open(path) as f:
        txt = f.read()
    items = [json.loads(l) for l in txt.splitlines() if l.strip()] if path.endswith(".jsonl") else json.loads(txt)
    segs = []
    for it in items:
        if isinstance(it, dict):
            s = it.get("start", it.get("start_s")); e = it.get("end", it.get("end_s"))
        else:
            s, e = it[0], it[1]
        segs.append((float(s), float(e)))
    return segs


def plan(segs, n_samples, min_seg_s, max_chunk_s):
    """-> per segment: (valid, dur, [(a, b) sample ranges])"""
    out = []
    for s, e in segs:
        a = int(round(max(s, 0.0) * SR)); b = int(round(min(e, n_samples / SR) * SR))
        dur = max(0, b - a) / SR
        if not (math.isfinite(s) and math.isfinite(e)) or dur < min_seg_s or dur <= 0:
            out.append((False, dur, []))
            continue
        n = b - a
        w = int(max_chunk_s * SR) if max_chunk_s > 0 else n
        k = max(1, math.ceil(n / w))
        out.append((True, dur, [(a + n * i // k, a + n * (i + 1) // k) for i in range(k)]))
    return out


def run_python(name, audio, segs, args):
    t0 = time.time()
    be = load_backend(name, args.device, args.threads)
    t_load = time.time() - t0
    emb, valid, dur, npc, info = embed_audio(be, name, audio, segs, args)
    info["load_s"] = t_load
    return emb, valid, dur, npc, info


def embed_audio(be, name, audio, segs, args, warmup=True):
    """Embed `segs` of one decoded 16 kHz mono signal with an already-loaded backend (policy in module doc)."""
    spec = MODELS[name]
    t_load = 0.0
    min_len = int(max(args.min_tile_s, HARD_MIN_S[spec["kind"]]) * SR)
    max_chunk = min(args.max_chunk_s, spec.get("max_chunk_s", args.max_chunk_s)) if args.max_chunk_s > 0 else spec.get("max_chunk_s", 0)
    pl = plan(segs, len(audio), args.min_seg_s, max_chunk)
    pieces, owner = [], []
    for i, (ok, _, rng) in enumerate(pl):
        for a, b in rng:
            pieces.append(tile(np.ascontiguousarray(audio[a:b]), min_len)); owner.append(i)
    emb = np.full((len(segs), be.dim), np.nan, np.float32)
    t1 = time.time()
    if pieces:
        if warmup:  # excluded from timing: first call compiles kernels / MPS graphs
            be.embed([pieces[0]])
            if hasattr(be, "sync"): be.sync()
        t1 = time.time(); c1 = time.process_time()
        E = np.zeros((len(segs), be.dim), np.float64); C = np.zeros(len(segs))
        for b in range(0, len(pieces), 64):
            e = be.embed(pieces[b:b + 64])
            for j, row in enumerate(e):
                E[owner[b + j]] += row; C[owner[b + j]] += 1
        if hasattr(be, "sync"): be.sync()
        m = C > 0
        emb[m] = (E[m] / C[m, None]).astype(np.float32)
    t_emb = time.time() - t1
    cpu_emb = time.process_time() - c1 if pieces else 0.0
    valid = np.array([p[0] for p in pl]); dur = np.array([p[1] for p in pl], np.float32)
    npc = np.array([len(p[2]) for p in pl], np.int16)
    info = dict(load_s=t_load, embed_s=t_emb, embed_cpu_s=cpu_emb, params=be.params, files=be.files, dim=be.dim,
                pieces=len(pieces), audio_in_pieces_s=float(sum(len(p) for p in pieces) / SR))
    return emb, valid, dur, npc, info


def peak_rss_mb(children=False):
    import resource
    v = resource.getrusage(resource.RUSAGE_CHILDREN if children else resource.RUSAGE_SELF).ru_maxrss
    return v / 1e6 if IS_MAC else v * 1024 / 1e6  # macOS: bytes, Linux: KiB


def run_fa(name, wav, segs, n_samples, args):
    spec = MODELS[name]
    if not IS_MAC:
        raise SystemExit(f"{name} is a FluidAudio Core ML model: macOS only")
    import tempfile
    pl = plan(segs, n_samples, args.min_seg_s, args.max_chunk_s)
    keep = [i for i, p in enumerate(pl) if p[0]]
    with tempfile.TemporaryDirectory(dir=f"{W}/scratch") as td:
        sj = f"{td}/segs.json"; on = f"{td}/out.npy"
        json.dump([[segs[i][0], segs[i][1]] for i in keep], open(sj, "w"))
        compute = {"cpu": "cpu", "mps": "gpu", "coreml": "all", "ane": "ane"}.get(args.device, "all")
        cmd = [FA_BIN, "--model", spec["fa"], "--wav", wav, "--segments", sj, "--out", on,
               "--models-dir", f"{M}/fluidaudio", "--compute", compute,
               "--max-chunk-s", str(args.max_chunk_s), "--min-tile-s", str(args.min_tile_s)]
        import resource
        ru0 = resource.getrusage(resource.RUSAGE_CHILDREN)
        r = subprocess.run(cmd, capture_output=True, text=True)
        ru1 = resource.getrusage(resource.RUSAGE_CHILDREN)
        if r.returncode != 0:
            raise SystemExit(f"fa-embed failed ({r.returncode}): {r.stderr[-2000:]}")
        info = json.loads(r.stdout.strip().splitlines()[-1])
        sub = np.load(on)
    emb = np.full((len(segs), sub.shape[1]), np.nan, np.float32)
    emb[keep] = sub
    valid = np.zeros(len(segs), bool); valid[keep] = ~np.isnan(sub).any(1)
    dur = np.array([p[1] for p in pl], np.float32)
    npc = np.array([len(p[2]) for p in pl], np.int16)
    info["compute"] = compute
    # whole child process (decode + model load + embedding): an upper bound on embedding CPU time
    info["child_total_cpu_s"] = (ru1.ru_utime + ru1.ru_stime) - (ru0.ru_utime + ru0.ru_stime)
    return emb, valid, dur, npc, info


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--model", required=False, choices=sorted(MODELS))
    ap.add_argument("--wav"); ap.add_argument("--segments"); ap.add_argument("--out")
    ap.add_argument("--device", default="cpu", choices=["cpu", "mps", "cuda", "coreml", "ane"],
                    help="cpu|mps|cuda for PyTorch; cpu|coreml (ORT CoreML EP)|cuda for sherpa; Core ML models (fa-*, *-coreml): "
                         "cpu=cpuOnly, mps=cpuAndGPU, ane=cpuAndNeuralEngine, coreml=all")
    ap.add_argument("--threads", type=int, default=4)
    ap.add_argument("--min-seg-s", type=float, default=0.5)
    ap.add_argument("--max-chunk-s", type=float, default=10.0)
    ap.add_argument("--min-tile-s", type=float, default=0.0)
    ap.add_argument("--list", action="store_true")
    a = ap.parse_args(argv)
    if a.list:
        for k, v in MODELS.items():
            print(k, v["kind"])
        return
    if not (a.model and a.wav and a.segments and a.out):
        ap.error("--model, --wav, --segments, --out are required")
    if IS_MAC and os.path.exists(os.path.expanduser("~/Library/Application Support/VoiceInk Meetings/recording.lock")):
        print("recording.lock present: a live recording is running; retry later", file=sys.stderr)
        sys.exit(75)
    segs = read_segments(a.segments)
    if MODELS[a.model]["kind"] == "fa":
        n = sf.info(a.wav).frames
        emb, valid, dur, npc, info = run_fa(a.model, a.wav, segs, n, a)
    else:
        audio = read_wav(a.wav)
        emb, valid, dur, npc, info = run_python(a.model, audio, segs, a)
    info["peak_rss_mb"] = peak_rss_mb(children=MODELS[a.model]["kind"] == "fa")
    info.update(model=a.model, device=a.device, threads=a.threads, min_seg_s=a.min_seg_s,
                max_chunk_s=a.max_chunk_s, min_tile_s=a.min_tile_s, wav=a.wav, n=len(segs),
                n_valid=int(valid.sum()), speech_s=float(dur[valid].sum()))
    np.savez(a.out, emb=emb, valid=valid, dur=dur, n_pieces=npc, model=a.model, meta=json.dumps(info))
    print(json.dumps(info))


if __name__ == "__main__":
    main()
