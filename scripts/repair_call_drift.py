#!/usr/bin/env python3
"""Repairs recorded meetings whose call track lost audio while recording.

Before the capture filled lost audio with silence (TrackClock, 2026-12-14),
a skipped I/O cycle under heavy load dropped a chunk of the call track. Every
loss moved the rest of the call earlier against the mic, so the mix played the
other side twice: the call, then (up to 2.5 s later) its echo off the speakers
through the mic.

For each meeting folder with mic.caf + system.caf:
  1. measure: where the call's echo sits inside the mic track over the whole
     meeting (GCC-PHAT, 20 s windows every 5 s). The delay is flat (~43 ms on
     MacBook speakers) and jumps at each loss; each jump is located to ~0.25 s.
  2. plan: silence to insert into the call track at each jump (and at the
     start when the first delay is implausibly long), plus mic duck spans
     (call speech + echo delay, minus the user's own kept speech).
  3. render: `VoiceInkMeetings --render-repair` writes audio.m4a (and
     audio.opus when the meeting has one) with the app's own mix code.
  4. verify: delay map after repair flat at the target; no late copy left in
     the new mix; length matches the mic track (the wall clock).
  5. apply (only with --apply, only if verified): back up audio files and
     transcripts (APFS clones + manifest with SHA-256 and duration), swap the
     new audio in, and move call-side transcript times by the same inserts.

Never writes mic.caf or system.caf. Needs numpy + scipy and ffmpeg/ffprobe.

  repair_call_drift.py --bin <VoiceInkMeetings> --work <scratch> [--apply --backup <dir>] <meeting folder>...
"""
import argparse, datetime, hashlib, json, os, re, shutil, subprocess, sys
import numpy as np

SR = 16000
REF_DELAY = 0.043      # speaker -> mic delay on MacBook speakers (measured: 41.5-44 ms)
TOL = 0.008            # same plateau when within 8 ms
MIN_STEP = 0.010       # smaller jumps are left alone


def ffdecode(path):
    raw = subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-i", path, "-ac", "1", "-ar", str(SR), "-f", "f32le", "-"],
                         capture_output=True, check=True).stdout
    return np.frombuffer(raw, dtype=np.float32).astype(np.float64)


def ffduration(path):
    out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path],
                         capture_output=True, text=True, check=True).stdout
    return float(out.strip())


def place(x, offset):
    return np.concatenate([np.zeros(int(round(offset * SR))), x])


def phat(a, b, maxlag):
    n = len(a) + len(b)
    nfft = 1 << (n - 1).bit_length()
    X = np.fft.rfft(a, nfft) * np.conj(np.fft.rfft(b, nfft))
    X /= np.abs(X) + 1e-9
    r = np.fft.irfft(X, nfft)
    return np.concatenate([r[-maxlag:], r[: maxlag + 1]])


def delay_map(M, S, win=20.0, hop=5.0, maxlag=4.0):
    """[(window centre s, delay s, strength)] of S's content inside M."""
    W, H, L = int(win * SR), int(hop * SR), int(maxlag * SR)
    n = min(len(M), len(S))
    out = []
    for t0 in range(0, max(1, n - W), H):
        a, b = M[t0:t0 + W], S[t0:t0 + W]
        if np.sqrt(np.mean(b ** 2)) < 1e-3 or np.sqrt(np.mean(a ** 2)) < 1e-4:
            continue
        r = phat(a, b, L)
        k = int(np.argmax(r))
        out.append(((t0 + W / 2) / SR, (k - L) / SR, float(r[k] / (np.median(np.abs(r)) + 1e-12))))
    return out


def plateaus(points, min_strength=40):
    pts = [p for p in points if p[2] >= min_strength]
    groups = []
    for t, d, s in pts:
        if groups and abs(d - np.median([q[1] for q in groups[-1]])) <= TOL:
            groups[-1].append((t, d, s))
        else:
            groups.append([(t, d, s)])
    # Single stray windows are noise unless very strong.
    groups = [g for g in groups if len(g) >= 2 or g[0][2] >= 150]
    merged = []
    for g in groups:
        if merged and abs(np.median([q[1] for q in g]) - np.median([q[1] for q in merged[-1]])) <= TOL:
            merged[-1] += g
        else:
            merged.append(list(g))
    return [(g[0][0], g[-1][0], float(np.median([q[1] for q in g])), len(g)) for g in merged]


