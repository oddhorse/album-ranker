#!/usr/bin/env python3
"""Stage 2 (offline): detect album listens from history + cached Spotify album data.

No network. Rerun with different rules as often as you like.

A "listen" completes when, since the previous listen of that album, you've played
>= --min-coverage of its distinct tracks. A track counts if played >= --min-ms
(or >= 90% of its length, so short interludes count). Order and shuffle are ignored.
--window-days limits how far apart the counted plays can be (0 = no limit).
"""
import argparse
import collections
import datetime as dt
import json
import os

from history import album_key, load_plays, norm, norm_title

HERE = os.path.dirname(os.path.abspath(__file__))  # defaults resolve from this folder


def parse_ts(ts):
    return dt.datetime.fromisoformat(ts.replace("Z", "+00:00"))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--history", default=os.path.join(HERE, "spotify-streaming-history"))
    ap.add_argument("--cache", default=os.path.join(HERE, ".spotify-cache"))
    ap.add_argument("--out", default=os.path.join(HERE, "listens.json"))
    ap.add_argument("--app-out", default=os.path.join(HERE, "..", "swift", "album-ranker", "albums.json"),
                    help="slim album list bundled into the app ('' to skip)")
    ap.add_argument("--min-coverage", type=float, default=0.5)
    ap.add_argument("--min-ms", type=int, default=30000)
    ap.add_argument("--min-album-tracks", type=int, default=4)
    ap.add_argument("--window-days", type=float, default=0, help="0 = unlimited")
    a = ap.parse_args()

    index = json.load(open(os.path.join(a.cache, "index.json"), encoding="utf-8"))
    index = {k: ([v] if isinstance(v, str) else (v or [])) for k, v in index.items()}
    albums = {}
    for aid in {x for v in index.values() for x in v}:
        path = os.path.join(a.cache, "albums", aid + ".json")
        if not os.path.exists(path):
            continue
        al = json.load(open(path, encoding="utf-8"))
        items = al["tracks"]["items"]
        by_uri, by_name, by_loose = {}, {}, {}
        for i, t in enumerate(items):
            by_uri[t["uri"]] = i
            by_name.setdefault(norm(t["name"]), i)
            by_loose.setdefault(norm_title(t["name"]), i)
        albums[aid] = {"meta": al, "items": items, "by_uri": by_uri, "by_name": by_name, "by_loose": by_loose}

    def match(aid, p):
        al = albums[aid]
        idx = al["by_uri"].get(p["uri"])
        if idx is None:  # relinked IDs, or a Deezer tracklist: fall back to title, then looser title
            idx = al["by_name"].get(norm(p["track"]))
        if idx is None:
            idx = al["by_loose"].get(norm_title(p["track"]))
        return idx

    plays_by_key = collections.defaultdict(list)
    for p in load_plays(a.history):
        k = album_key(p["artist"], p["album"])
        if any(x in albums for x in index.get(k, [])):
            plays_by_key[k].append(p)

    plays_by_album = collections.defaultdict(list)
    unmatched = 0
    for k, plays in plays_by_key.items():
        # several editions share this album name: use the one matching the most plays
        eds = [x for x in index[k] if x in albums]
        aid = max(eds, key=lambda x: (sum(match(x, p) is not None for p in plays), -len(albums[x]["items"])))
        al = albums[aid]
        if len(al["items"]) < a.min_album_tracks:
            continue
        for p in plays:
            idx = match(aid, p)
            if idx is None:
                unmatched += 1
                continue
            dur = al["items"][idx].get("duration_ms") or 0
            if p["ms"] >= a.min_ms or (dur and p["ms"] >= 0.9 * dur):
                plays_by_album[aid].append((parse_ts(p["ts"]), idx, p["shuffle"]))

    window = dt.timedelta(days=a.window_days) if a.window_days else None
    listens, summary = [], []
    for aid, plays in plays_by_album.items():
        plays.sort()  # two album names can resolve to the same edition
        al = albums[aid]
        total = len(al["items"])
        need = a.min_coverage * total
        cycle = []  # plays since the last completed listen
        events = []
        for ts, idx, shuf in plays:
            cycle.append((ts, idx, shuf))
            if window:
                cycle = [c for c in cycle if ts - c[0] <= window]
            heard = {c[1] for c in cycle}
            if len(heard) >= need:
                events.append({
                    "started": cycle[0][0].isoformat(),
                    "completed": ts.isoformat(),
                    "tracks_heard": len(heard),
                    "coverage": round(len(heard) / total, 3),
                    "shuffle_share": round(sum(c[2] for c in cycle) / len(cycle), 3),
                })
                cycle = []
        if not events:
            continue
        m = al["meta"]
        base = {
            "spotify_album_id": aid,
            "upc": (m.get("external_ids") or {}).get("upc"),
            "album": m["name"],
            "artist": ", ".join(x["name"] for x in m["artists"]),
            "album_type": m.get("album_type"),
            "release_date": m.get("release_date"),
            "total_tracks": total,
            "cover_url": (m.get("images") or [{}])[0].get("url"),
        }
        listens += [{**base, **e} for e in events]
        summary.append({**base, "listen_count": len(events),
                        "first_listen": events[0]["completed"], "last_listen": events[-1]["completed"]})

    # Standard and deluxe show up in your history as separate albums. Listens are detected per
    # edition as you played them, then merged into one entry under the most-listened edition.
    groups = collections.defaultdict(list)
    for s in summary:
        groups[album_key(s["artist"].split(", ")[0].lower(), norm_title(s["album"]))].append(s)
    merged = []
    for members in groups.values():
        members.sort(key=lambda s: -s["listen_count"])
        main = dict(members[0])
        if len(members) > 1:
            main["listen_count"] = sum(s["listen_count"] for s in members)
            main["first_listen"] = min(s["first_listen"] for s in members)
            main["last_listen"] = max(s["last_listen"] for s in members)
            main["merged_editions"] = [s["spotify_album_id"] for s in members[1:]]
            for e in listens:
                if e["spotify_album_id"] in main["merged_editions"]:
                    e["merged_into"] = main["spotify_album_id"]
        merged.append(main)
    summary = merged

    listens.sort(key=lambda e: e["completed"])
    summary.sort(key=lambda s: (-s["listen_count"], s["last_listen"]))
    rules = {k: v for k, v in vars(a).items() if k not in ("history", "cache", "out", "app_out")}
    if a.app_out:
        app = [{"id": s["spotify_album_id"], "title": s["album"], "artist": s["artist"],
                "coverURL": s["cover_url"], "listenCount": s["listen_count"], "lastListen": s["last_listen"]}
               for s in summary]
        with open(a.app_out, "w", encoding="utf-8") as f:
            json.dump(app, f, ensure_ascii=False, indent=1)
    with open(a.out, "w", encoding="utf-8") as f:
        json.dump({"rules": rules, "albums": summary, "listens": listens}, f, ensure_ascii=False, indent=1)
    print(f"{len(summary)} albums, {len(listens)} listens -> {a.out}  "
          f"({unmatched} plays didn't match a tracklist)")


if __name__ == "__main__":
    main()
