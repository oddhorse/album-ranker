# Plan

## Decisions
- Every pick goes in a log = source of truth, persisted to Documents/ranking-session.json. Checkpoints = saved copies of the whole session.
- Binary search over current order picks the next opponent; displayed order = the selected model's fit of the whole log. Ranking may shift as picks accumulate.
- Models (dropdown on the results list): Bradley-Terry (ties ignored), BT with ties = ½ win, Davidson (tie parameter ν fitted, weak prior), Elo (replay, K=32). Strength prior 0.01 games vs an average album.
- Only decisive picks count. "Too similar" and "Too different" = 0 weight, neither narrows the search: set that opponent aside, ask the nearest one (above first). "Too similar" is logged as a tie (close-call flags, Davidson). Re-rank = drop all picks involving the album, place it again.
- Later, maybe: confirm each landing spot against its neighbours above/below (+2 picks), resume search if contradicted.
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
6. [built, untested] App for everyone: source-agnostic `Album` + saved user library; Deezer search view (iTunes Search missed recent releases); search → add → place → list as one flow. Bundled albums.json stays as a dev/demo source.
7. Polish: delete / re-rank album, empty states, one UI pass, decide which dev controls stay for the demo.
8. Later: "rank 3 to start" onboarding, album detail view, share image. Spotify login/import cut (wiki next steps).

## Schedule (molab final, replanned Dec 3)
- Dec 3: milestone 6. Dec 4 class: stable build. Dec 5–6: refine mode. Dec 7: milestone 7 + freeze. Dec 8: README + wiki. Dec 9–10: slides + rehearse. Dec 11: present.
- Default model: Davidson (Dec 4). Plain BT (ties ignored) ranked much worse by feel: albums placed mostly via "Too similar" drift to the middle. Half-win BT ≈ Davidson (2 adjacent swaps in 70) but uses a hand-picked tie weight; Davidson learns it.
