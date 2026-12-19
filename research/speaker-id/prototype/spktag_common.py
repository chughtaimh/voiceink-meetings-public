"""Shared helpers for the speaker-tag prototype (research only).

Reads a meeting folder (transcript.json + audio) strictly read-only. Audio is decoded with ffmpeg into a scratch
directory and deleted after FluidAudio's offline diarizer (the `fa-diarize` harness, same call as the app) has run.
No names, voice prints or embeddings live in this code folder: everything comes from the config / store paths.
"""
import json, math, os, re, subprocess, tempfile, time
import numpy as np

GENERIC = re.compile(r"^(Speaker [A-Z0-9]+|Speaker X\d+|Room \d+|Unknown|Others|Me|[A-Z])$")


def l2n(x, axis=-1):
    x = np.asarray(x, np.float64)
    return x / np.maximum(np.linalg.norm(x, axis=axis, keepdims=True), 1e-12)


def load_config(path):
    cfg = json.load(open(path))
    for k in ("fa_diarize_bin", "models_dir", "scratch_dir"):
        if k not in cfg:
            raise SystemExit(f"config missing {k}")
    return cfg


class Identities:
    """Display name -> canonical identity. Optional map file: {"names": {display: {"identity": ..., "label_class": ...}}}."""
    def __init__(self, path=None):
        self.map = {}
        if path and os.path.exists(path):
            self.map = json.load(open(path)).get("names", {})

    def user_typed(self, app, key, display):
        """Canonical identity if this label carries a name the user typed, else None."""
        if not display or GENERIC.match(display.strip()):
            return None
        if app == "Meeting Scribe" and not re.fullmatch(r"[A-Z]", key or ""):
            return None          # Meeting Scribe voice-profile auto names use the name as key: not user-confirmed
        e = self.map.get(display)
        if e:
            if e.get("label_class") not in ("user_named", "role_ish"):
                return None
            ident = e.get("identity")
            if not ident or ident.startswith(("COMPOSITE", "NONPERSON")):
                return None
            return ident
        if any(s in display for s in ("/", " + ")):
            return None          # composite labels
        return display.strip()


def meeting_audio(folder):
    """List of (track, audio path, offset_s added to track time to get meeting time) the app would diarize."""
    d = json.load(open(os.path.join(folder, "transcript.json")))
    eng = d.get("engine") or {}
    tr = eng.get("tracks") or {}
    out = []
    if tr.get("mic") or tr.get("system"):
        for t in ("mic", "system"):
            fn = tr.get(t)
            p = os.path.join(folder, fn) if fn else None
            if p and os.path.exists(p):
                out.append((t, p, float(tr.get(f"{t}_offset_s") or 0.0)))
    if not out:
        p = os.path.join(folder, d.get("audio_file") or "")
        if d.get("audio_file") and os.path.exists(p):
            out.append(("mix", p, 0.0))
    return d, out


def label_turns(d):
    """[(start_s, end_s, key)] in meeting time: Meeting Scribe raw diarizer turns, else turns."""
    src = (d.get("raw_turns") or d.get("turns")) if d.get("app") == "Meeting Scribe" else d.get("turns")
    out = []
    for t in src or []:
        try:
            s, e = float(t["start_s"]), float(t["end_s"])
        except (KeyError, TypeError, ValueError):
            continue
        if e > s and t.get("speaker"):
            out.append((s, e, t["speaker"]))
    return out


