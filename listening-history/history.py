"""Shared loader for Spotify Extended Streaming History exports."""
import glob
import json
import os
import re


def album_key(artist, album):
    return f"{artist}\t{album}"


def norm(s):
    return " ".join(s.lower().split())


_BRACKETS = re.compile(r"\s*[\(\[][^\)\]]*[\)\]]")
_DASH_SUFFIX = re.compile(r"\s+-\s+.*$")


def norm_title(s):
    """Looser title match across services: drops (feat. ...), [Remastered], ' - Remix' etc."""
    t = _DASH_SUFFIX.sub("", _BRACKETS.sub("", s.lower()))
    t = " ".join(re.sub(r"[^\w\s]", "", t).split())
    return t or norm(s)


def load_plays(history_dir):
    """Return music plays (podcasts/audiobooks dropped), sorted by timestamp."""
    paths = sorted(glob.glob(os.path.join(history_dir, "Streaming_History_Audio_*.json")))
    if not paths:
        raise SystemExit(f"No Streaming_History_Audio_*.json files in {history_dir}")
    plays = []
    for p in paths:
        with open(p, encoding="utf-8") as f:
            for r in json.load(f):
                uri = r.get("spotify_track_uri")
                album = r.get("master_metadata_album_album_name")
                if not uri or not album:
                    continue
                plays.append({
                    "ts": r["ts"],
                    "uri": uri,
                    "track": r.get("master_metadata_track_name") or "",
                    "artist": r.get("master_metadata_album_artist_name") or "",
                    "album": album,
                    "ms": r.get("ms_played") or 0,
                    "shuffle": bool(r.get("shuffle")),
                })
    plays.sort(key=lambda r: r["ts"])
    return plays
