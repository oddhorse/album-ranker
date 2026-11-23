# Plan

## Decisions
- Every pick goes in a log = source of truth, persisted to Documents/ranking-session.json. Checkpoints = saved copies of the whole session.
- Binary search over current order picks the next opponent; displayed order = the selected model's fit of the whole log. Ranking may shift as picks accumulate.
- Models (dropdown on the results list): Bradley-Terry (ties ignored), BT with ties = ½ win, Davidson (tie parameter ν fitted, weak prior), Elo (replay, K=32). Strength prior 0.01 games vs an average album.
- Only decisive picks count. "Too similar" = 0 weight, stops the search and spot-checks the opponent's neighbours above/below. "Too different" = 0 weight, try another opponent in the window.
- Close call = no chain of decisive picks puts the album above ahead of this one. Kept strict on purpose; refine mode resolves them.
- New albums are fed in by weighted random draw: completed album listens × 0.5^(years since last listen).
- Engineering level: sketch. Presentation = "Beli for albums, for everyone", with a lot of time on the backend.
- Test data (all in `listening-history/`): Spotify history → `fetch_albums.py` (Spotify, rate-limited) / `fetch_deezer.py` (no key; picks the edition matching the most played titles) → `detect_listens.py` (offline, rules as flags) → `swift/album-ranker/albums.json`.

## Milestones
1. [done] Binary-search ranking + comparison screen.
2. [done] Pick log + Bradley-Terry + persistence; test-only skip album; add 10 more; checkpoints.
3. [done] Too similar = 0 + spot checks; close-call flags + per-album stats in list; weighted album feed; Deezer fetch.
4. [built, untested] Model picker (BT / BT ½-win ties / Davidson / Elo) + compare-models page.
5. Next: learn the algorithm in depth (separate chat), then refine mode:
   - First pass: re-place albums tied under the old rules (placed without spot checks).
   - Then for each flagged pair, look for an album that sits between them; if none exists, mark the pair as effectively tied.
6. App for everyone: source-agnostic `Album` (iTunes ID) + saved user library; iTunes search view; search → add → place → list as one flow. Bundled albums.json stays as a dev/demo source.
7. Polish: delete / re-rank album, empty states, one UI pass, decide which dev controls stay for the demo.
8. Later: "rank 3 to start" onboarding, album detail view, share image. Spotify login/import cut (wiki next steps).

## Schedule (molab final)
- By Tue Nov 24: teaching chat done, default model picked (plain BT vs Davidson). By Wed Nov 25: milestone 6.
- Nov 26–27 Thanksgiving. Nov 28–29: refine mode. Nov 30–Dec 1: milestone 7.
- Wed Dec 2: feature freeze, clean clone on a real iPhone. Fri Dec 4 class: stable build. Dec 5–10 docs + slides (backend-heavy). Fri Dec 11 present.