def run_fa(cfg, audio_path, cache_key=None):
    """FluidAudio offline diarization of one audio file -> dict of arrays. Uses cfg['fa_cache_dir']/<cache_key>.npz
    when present (outputs of the same harness), else decodes to scratch, runs fa-diarize, deletes the WAV."""
    cache = cfg.get("fa_cache_dir")
    if cache and cache_key:
        # an imported single file is diarized as the app's "system" track; caches may name it "mix"
        alts = [cache_key] + ([cache_key.rsplit("__", 1)[0] + "__mix"] if cache_key.endswith("__system") else [])
        for k in alts:
            if os.path.exists(os.path.join(cache, k + ".npz")):
                z = np.load(os.path.join(cache, k + ".npz"))
                return {kk: z[kk] for kk in z.files}, dict(cached=True)
    if cfg.get("cache_only"):
        raise FileNotFoundError(f"no cached diarization for {cache_key} (cache_only)")
    os.makedirs(cfg["scratch_dir"], exist_ok=True)
    fd, wav = tempfile.mkstemp(suffix=".wav", dir=cfg["scratch_dir"]); os.close(fd)
    js = wav[:-4] + ".json"
    try:
        t0 = time.time()
        subprocess.run(["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-i", audio_path, "-map", "0:a:0",
                        "-vn", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", wav], check=True)
        t1 = time.time()
        subprocess.run([cfg["fa_diarize_bin"], "--wav", wav, "--out", js, "--models-dir", cfg["models_dir"], "--expose", "1"],
                       check=True, capture_output=True)
        t2 = time.time()
        r = json.load(open(js))
    finally:
        for p in (wav, js):
            if os.path.exists(p):
                os.remove(p)
    ids = sorted(set(r.get("speakerDatabase", {}).keys()) | {s["speakerId"] for s in r["segments"]}, key=lambda s: (len(s), s))
    ix = {s: i for i, s in enumerate(ids)}
    cent = np.full((len(ids), 256), np.nan, np.float32)
    for s, v in r.get("speakerDatabase", {}).items():
        cent[ix[s]] = v
    ce = r.get("chunkEmbeddings", [])
    out = dict(seg_start=np.array([s["start"] for s in r["segments"]], np.float32),
               seg_end=np.array([s["end"] for s in r["segments"]], np.float32),
               seg_spk=np.array([ix[s["speakerId"]] for s in r["segments"]], np.int16), spk_ids=np.array(ids), centroid256=cent,
               ce_spk=np.array([ix.get(c["speakerId"], -1) for c in ce], np.int16),
               ce_emb256=np.array([c["embedding256"] for c in ce], np.float32).reshape(len(ce), -1),
               ce_rho128=np.array([c["rho128"] for c in ce], np.float32).reshape(len(ce), -1))
    return out, dict(cached=False, decode_s=t1 - t0, diarize_s=t2 - t1, audio_s=r.get("audio_s"))


def clusters_of(fa, track, offset_s, emb_kind="m256"):
    """FA clusters of one track with their inline voice vector and segments in meeting time."""
    out = []
    for k, sid in enumerate(fa["spk_ids"]):
        m = fa["seg_spk"] == k
        seg = [(float(s) + offset_s, float(e) + offset_s) for s, e in zip(fa["seg_start"][m], fa["seg_end"][m])]
        ce = fa["ce_spk"] == k
        e256 = fa["ce_emb256"][ce]
        cent = fa["centroid256"][k]
        if emb_kind == "m256" and len(e256):
            v = l2n(l2n(e256).mean(0))
        elif np.all(np.isfinite(cent)):
            v = l2n(cent)
        elif len(e256):
            v = l2n(l2n(e256).mean(0))
        else:
            continue
        out.append(dict(track=track, fa_speaker=str(sid), segments=seg, speech_s=float(sum(e - s for s, e in seg)), emb=v,
                        rho=fa["ce_rho128"][ce].mean(0) if ce.sum() else None))
    return out


def map_to_labels(cluster, turns, purity=0.8, min_overlap_s=3.0, names=None):
    """Overlap (s) of a cluster's segments with each transcript label. Labels showing the same name (e.g. a person
    the diarizer split, or the same person on the mic and system tracks) are pooled before the purity test.
    Returns (label key with the most overlap inside the winning name, share, overlaps by key)."""
    if not turns:
        return None, 0.0, {}
    a = np.array([[t[0], t[1]] for t in turns]); keys = [t[2] for t in turns]
    ov = {}
    for s, e in cluster["segments"]:
        o = np.clip(np.minimum(e, a[:, 1]) - np.maximum(s, a[:, 0]), 0, None)
        for i in np.nonzero(o > 0)[0]:
            ov[keys[i]] = ov.get(keys[i], 0.0) + float(o[i])
    tot = sum(ov.values())
    if tot < min_overlap_s:
        return None, 0.0, ov
    grp = {}
    for k, v in ov.items():
        g = (names or {}).get(k) or k
        grp[g] = grp.get(g, 0.0) + v
    g, v = max(grp.items(), key=lambda kv: kv[1])
    if v / tot < purity:
        return None, v / tot, ov
    k = max((kk for kk in ov if ((names or {}).get(kk) or kk) == g), key=lambda kk: ov[kk])
    return k, v / tot, ov


def cp_upper_error(n_ok, n):
    """One-sided 95 % upper bound on the error rate given n_ok correct of n (Clopper-Pearson)."""
    from scipy.stats import beta
    k = n - n_ok
    return 1.0 if n == 0 else float(beta.ppf(0.95, k + 1, n - k))