def isotonic(y):
    """Nondecreasing least-squares fit (pool adjacent violators): call audio
    can only go missing, never come back."""
    vals, wts, cnt = [], [], []
    for v in y:
        vals.append(float(v)); wts.append(1.0); cnt.append(1)
        while len(vals) > 1 and vals[-2] > vals[-1]:
            w = wts[-2] + wts[-1]
            v2 = (vals[-2] * wts[-2] + vals[-1] * wts[-1]) / w
            c = cnt[-2] + cnt[-1]
            vals[-2:], wts[-2:], cnt[-2:] = [v2], [w], [c]
    out = []
    for v, c in zip(vals, cnt):
        out += [v] * c
    return np.maximum(np.array(out), 0.0)


def whiten(x):
    return np.diff(x, prepend=0.0)


def corr_at(Mw, Sw, t, n, lag):
    best = 0.0
    a0 = t + int(round(lag * SR))
    b = Sw[t:t + n]
    nb = np.linalg.norm(b) + 1e-12
    for dl in range(-16, 17, 4):
        a = Mw[a0 + dl:a0 + dl + n]
        if a0 + dl < 0 or len(a) < n:
            continue
        best = max(best, float(np.dot(a, b) / (np.linalg.norm(a) * nb + 1e-12)))
    return best


def locate(Mw, Sw, lo, hi, d1, d2):
    """Where in [lo, hi] (S timeline, s) the delay switches from d1 to d2."""
    n, step = int(2.0 * SR), int(0.25 * SR)
    ts = list(range(int(lo * SR), int(hi * SR) - n, step))
    if not ts:
        return (lo + hi) / 2
    diff = np.array([corr_at(Mw, Sw, t, n, d2) - corr_at(Mw, Sw, t, n, d1) for t in ts])
    # boundary c: windows before favour d1, windows after favour d2
    best, bi = -1e9, 0
    for c in range(len(ts) + 1):
        score = -diff[:c].sum() + diff[c:].sum()
        if score > best:
            best, bi = score, c
    if bi == 0:
        return ts[0] / SR
    if bi == len(ts):
        return (ts[-1] + n) / SR
    return (ts[bi - 1] + n / 2 + ts[bi] + n / 2) / 2 / SR + 0.0


def insert_zeros(x, inserts):
    """inserts: [(at s, seconds)] in x's own time."""
    parts, cur = [], 0
    for at, sec in sorted(inserts):
        i = min(len(x), max(cur, int(round(at * SR))))
        parts += [x[cur:i], np.zeros(int(round(sec * SR)))]
        cur = i
    parts.append(x[cur:])
    return np.concatenate(parts)


def shift_fn(inserts, offset):
    """Maps an old meeting-timeline time on a track to the repaired one."""
    ins = sorted((offset + at, sec) for at, sec in inserts)
    def f(t):
        return t + sum(sec for at, sec in ins if at <= t + 1e-6)
    return f


def mix_spans(duck, keep, pad_before=0.15, pad_after=0.3, merge_gap=0.6):
    """Same rule as Mix.spans in the app."""
    merged = []
    for s, e in sorted(duck):
        a, b = max(0.0, s - pad_before), e + pad_after
        if merged and a - merged[-1][1] <= merge_gap:
            merged[-1][1] = max(merged[-1][1], b)
        else:
            merged.append([a, b])
    keeps = sorted((s - 0.05, e + 0.05) for s, e in keep)
    out = []
    for a, b in merged:
        cur = a
        for ka, kb in keeps:
            if kb > cur and ka < b:
                if ka > cur:
                    out.append([cur, ka])
                cur = max(cur, kb)
        if b > cur:
            out.append([cur, b])
    return [[round(a, 3), round(b, 3)] for a, b in out if b - a >= 0.1]


