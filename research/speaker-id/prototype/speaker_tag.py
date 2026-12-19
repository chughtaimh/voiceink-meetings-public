#!/usr/bin/env python3
"""Propose speaker names for one meeting from stored voice prints (research prototype; never writes the meeting).

  python speaker_tag.py --config config.json --meeting "<library>/<meeting folder>" --store <store dir> --out-dir <reports dir>

Path: INLINE. Uses FluidAudio's own diarizer output for the meeting (per-cluster mean of the diarizer's chunk
embeddings, or its speakerDatabase centroid), i.e. no second embedding model. Each cluster is scored against every
enrolled person (cosine to the person's centroid of prototypes). Decision:
  auto     score >= tau AND margin over the 2nd-best person >= delta AND cluster speech >= min_speech_s
  suggest  not auto, score >= suggest_tau (user confirms)
  none     otherwise
At most one cluster per person per meeting gets 'auto' (highest score wins). The calibrated probability comes from a
logistic fit (score, margin) on earlier meetings only (config 'calibration').
Writes <out-dir>/<meeting id>.json and .md. Reads the meeting folder read-only.
"""
import argparse, json, math, os, sys, time
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from spktag_common import load_config, Identities, meeting_audio, label_turns, run_fa, clusters_of, map_to_labels, l2n


def load_store(path):
    z = np.load(os.path.join(path, "voiceprints.npz"))
    meta = json.load(open(os.path.join(path, "persons.json")))
    persons = meta["persons"]
    prints = {}
    for i, p in enumerate(persons):
        m = z["person"] == i
        if m.sum():
            prints[p] = dict(centroid=l2n(l2n(z["emb"][m]).mean(0)), n=int(m.sum()), speech_s=float(z["speech_s"][m].sum()))
    return prints, meta


def calibrated(cfg, s, margin):
    c = cfg.get("calibration")
    if not c:
        return None
    x = (np.array([s, min(margin, c.get("margin_cap", 1e9))]) - np.array(c["mu"])) / np.array(c["sd"])
    z = c["w"][0] + float(np.dot(c["w"][1:], x))
    return 1 / (1 + math.exp(-z))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", required=True); ap.add_argument("--meeting", required=True)
    ap.add_argument("--store", required=True); ap.add_argument("--out-dir", required=True)
    ap.add_argument("--identity-map", default=None)
    a = ap.parse_args()
    out_abs, mtg_abs = os.path.realpath(a.out_dir), os.path.realpath(a.meeting)
    lib_abs = os.path.dirname(mtg_abs)
    if os.path.commonpath([out_abs, lib_abs]) == lib_abs:
        sys.exit("refusing to write reports inside the meeting library: " + a.out_dir)
    cfg = load_config(a.config); ids = Identities(a.identity_map or cfg.get("identity_map"))
    th = cfg["thresholds"]
    prints, smeta = load_store(a.store)
    d, audio = meeting_audio(a.meeting)
    if smeta["before"] > d["created_at"]:
        raise SystemExit("store was built from meetings after this one: refuse (would leak the future)")
    turns = label_turns(d); names = d.get("speakers") or {}
    t0 = time.time(); clusters = []; fa_info = []
    for track, path, off in audio:
        try:
            fa, info = run_fa(cfg, path, cache_key=f"{d.get('id')}__{track}")
        except Exception as ex:   # silent track (no speech) or no cached run: nothing to tag on it
            fa_info.append(dict(track=track, skipped=str(ex)[:200])); continue
        info["track"] = track; fa_info.append(info)
        clusters += clusters_of(fa, track, off, cfg.get("embedding", "m256"))
    t_fa = time.time() - t0
    t1 = time.perf_counter()
    P = sorted(prints); C = np.stack([prints[p]["centroid"] for p in P]) if P else np.zeros((0, 256))
    rows = []
    for c in clusters:
        s = C @ c["emb"] if len(P) else np.array([])
        order = np.argsort(-s)
        best = P[order[0]] if len(P) else None
        s1 = float(s[order[0]]) if len(P) else -1.0
        s2 = float(s[order[1]]) if len(P) > 1 else -1.0
        margin = s1 - s2
        if best and s1 >= th["tau"] and margin >= th["delta"] and c["speech_s"] >= th["min_speech_s"]:
            decision = "auto"
        elif best and s1 >= th["suggest_tau"]:
            decision = "suggest"
        else:
            decision = "none"
        lab, share, _ = map_to_labels(c, turns, names=names)
        rows.append(dict(track=c["track"], fa_cluster=c["fa_speaker"], speech_s=round(c["speech_s"], 1), label=lab,
                         label_name=names.get(lab) if lab else None,
                         user_identity=ids.user_typed(d.get("app"), lab, names.get(lab)) if lab else None, label_share=round(share, 2),
                         best=best, score=round(s1, 4), second=P[order[1]] if len(P) > 1 else None, second_score=round(s2, 4),
                         margin=round(margin, 4), p_correct=(round(calibrated(cfg, s1, margin), 4) if best else None), decision=decision))
    # one auto tag per person per meeting: keep the highest score
    for p in {r["best"] for r in rows if r["decision"] == "auto"}:
        rs = sorted([r for r in rows if r["decision"] == "auto" and r["best"] == p], key=lambda r: -r["score"])
        for r in rs[1:]:
            r["decision"] = "suggest"; r["note"] = "second cluster for the same person (diarizer split?)"
    t_match = time.perf_counter() - t1
    out = dict(meeting_id=d.get("id"), title=d.get("title"), created_at=d.get("created_at"), app=d.get("app"),
               store_before=smeta["before"], enrolled=len(P), thresholds=th, fa=fa_info,
               timing_s=dict(diarize_or_cache=round(t_fa, 3), match=round(t_match, 6)), clusters=rows)
    os.makedirs(a.out_dir, exist_ok=True)
    base = os.path.join(a.out_dir, str(d.get("id")))
    json.dump(out, open(base + ".json", "w"), indent=1)
    L = [f"# Speaker tags: {d.get('created_at','')[:16]} ({d.get('app')})", "",
         f"Voice prints: {len(P)} people, built from meetings before {smeta['before']}. Rule: auto if score >= {th['tau']:.3f}, "
         f"margin >= {th['delta']:.3f}, speech >= {th['min_speech_s']} s; suggest if score >= {th['suggest_tau']:.3f}.",
         f"Matching time: {t_match*1000:.2f} ms for {len(rows)} clusters.", "",
         "| Track | Cluster | Speech s | Transcript label (user's name) | Proposed | Decision | Score | Margin | P(correct) | 2nd best |",
         "|---|---|---|---|---|---|---|---|---|---|"]
    for r in sorted(rows, key=lambda r: (r["track"], -r["speech_s"])):
        lab = f"{r['label']} ({r['label_name']})" if r["label"] else "(no clear label)"
        L.append(f"| {r['track']} | {r['fa_cluster']} | {r['speech_s']} | {lab} | {r['best'] or ''} | **{r['decision']}** | {r['score']} | "
                 f"{r['margin']} | {r['p_correct'] if r['p_correct'] is not None else ''} | {r['second'] or ''} ({r['second_score']}) |")
    open(base + ".md", "w").write("\n".join(L) + "\n")
    print(json.dumps(dict(meeting=d.get("id"), clusters=len(rows), auto=sum(r["decision"] == "auto" for r in rows),
                          suggest=sum(r["decision"] == "suggest" for r in rows), match_ms=round(t_match * 1000, 3))))


if __name__ == "__main__":
    main()
