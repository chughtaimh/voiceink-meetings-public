#!/usr/bin/env python3
"""Build a voice-print store from meetings the user has already named, strictly before a cutoff time.

  python build_voiceprints.py --config config.json --library <Transcripts dir> --before 2026-12-11T10:34:17 --out <store dir>
                              [--identity-map identity_map.json] [--only-folders a,b]

For each meeting folder created before --before (read-only): FluidAudio diarizes each audio track exactly like the
app (mic and system separately for VoiceInk recordings, the single file otherwise); each diarizer cluster is matched
to the transcript label it overlaps (>= 80 % of its labelled time, >= 3 s); clusters whose label carries a name the
user typed become prototypes of that person (one prototype per meeting x cluster: the mean of the diarizer's own
chunk embeddings). Mic clusters that are mostly simultaneous with system-track speech (loudspeaker echo) are skipped.
Store: <out>/voiceprints.npz (emb [N,256] float32, rho [N,128], speech_s, created_at, meeting, person index) +
<out>/persons.json. Nothing is written anywhere else.
"""
import argparse, json, os, sys, time
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from spktag_common import load_config, Identities, meeting_audio, label_turns, run_fa, clusters_of, map_to_labels


def echo_share(cluster, system_segments):
    if not system_segments:
        return 0.0
    a = np.array(system_segments)
    tot = ov = 0.0
    for s, e in cluster["segments"]:
        tot += e - s
        ov += float(np.clip(np.minimum(e, a[:, 1]) - np.maximum(s, a[:, 0]), 0, None).sum())
    return ov / tot if tot else 0.0


def meeting_prototypes(cfg, folder, ids, emb_kind):
    d, audio = meeting_audio(folder)
    app = d.get("app")
    turns = label_turns(d)
    names = d.get("speakers") or {}
    cl_all = []
    for track, path, off in audio:
        try:
            fa, info = run_fa(cfg, path, cache_key=f"{d.get('id', os.path.basename(folder))}__{track}")
        except Exception as ex:   # e.g. a silent system track (FluidAudio: no speech) or no cached run
            print("skip track", d.get("id"), track, str(ex)[:120], file=sys.stderr)
            continue
        cl_all += clusters_of(fa, track, off, emb_kind)
    sys_segs = [s for c in cl_all if c["track"] == "system" for s in c["segments"]]
    protos = []
    for c in cl_all:
        lab, share, _ = map_to_labels(c, turns, names=names)
        if lab is None:
            continue
        who = ids.user_typed(app, lab, names.get(lab))
        if who is None:
            continue
        if c["track"] == "mic" and echo_share(c, sys_segs) > 0.6:
            continue
        protos.append(dict(person=who, emb=c["emb"], rho=c["rho"], speech_s=c["speech_s"], meeting=d.get("id"),
                           created_at=d.get("created_at"), track=c["track"]))
    return protos


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", required=True); ap.add_argument("--library", required=True)
    ap.add_argument("--before", required=True); ap.add_argument("--out", required=True)
    ap.add_argument("--identity-map", default=None); ap.add_argument("--only-folders", default="")
    ap.add_argument("--exclude-ids", default="", help="meeting ids to skip (e.g. duplicates of the meeting being tagged)")
    a = ap.parse_args()
    cfg = load_config(a.config); ids = Identities(a.identity_map or cfg.get("identity_map"))
    emb_kind = cfg.get("embedding", "m256")
    folders = sorted(os.listdir(a.library))
    if a.only_folders:
        folders = [f for f in folders if f in a.only_folders.split(",")]
    excl = set(x for x in a.exclude_ids.split(",") if x)
    protos, t0 = [], time.time()
    for f in folders:
        p = os.path.join(a.library, f, "transcript.json")
        if not os.path.exists(p):
            continue
        d = json.load(open(p))
        if not d.get("created_at") or d["created_at"] >= a.before or d.get("id") in excl:
            continue
        names = d.get("speakers") or {}
        if not any(ids.user_typed(d.get("app"), k, v) for k, v in names.items()):
            continue
        try:
            protos += meeting_prototypes(cfg, os.path.join(a.library, f), ids, emb_kind)
        except Exception as ex:   # missing audio etc.
            print("skip", f, ex, file=sys.stderr)
    persons = sorted({p["person"] for p in protos})
    os.makedirs(a.out, exist_ok=True)
    np.savez(os.path.join(a.out, "voiceprints.npz"),
             emb=np.array([p["emb"] for p in protos], np.float32).reshape(len(protos), -1),
             rho=np.array([p["rho"] if p["rho"] is not None else np.full(128, np.nan) for p in protos], np.float32).reshape(len(protos), -1),
             speech_s=np.array([p["speech_s"] for p in protos], np.float32),
             person=np.array([persons.index(p["person"]) for p in protos], np.int32),
             meeting=np.array([p["meeting"] or "" for p in protos]), created_at=np.array([p["created_at"] for p in protos]),
             track=np.array([p["track"] for p in protos]))
    json.dump(dict(persons=persons, before=a.before, embedding=emb_kind, n_prototypes=len(protos),
                   built=time.strftime("%Y-%m-%dT%H:%M:%S"), build_s=round(time.time() - t0, 1)),
              open(os.path.join(a.out, "persons.json"), "w"), indent=1)
    print(json.dumps(dict(persons=len(persons), prototypes=len(protos), seconds=round(time.time() - t0, 1))))


if __name__ == "__main__":
    main()
