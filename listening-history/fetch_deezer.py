#!/usr/bin/env python3
"""Fetch album tracklists from Deezer (no API key) for candidate albums the Spotify cache
doesn't cover yet. Writes into the same cache, so detect_listens.py works unchanged.

Edition picking: searches Deezer by artist + album name, fetches the tracklists of the
closest few matches, and keeps the one containing the most tracks you actually played
(fewest tracks wins a tie). Deezer albums get IDs prefixed "dz_".

Usage: python3 fetch_deezer.py [--limit N]
"""
import argparse
import collections
import difflib
import json
import os
import time
import urllib.error
import urllib.parse
import urllib.request

from history import album_key, load_plays, norm_title

HERE = os.path.dirname(os.path.abspath(__file__))  # defaults resolve from this folder

API = "https://api.deezer.com"


def load_json(path, default):
    return json.load(open(path, encoding="utf-8")) if os.path.exists(path) else default


def save_json(path, obj):
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(obj, f, ensure_ascii=False)
    os.replace(tmp, path)


class Deezer:
    def __init__(self, delay):
        self.delay = delay

    def get(self, path, **params):
        url = API + path + ("?" + urllib.parse.urlencode(params) if params else "")
        for attempt in range(8):
            time.sleep(self.delay)
            try:
                with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "album-ranker"}),
                                            timeout=30) as r:
                    data = json.load(r)
            except (urllib.error.URLError, TimeoutError):
                time.sleep(2 ** attempt)
                continue
            err = data.get("error") if isinstance(data, dict) else None
            if not err:
                return data
            if err.get("code") == 4:  # quota: Deezer allows ~50 requests / 5 s
                time.sleep(5)
                continue
            return None  # e.g. 800 "no data"
        raise SystemExit(f"Gave up on {url}")


def similarity(a, b):
    return difflib.SequenceMatcher(None, norm_title(a), norm_title(b)).ratio()


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--history", default=os.path.join(HERE, "spotify-streaming-history"))
    ap.add_argument("--cache", default=os.path.join(HERE, ".spotify-cache"))
    ap.add_argument("--min-candidate", type=int, default=3)
    ap.add_argument("--min-ms", type=int, default=30000)
    ap.add_argument("--editions", type=int, default=3, help="tracklists to compare per album")
    ap.add_argument("--delay", type=float, default=0.12)
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()

    adir = os.path.join(a.cache, "albums")
    os.makedirs(adir, exist_ok=True)
    index_path = os.path.join(a.cache, "index.json")
    index = load_json(index_path, {})
    index = {k: ([v] if isinstance(v, str) else (v or [])) for k, v in index.items()}
    spotify_done = set(load_json(os.path.join(a.cache, "editions_checked.json"), []))
    done_path = os.path.join(a.cache, "deezer_checked.json")
    done = set(load_json(done_path, []))

    uris = collections.defaultdict(set)
    titles = collections.defaultdict(set)
    last_heard = {}
    for p in load_plays(a.history):
        if p["ms"] >= a.min_ms:
            k = album_key(p["artist"], p["album"])
            uris[k].add(p["uri"])
            titles[k].add(norm_title(p["track"]))
            last_heard[k] = p["ts"]
    todo = [k for k, u in uris.items()
            if len(u) >= a.min_candidate and k not in spotify_done and k not in done]
    todo.sort(key=lambda k: last_heard[k], reverse=True)
    print(f"{len(todo)} albums to look up on Deezer")
    if a.limit:
        todo = todo[:a.limit]

    dz = Deezer(a.delay)
    found = 0
    for n, key in enumerate(todo, 1):
        artist, album = key.split("\t")
        q = f'artist:"{artist.replace(chr(34), "")}" album:"{album.replace(chr(34), "")}"'
        results = (dz.get("/search/album", q=q, limit=10) or {}).get("data") or \
                  (dz.get("/search/album", q=f"{artist} {album}", limit=10) or {}).get("data") or []
        scored = []
        for r in results:
            title_sim = similarity(album, r["title"])
            artist_sim = max(similarity(x, r["artist"]["name"]) for x in [artist] + artist.split(", "))
            if title_sim >= 0.5 and artist_sim >= 0.6:
                scored.append((title_sim + artist_sim, r))
        scored.sort(key=lambda x: -x[0])

        best = None  # (matched tracks, -track count, name score, result, tracks)
        for score, r in scored[:a.editions]:
            tracks = (dz.get(f"/album/{r['id']}/tracks", limit=500) or {}).get("data") or []
            matched = len(titles[key] & {norm_title(t["title"]) for t in tracks})
            cand = (matched, -len(tracks), score, r, tracks)
            if matched and (best is None or cand[:3] > best[:3]):
                best = cand

        if best:
            _, _, _, r, tracks = best
            meta = dz.get(f"/album/{r['id']}") or {}
            aid = f"dz_{r['id']}"
            save_json(os.path.join(adir, aid + ".json"), {
                "id": aid,
                "source": "deezer",
                "name": r["title"],
                "artists": [{"name": r["artist"]["name"]}],
                "album_type": r.get("record_type"),
                "release_date": meta.get("release_date"),
                "external_ids": {"upc": meta.get("upc")},
                "images": [{"url": r.get("cover_xl")}],
                "tracks": {"items": [{"uri": f"deezer:track:{t['id']}", "name": t["title"],
                                      "duration_ms": t.get("duration", 0) * 1000} for t in tracks]},
            })
            if aid not in index.setdefault(key, []):
                index[key].append(aid)
            save_json(index_path, index)
            found += 1
        done.add(key)
        save_json(done_path, sorted(done))
        if n % 25 == 0 or n == len(todo):
            print(f"  {n}/{len(todo)} ({found} matched)")
    print("Done.")


if __name__ == "__main__":
    main()
