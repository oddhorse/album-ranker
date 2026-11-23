#!/usr/bin/env python3
"""Stage 1 (network): fetch Spotify album data for candidate albums in the history.

Fetches deliberately wide (any album with >= --min-candidate distinct tracks
heard) so detection rules can be changed later without refetching.
Everything is cached in --cache; rerunning resumes and only fetches what's missing.

Usage:
  SPOTIFY_CLIENT_ID=... [SPOTIFY_CLIENT_SECRET=...] python3 fetch_albums.py
"""
import argparse
import base64
import collections
import hashlib
import http.server
import json
import os
import secrets
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import webbrowser

from history import album_key, load_plays, norm

HERE = os.path.dirname(os.path.abspath(__file__))  # defaults resolve from this folder

API = "https://api.spotify.com/v1"
TOKEN_URL = "https://accounts.spotify.com/api/token"
AUTH_URL = "https://accounts.spotify.com/authorize"
REDIRECT = "http://127.0.0.1:8888/callback"


def post_form(url, data, headers=None):
    req = urllib.request.Request(url, data=urllib.parse.urlencode(data).encode(),
                                 headers={"Content-Type": "application/x-www-form-urlencoded", **(headers or {})})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)


class Auth:
    """Client credentials if a secret is set; falls back to a one-time user login (PKCE)."""

    def __init__(self, client_id, secret, token_path):
        self.cid, self.secret, self.path = client_id, secret, token_path
        self.mode = "cc" if secret else "user"
        self.tok, self.exp, self.refresh = None, 0, None
        if os.path.exists(token_path):
            saved = json.load(open(token_path))
            self.refresh = saved.get("refresh_token")
            if saved.get("mode") == "user":
                self.mode = "user"

    def can_fallback(self):
        return self.mode == "cc"

    def use_user_login(self):
        print("App-only auth was refused; switching to one-time login with your account.")
        self.mode, self.tok, self.exp = "user", None, 0

    def invalidate(self):
        self.tok, self.exp = None, 0

    def token(self):
        if self.tok and time.time() < self.exp - 60:
            return self.tok
        if self.mode == "cc":
            basic = base64.b64encode(f"{self.cid}:{self.secret}".encode()).decode()
            r = post_form(TOKEN_URL, {"grant_type": "client_credentials"}, {"Authorization": f"Basic {basic}"})
        elif self.refresh:
            try:
                r = post_form(TOKEN_URL, {"grant_type": "refresh_token", "refresh_token": self.refresh, "client_id": self.cid})
            except urllib.error.HTTPError:
                self.refresh = None
                return self.token()
        else:
            r = self._login()
        self.tok, self.exp = r["access_token"], time.time() + r.get("expires_in", 3600)
        if self.mode == "user":
            self.refresh = r.get("refresh_token", self.refresh)
            with open(self.path, "w") as f:
                json.dump({"mode": "user", "refresh_token": self.refresh}, f)
        return self.tok

    def _login(self):
        verifier = secrets.token_urlsafe(64)
        challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
        state = secrets.token_urlsafe(16)
        url = AUTH_URL + "?" + urllib.parse.urlencode({
            "client_id": self.cid, "response_type": "code", "redirect_uri": REDIRECT,
            "code_challenge_method": "S256", "code_challenge": challenge, "state": state})
        got = {}

        class H(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
                got.update({k: v[0] for k, v in q.items()})
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b"Done - you can close this tab.")

            def log_message(self, *a):
                pass

        srv = http.server.HTTPServer(("127.0.0.1", 8888), H)
        print(f"Opening browser to log in. If it doesn't open, visit:\n{url}")
        webbrowser.open(url)
        while "code" not in got and "error" not in got:
            srv.handle_request()
        srv.server_close()
        if got.get("state") != state or "code" not in got:
            raise SystemExit(f"Login failed: {got}")
        return post_form(TOKEN_URL, {"grant_type": "authorization_code", "code": got["code"],
                                     "redirect_uri": REDIRECT, "client_id": self.cid, "code_verifier": verifier})


class Client:
    def __init__(self, auth, delay):
        self.auth, self.delay = auth, delay

    def get(self, path):
        url = path if path.startswith("http") else API + path
        for attempt in range(8):
            time.sleep(self.delay)
            req = urllib.request.Request(url, headers={"Authorization": f"Bearer {self.auth.token()}"})
            try:
                with urllib.request.urlopen(req, timeout=30) as r:
                    return json.load(r)
            except urllib.error.HTTPError as e:
                if e.code == 429:
                    wait = int(e.headers.get("Retry-After") or 5) + 1
                    if wait > 900:
                        raise SystemExit(f"Rate limited for {wait}s (quota). Progress is cached; rerun later.")
                    print(f"  rate limited, waiting {wait}s")
                    time.sleep(wait)
                elif e.code == 401:
                    self.auth.invalidate()
                elif e.code == 403 and self.auth.can_fallback():
                    self.auth.use_user_login()
                elif e.code == 404:
                    return None
                elif e.code >= 500:
                    time.sleep(2 ** attempt)
                else:
                    raise SystemExit(f"HTTP {e.code} on {url}: {e.read()[:300]!r}")
            except urllib.error.URLError:
                time.sleep(2 ** attempt)
        raise SystemExit(f"Gave up on {url}")