def label_sides(words, S_old):
    """'call' or 'mic' per transcript label: is the call track sounding during its words?"""
    frame = int(0.05 * SR)
    rms = np.sqrt(np.convolve(S_old ** 2, np.ones(frame) / frame, mode="same")[::frame // 2] + 1e-20)
    loud = 20 * np.log10(rms) > -45
    hit, tot = {}, {}
    for w in words:
        lab, a, b = w[3], int(w[1] * SR / (frame // 2)), int(w[2] * SR / (frame // 2))
        seg = loud[a:max(a + 1, b)]
        hit[lab] = hit.get(lab, 0) + int(seg.sum())
        tot[lab] = tot.get(lab, 0) + len(seg)
    return {lab: ("call" if hit[lab] / max(1, tot[lab]) > 0.5 else "mic") for lab in tot}


def echo_report(mix, S, delays, win=30.0, hop=120.0):
    """Late copy check: PHAT strength at lags 0.1-3 s (a second copy of the
    call), second-highest window, so one isolated window (another device in the
    room replaying the call, say) doesn't decide it; and median echo level vs
    the direct call at each window's delay."""
    W, L = int(win * SR), int(3.0 * SR)
    late, lvl = [], []
    for t0 in range(0, min(len(mix), len(S)) - W, int(hop * SR)):
        a, b = mix[t0:t0 + W], S[t0:t0 + W]
        if np.sqrt(np.mean(b ** 2)) < 1e-3:
            continue
        r = phat(a, b, L)
        bg = np.median(np.abs(r)) + 1e-12
        lags = np.arange(-L, L + 1) / SR
        sel = (lags >= 0.1)
        late.append(float(r[sel].max() / bg))
        d = delays(t0 / SR + win / 2)
        k = L + int(round(d * SR))
        e = r[max(0, k - 3):k + 4].max()
        direct = r[L - 3:L + 4].max()
        lvl.append(20 * np.log10(max(e, 1e-6) / max(direct, 1e-6)))
    return (sorted(late)[-2] if len(late) > 1 else 0.0, float(np.median(lvl)) if lvl else float("nan"))


def echo_level(Mic, S, delay, gain=None, win=60.0, hop=120.0):
    """How loud the call's echo is in the mic part of the mix, in dB against
    the call itself (coherent power at the echo delay), median over windows."""
    from scipy.signal import csd, welch
    W = int(win * SR)
    out = []
    for t0 in range(0, min(len(Mic), len(S)) - W - SR, int(hop * SR)):
        b = S[t0:t0 + W]
        if np.sqrt(np.mean(b ** 2)) < 1e-3:
            continue
        k = int(round(delay(t0 / SR + win / 2) * SR))
        a = Mic[t0 + k:t0 + k + W] * (gain[t0 + k:t0 + k + W] if gain is not None else 1)
        if len(a) < W:
            continue
        _, Pss = welch(b, SR, nperseg=4096)
        _, Pms = csd(b, a, SR, nperseg=4096)
        out.append(10 * np.log10(np.sum(np.abs(Pms) ** 2 / (Pss + 1e-20)) / np.sum(Pss) + 1e-12))
    return float(np.median(out)) if out else float("nan")


def gain_env(n, spans, g=0.1778):
    env = np.ones(n)
    for a, b in spans:
        env[int(a * SR):int(b * SR)] = g
    return env


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def render_json(v, ind=0):
    """transcript.json in the app's layout: indent 1, scalar arrays on one line."""
    pad, pad1 = " " * ind, " " * (ind + 1)
    if isinstance(v, dict):
        if not v:
            return "{}"
        return "{\n" + ",\n".join(f"{pad1}{json.dumps(k, ensure_ascii=False)}: {render_json(x, ind + 1)}" for k, x in v.items()) + f"\n{pad}}}"
    if isinstance(v, list):
        if not v:
            return "[]"
        if all(not isinstance(x, (dict, list)) for x in v):
            return "[" + ", ".join(render_json(x) for x in v) + "]"
        return "[\n" + ",\n".join(pad1 + render_json(x, ind + 1) for x in v) + f"\n{pad}]"
    return json.dumps(v, ensure_ascii=False)


def fmt_ts(t):
    t = int(max(0, t))
    h, m, s = t // 3600, (t % 3600) // 60, t % 60
    return f"{h}:{m:02d}:{s:02d}" if h else f"{m}:{s:02d}"


def repair(folder, args):
    name = os.path.basename(folder.rstrip("/"))
    log = lambda *a: print(f"[{name[:40]}]", *a, flush=True)
    tj = json.load(open(os.path.join(folder, "transcript.json")))
    tr = (tj.get("engine") or {}).get("tracks") or {}
    mo, so = float(tr.get("mic_offset_s") or 0), float(tr.get("system_offset_s") or 0)
    mic_p, sys_p = os.path.join(folder, "mic.caf"), os.path.join(folder, "system.caf")
    if not (os.path.exists(mic_p) and os.path.exists(sys_p)):
        log("skip: no separate tracks"); return None
    if (tj.get("engine") or {}).get("drift_repair"):
        log("skip: already repaired"); return None
    m, s = ffdecode(mic_p), ffdecode(sys_p)
    if np.sqrt(np.mean(s ** 2)) < 1e-3:
        log("skip: call track silent"); return None
    M, S = place(m, mo), place(s, so)
    pts = delay_map(M, S)                       # 20 s windows: the overview
    fine = [p for p in delay_map(M, S, win=8.0, hop=2.0) if p[2] >= 30 and 0.01 <= p[1] <= 3.5]
    if len(fine) < 10:
        log("skip: no echo of the call on the mic (headphones?)"); return None
    pl = plateaus(pts)
    log("delay:", ", ".join(f"{a/60:.1f}-{b/60:.1f} min {d*1000:+.0f} ms" for a, b, d, n in pl))
    d0 = np.array([p[1] for p in fine])
    start_delay = float(np.median(d0[:5]))
    low = float(np.min([np.median(d0[max(0, i - 3):i + 4]) for i in range(len(d0))]))
    # The real speaker-to-mic delay: the meeting's lowest steady delay when it
    # is plausible for speakers, else MacBook speakers' 43 ms.
    target = low if 0.02 < low < 0.15 else REF_DELAY
    sys_ins, mic_ins = [], []

    def to_original(at, inserts):
        """A time in the repaired track -> the same point in the original track."""
        orig = at
        for a0, s0 in sorted(inserts):
            if a0 <= orig:
                orig -= s0
        return max(0.0, orig)

    for npass in range(4):
        cs, cm = insert_zeros(s, sys_ins), insert_zeros(m, mic_ins)
        S2, M2 = place(cs, so), place(cm, mo)
        pts2 = [p for p in delay_map(M2, S2, win=8.0, hop=2.0) if p[2] >= 30 and -1.0 <= p[1] <= 3.5]
        if len(pts2) < 5:
            break
        t = np.array([p[0] for p in pts2]); d = np.array([p[1] for p in pts2])
        loc = np.array([np.median(d[max(0, i - 7):i + 8]) for i in range(len(d))])
        good = np.abs(d - loc) <= 0.006            # stray readings out
        t, d = t[good], d[good]
        y = np.array([np.median(d[max(0, i - 2):i + 3]) for i in range(len(d))]) - target
        steps = []                                 # (index of first window after, delay before, change)
        cur = 0.0
        if abs(y[0]) >= 0.004:
            steps.append((None, target, float(y[0])))   # off from the very start
            cur = float(y[0])
        for k in range(1, len(y)):
            dlt = float(y[k]) - cur
            if abs(dlt) < 0.004 or (k + 1 < len(y) and abs(float(y[k + 1]) - float(y[k])) >= 0.004):
                continue
            steps.append((k, target + cur, dlt))
            cur += dlt
        if not steps:
            break
        Mw, Sw = whiten(M2), whiten(S2)
        new_s, new_m = [], []
        for k, d1, dlt in steps:
            T = 0.0 if k is None else locate(Mw, Sw, max(0.0, t[k - 1] - 4), t[k] + 4, d1, d1 + dlt)
            if dlt > 0:
                new_s.append((to_original(max(0.0, T - so), sys_ins), dlt))        # the call lost audio
            else:
                at = 0.0 if k is None else T + d1 - mo
                new_m.append((to_original(max(0.0, at), mic_ins), -dlt))           # the mic lost audio
        sys_ins = sorted(sys_ins + new_s)
        mic_ins = sorted(mic_ins + new_m)
        log(f"pass {npass + 1}: call +{sum(b for _, b in new_s)*1000:.0f} ms in {len(new_s)}, "
            f"mic +{sum(b for _, b in new_m)*1000:.0f} ms in {len(new_m)}")
    cum = sum(b for _, b in sys_ins)
    big = [(a + so, b) for a, b in sys_ins if b >= 0.05]
    log(f"{len(sys_ins)} losses in the call track, {cum:.3f} s in all; over 50 ms: "
        + ", ".join(f"{a/60:.1f}m {b*1000:.0f}ms" for a, b in big))
    # Verify the plan on the raw tracks.
    S2, M2 = place(insert_zeros(s, sys_ins), so), place(insert_zeros(m, mic_ins), mo)
    after = [p for p in delay_map(M2, S2) if p[2] >= 40]
    off = [p for p in after if abs(p[1] - target) > 0.012]
    log(f"after repair: {len(after) - len(off)}/{len(after)} confident windows at {target*1000:.0f} ms ±12 ms"
        + (f"; off: " + ", ".join(f"{t/60:.1f}m {d*1000:+.0f}ms" for t, d, _ in off[:6]) if off else ""))

    # Duck spans from the transcript: call-side words (moved by the inserts)
    # plus the echo delay, minus the user's own (kept) mic words.
    words = tj.get("words") or []
    sides = label_sides(words, S)
    fs, fm = shift_fn(sys_ins, so), shift_fn(mic_ins, mo)
    duck = [(fs(w[1]) + target, fs(w[2]) + target) for w in words if sides.get(w[3]) == "call"]
    keep = [(fm(w[1]), fm(w[2])) for w in words if sides.get(w[3]) == "mic"]
    spans = mix_spans(duck, keep)
    log(f"labels: {sides}; duck {len(spans)} spans, {sum(b - a for a, b in spans)/60:.1f} min")

    quality = None
    try:
        q = subprocess.run(["defaults", "read", args.bundle_id, "audioQuality"], capture_output=True, text=True)
        quality = q.stdout.strip() or None
    except Exception:
        pass
    plan = {"mic_offset": mo, "system_offset": so, "mic_inserts": [[round(a, 4), round(b, 4)] for a, b in mic_ins],
            "system_inserts": [[round(a, 4), round(b, 4)] for a, b in sys_ins], "duck": spans, "quality": quality or "standard"}
    work = os.path.join(args.work, name)
    os.makedirs(work, exist_ok=True)
    plan_p = os.path.join(work, "plan.json")
    json.dump(plan, open(plan_p, "w"), indent=1)
    has_opus = os.path.exists(os.path.join(folder, "audio.opus"))
    out = os.path.join(work, "out")
    shutil.rmtree(out, ignore_errors=True)
    cmd = [args.bin, "--render-repair", folder, plan_p, out] + (["--opus"] if has_opus else [])
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        log("render failed:", r.stderr.strip()); return None
    new_m4a = os.path.join(out, "audio.m4a")

    # Verify the rendered file.
    old_mix, new_mix = ffdecode(os.path.join(folder, "audio.m4a")), ffdecode(new_m4a)
    d_old = lambda t, p=pts: min(p, key=lambda q: abs(q[0] - t))[1] if p else 0
    late_old, _ = echo_report(old_mix, S, d_old)
    late_new, _ = echo_report(new_mix, S2, lambda t: target)
    lvl_old = echo_level(M, S, d_old)
    lvl_new = echo_level(M2, S2, lambda t: target, gain_env(len(M2), spans))
    clock = mo + len(m) / SR + sum(b for _, b in mic_ins)
    dur_new, dur_old = ffduration(new_m4a), ffduration(os.path.join(folder, "audio.m4a"))
    created = datetime.datetime.fromisoformat(tj["created_at"])
    stopped = datetime.datetime.fromtimestamp(os.path.getmtime(mic_p))
    wall = (stopped - created).total_seconds()
    res = {
        "meeting": name, "loss_s": round(sum(b for _, b in sys_ins), 3), "losses": len(sys_ins), "mic_losses": len(mic_ins),
        "delay_before_ms": [round(start_delay * 1000), round(max(p[1] for p in fine) * 1000)],
        "delay_after_ok": f"{len(after) - len(off)}/{len(after)} at {round(target*1000)} ms",
        "late_copy_before": round(late_old), "late_copy_after": round(late_new),
        "echo_level_db_before": round(lvl_old, 1), "echo_level_db_after": round(lvl_new, 1),
        "duration_before": round(dur_old, 2), "duration_after": round(dur_new, 2), "mic_clock": round(clock, 2),
        "wall_clock": round(wall, 1), "opus": has_opus,
    }
    mic_end = mo + len(m) / SR + sum(b for _, b in mic_ins)
    res["call_end_vs_mic_end_before"] = round(so + len(s) / SR - (mo + len(m) / SR), 3)
    res["call_end_vs_mic_end_after"] = round(so + len(s) / SR + sum(b for _, b in sys_ins) - mic_end, 3)
    ok = (len(after) > 0 and len(off) <= max(1, len(after) // 20) and late_new < 40
          and abs(res["call_end_vs_mic_end_after"]) < 0.15 and abs(dur_new - max(clock, mic_end)) < 0.3)
    # The files' dates give the wall clock only when they are the recording's
    # stop time (not when the tracks were rebuilt or copied later).
    if abs(wall - (mo + len(m) / SR)) < 5:
        ok = ok and abs(dur_new - wall) < 2.5
    else:
        res["wall_clock"] = None
    if has_opus:
        res["opus_duration_after"] = round(ffduration(os.path.join(out, "audio.opus")), 2)
        ok = ok and abs(res["opus_duration_after"] - dur_new) < 0.15
    res["verified"] = ok
    log(json.dumps(res))
    if not (ok and args.apply):
        return res

    # Back up, then swap in.
    bdir = os.path.join(args.backup, name)
    os.makedirs(bdir, exist_ok=True)
    manifest = {"meeting": folder, "date": datetime.datetime.now().isoformat(timespec="seconds"), "files": []}
    for fn in ["audio.m4a", "audio.opus", "transcript.json", "transcript.md"]:
        src = os.path.join(folder, fn)
        if not os.path.exists(src):
            continue
        dst = os.path.join(bdir, fn)
        if not os.path.exists(dst):
            subprocess.run(["cp", "-c", "-p", src, dst], check=True)
        entry = {"file": fn, "sha256": sha256(dst), "bytes": os.path.getsize(dst)}
        if fn.startswith("audio."):
            entry["duration_s"] = round(ffduration(dst), 3)
        if sha256(src) != entry["sha256"]:
            raise SystemExit(f"backup of {src} doesn't match")
        manifest["files"].append(entry)
    json.dump({"manifest": manifest, "plan": plan, "result": res}, open(os.path.join(bdir, "manifest.json"), "w"), indent=1)

    for fn in (["audio.m4a"] + (["audio.opus"] if has_opus else [])):
        tmp = os.path.join(folder, f".{fn}.repair")
        shutil.copyfile(os.path.join(out, fn), tmp)
        os.replace(tmp, os.path.join(folder, fn))

    # Transcript: call-side times move with the call track.
    def mv(t, lab):
        return round((fs if sides.get(lab) == "call" else fm)(t), 3)
    for w in words:
        w[1], w[2] = mv(w[1], w[3]), mv(w[2], w[3])
    for key in ("turns", "raw_turns"):
        for t in tj.get(key) or []:
            t["start_s"], t["end_s"] = mv(t["start_s"], t["speaker"]), mv(t["end_s"], t["speaker"])
    tj["duration_s"] = round(max(tj.get("duration_s") or 0, dur_new), 3)
    tj.setdefault("engine", {})["drift_repair"] = {
        "date": datetime.date.today().isoformat(), "call_audio_restored_s": res["loss_s"], "losses": len(sys_ins),
        "mic_inserts": len(mic_ins), "echo_delay_ms": round(target * 1000), "mic_ducked_spans": len(spans),
        "backup": bdir}
    tmp = os.path.join(folder, ".transcript.json.repair")
    open(tmp, "w").write(render_json(tj) + "\n")
    json.load(open(tmp))
    os.replace(tmp, os.path.join(folder, "transcript.json"))

    md_p = os.path.join(folder, "transcript.md")
    if os.path.exists(md_p):
        md = open(md_p).read()
        pat = re.compile(r"^(\*\*[^*\n]+\*\* \[)([0-9:]+)(\]: )", re.M)
        turns = tj.get("turns") or []
        found = pat.findall(md)
        if len(found) == len(turns):
            it = iter(turns)
            md = pat.sub(lambda mt: mt.group(1) + fmt_ts(next(it)["start_s"]) + mt.group(3), md)
            open(md_p + ".repair", "w").write(md)
            os.replace(md_p + ".repair", md_p)
        else:
            log(f"transcript.md left as is ({len(found)} turn lines vs {len(turns)} turns)")
    log("applied; backup in", bdir)
    res["applied"] = True
    return res


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("folders", nargs="+")
    ap.add_argument("--bin", required=True)
    ap.add_argument("--work", required=True)
    ap.add_argument("--apply", action="store_true")
    ap.add_argument("--backup")
    ap.add_argument("--bundle-id", default="com.local.VoiceInkMeetings")
    ap.add_argument("--results")
    args = ap.parse_args()
    if args.apply and not args.backup:
        ap.error("--apply needs --backup")
    lock = os.path.expanduser("~/Library/Application Support/VoiceInk Meetings/recording.lock")
    results = []
    for f in args.folders:
        if args.apply and os.path.exists(lock):
            print("recording in progress; stopping"); break
        try:
            r = repair(f, args)
        except Exception as e:
            print(f"[{os.path.basename(f)}] error: {e}", flush=True); r = None
        if r:
            results.append(r)
    if args.results:
        json.dump(results, open(args.results, "w"), indent=1)


if __name__ == "__main__":
    main()