def load_json(path, default):
    return json.load(open(path, encoding="utf-8")) if os.path.exists(path) else default


def save_json(path, obj):
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(obj, f, ensure_ascii=False)
    os.replace(tmp, path)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--history", default=os.path.join(HERE, "spotify-streaming-history"))
    ap.add_argument("--cache", default=os.path.join(HERE, ".spotify-cache"))
    ap.add_argument("--min-candidate", type=int, default=3,
                    help="fetch albums with at least this many distinct tracks heard (default 3)")
    ap.add_argument("--min-ms", type=int, default=30000, help="a play counts toward candidacy at this length")
    ap.add_argument("--delay", type=float, default=0.3, help="seconds between requests")
    ap.add_argument("--min-unmatched", type=int, default=3,
                    help="look for another edition when this many plays match no fetched edition")
    ap.add_argument("--max-editions", type=int, default=3)
    ap.add_argument("--limit", type=int, default=0, help="stop after N albums (for a test run)")
    a = ap.parse_args()

    cid = os.environ.get("SPOTIFY_CLIENT_ID") or sys.exit("Set SPOTIFY_CLIENT_ID")
    adir = os.path.join(a.cache, "albums")
    os.makedirs(adir, exist_ok=True)
    index_path = os.path.join(a.cache, "index.json")
    index = load_json(index_path, {})  # album key -> list of spotify album ids (editions); [] if not found
    index = {k: ([v] if isinstance(v, str) else (v or [])) for k, v in index.items()}  # old format
    done_path = os.path.join(a.cache, "editions_checked.json")
    checked = set(load_json(done_path, []))

    tracks = collections.defaultdict(collections.Counter)
    names, last_heard = {}, {}
    for p in load_plays(a.history):
        if p["ms"] >= a.min_ms:
            k = album_key(p["artist"], p["album"])
            tracks[k][p["uri"]] += 1
            names[p["uri"]] = norm(p["track"])
            last_heard[k] = p["ts"]
    candidates = [k for k, c in tracks.items() if len(c) >= a.min_candidate]
    candidates.sort(key=lambda k: last_heard[k], reverse=True)  # most recently played first
    todo = [k for k in candidates if k not in checked]
    print(f"{len(candidates)} candidate albums, {len(todo)} left to process")
    if a.limit:
        todo = todo[:a.limit]

    client = Client(Auth(cid, os.environ.get("SPOTIFY_CLIENT_SECRET"), os.path.join(a.cache, "token.json")), a.delay)

    def album_for_track(uri):
        t = client.get("/tracks/" + uri.split(":")[-1])
        return t["album"]["id"] if t else None

    def ensure_album(aid):
        path = os.path.join(adir, aid + ".json")
        if os.path.exists(path):
            return load_json(path, None)
        album = client.get("/albums/" + aid)
        if not album:
            return None
        items, nxt = album["tracks"]["items"], album["tracks"].get("next")
        while nxt:  # albums with > 50 tracks
            page = client.get(nxt)
            if not page:
                break
            items += page["items"]
            nxt = page.get("next")
        album["tracks"]["items"] = items
        save_json(path, album)
        return album

    for i, key in enumerate(todo, 1):
        eds = index.setdefault(key, [])
        if not eds:
            aid = album_for_track(tracks[key].most_common(1)[0][0])
            if aid:
                eds.append(aid)
        # Same album name can be several Spotify editions (standard/deluxe/extended).
        # Pull in another edition while plays remain that no known edition contains.
        tried = set()
        while eds:
            known_uris, known_names = set(), set()
            for aid in eds:
                al = ensure_album(aid)
                for t in (al or {}).get("tracks", {}).get("items", []):
                    known_uris.add(t["uri"])
                    known_names.add(norm(t["name"]))
            missing = [(n, u) for u, n in tracks[key].items()
                       if u not in known_uris and names[u] not in known_names and u not in tried]
            if sum(n for n, _ in missing) < a.min_unmatched or len(eds) >= a.max_editions:
                break
            uri = max(missing)[1]
            tried.add(uri)
            aid = album_for_track(uri)
            if aid and aid not in eds:
                eds.append(aid)
        save_json(index_path, index)
        checked.add(key)
        save_json(done_path, sorted(checked))
        if i % 25 == 0 or i == len(todo):
            print(f"  {i}/{len(todo)}")
    print("Done.")


if __name__ == "__main__":
    main()
