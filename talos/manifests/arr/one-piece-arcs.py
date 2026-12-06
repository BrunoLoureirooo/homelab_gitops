#!/usr/bin/env python3
"""One Piece arcs: keep One Piece on TMDB's arc seasons end to end (CronJob one-piece-arcs, see one-piece-arcs.yaml).

Why: Jellyseerr and Jellyfin number One Piece by TMDB arcs (Season 2 = episodes 62-77), Sonarr by TVDB (Season 2 =
episodes 9-30). Every request and every import goes wrong without a translation. Each run:

  1. move    Sonarr's One Piece folder to SOURCE_DIR (outside every Jellyfin library), once.
  2. arcs    read TMDB's seasons through Jellyseerr; turn them into absolute-episode ranges, checked against
             Sonarr's air dates (a season whose first air date disagrees is skipped, never guessed).
  3. monitor add-only: Sonarr monitors every episode of the requested arcs and searches the newly monitored
             ones that have no file. It never unmonitors anything and never touches the download queue, so arcs
             grabbed by hand outside Jellyseerr are left alone.
  4. view    hardlinks every episode file (and its subtitle sidecars) into VIEW_DIR/Season NN/ by TMDB arc,
             and removes stale links. Hardlinks: no extra space; Sonarr's files are never touched.

Fail-safe: any API error stops the run before step 3/4 changes anything. With no request found, monitoring
is left as it is. The cleanup in VIEW_DIR only removes files whose name this script generates. DRY_RUN=1 only prints.
"""
import datetime
import json
import os
import re
import sys
import urllib.parse
import urllib.request

ENV = os.environ
SONARR, SONARR_KEY = ENV["SONARR_URL"].rstrip("/"), ENV["SONARR__AUTH__APIKEY"]
SEERR, SEERR_KEY = ENV["SEERR_URL"].rstrip("/"), ENV["SEERR_API_KEY"]
TVDB_ID, TMDB_ID = int(ENV.get("TVDB_ID", "81797")), int(ENV.get("TMDB_ID", "37854"))
TITLE = ENV.get("SERIES_TITLE", "One Piece")
SOURCE_DIR = os.path.normpath(ENV["SOURCE_DIR"])
VIEW_DIR = os.path.normpath(ENV["VIEW_DIR"])
DRY = ENV.get("DRY_RUN") == "1"
SUB_EXT = {".srt", ".ass", ".ssa", ".vtt", ".sub", ".idx", ".sup"}
VIDEO_EXT = {".mkv", ".mp4", ".avi", ".m4v", ".ts", ".webm"}
# Requests Jellyseerr acted on: 2 approved, 4 failed (sending to Sonarr failed, the intent stands), 5 completed.
REQUEST_STATUSES = {2, 4, 5}


def log(*a):
    print(*a, flush=True)


def call(base, key, header, method, path, body=None, query=None):
    url = base + path + ("?" + urllib.parse.urlencode(query) if query else "")
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers={header: key, "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=120) as r:
        raw = r.read()
    return json.loads(raw) if raw else None


def sonarr(method, path, body=None, **q):
    return call(SONARR, SONARR_KEY, "X-Api-Key", method, "/api/v3" + path, body, q or None)


def seerr(path, **q):
    return call(SEERR, SEERR_KEY, "X-Api-Key", "GET", "/api/v1" + path, None, q or None)


def change(what, fn):
    if DRY:
        log("DRY-RUN would", what)
    else:
        log(what)
        fn()


def day(s):
    return datetime.date.fromisoformat(s[:10]) if s else None


def tmdb_arcs(episodes_by_abs):
    """[(season, first_abs, last_abs)] for TMDB seasons whose start lines up with Sonarr's air dates."""
    show = seerr(f"/tv/{TMDB_ID}")
    arcs, start = [], 1
    for s in sorted(show["seasons"], key=lambda s: s["seasonNumber"]):
        n, count = s["seasonNumber"], s.get("episodeCount") or 0
        if n == 0 or count == 0:
            continue
        first, last = start, start + count - 1
        start = last + 1
        ep = episodes_by_abs.get(first)
        if ep is None:
            log(f"arc S{n:02d}: Sonarr has no absolute episode {first} yet; skipped")
            continue
        detail = seerr(f"/tv/{TMDB_ID}/season/{n}")
        tmdb_first = next((e for e in detail.get("episodes", []) if e.get("episodeNumber") == 1), None)
        a, b = day((tmdb_first or {}).get("airDate")), day(ep.get("airDate"))
        if a and b and abs((a - b).days) > 3:
            log(f"arc S{n:02d}: TMDB starts {a}, Sonarr episode {first} aired {b}; numbering disagrees, skipped")
            continue
        arcs.append((n, first, last))
    return arcs


def arc_of(arcs, absolute):
    for n, first, last in arcs:
        if first <= absolute <= last:
            return n, absolute - first + 1
    return None


def requested_seasons():
    seasons, skip = set(), 0
    while True:
        page = seerr("/request", take=100, skip=skip, filter="all", sort="added")
        for r in page.get("results", []):
            if (r.get("media") or {}).get("tmdbId") == TMDB_ID and r.get("status") in REQUEST_STATUSES:
                seasons.update(s["seasonNumber"] for s in r.get("seasons", []))
        skip += 100
        if skip >= page.get("pageInfo", {}).get("results", 0):
            return seasons


def main():
    for a, b in ((SOURCE_DIR, VIEW_DIR), (VIEW_DIR, SOURCE_DIR)):
        if a == b or a.startswith(b + os.sep):
            sys.exit(f"SOURCE_DIR and VIEW_DIR must not contain each other: {SOURCE_DIR} {VIEW_DIR}")

    series = next((s for s in sonarr("GET", "/series") if s.get("tvdbId") == TVDB_ID), None)
    if series is None:
        sys.exit(f"Sonarr has no series with TVDB id {TVDB_ID}")
    sid = series["id"]

    # 1. move -------------------------------------------------------------------------------------------
    if os.path.normpath(series["path"]) != SOURCE_DIR:
        series["path"] = SOURCE_DIR
        change(f"move Sonarr's {TITLE} folder to {SOURCE_DIR}; the next run builds the view",
               lambda: sonarr("PUT", f"/series/{sid}", series, moveFiles="true"))
        return

    # 2. arcs -------------------------------------------------------------------------------------------
    episodes = [e for e in sonarr("GET", "/episode", seriesId=sid)
                if e.get("seasonNumber", 0) > 0 and e.get("absoluteEpisodeNumber")]
    by_abs = {e["absoluteEpisodeNumber"]: e for e in episodes}
    arcs = tmdb_arcs(by_abs)
    log("arcs:", " ".join(f"S{n:02d}={f}-{l}" for n, f, l in arcs))

    # 3. monitor ----------------------------------------------------------------------------------------
    wanted_seasons = requested_seasons()
    wanted = {a for n, f, l in arcs if n in wanted_seasons for a in range(f, l + 1)}
    log("requested arcs:", sorted(wanted_seasons) or "none")
    if wanted_seasons:
        on = [e for e in episodes if not e["monitored"] and (e["absoluteEpisodeNumber"] in wanted)]
        if on:
            ids = [e["id"] for e in on]
            change(f"monitor {len(on)} episodes ({min(e['absoluteEpisodeNumber'] for e in on)}-"
                   f"{max(e['absoluteEpisodeNumber'] for e in on)})",
                   lambda: sonarr("PUT", "/episode/monitor", {"episodeIds": ids, "monitored": True}))
            missing = [e["id"] for e in on if not e["hasFile"]]
            if missing:
                change(f"search {len(missing)} newly monitored episodes",
                       lambda: sonarr("POST", "/command", {"name": "EpisodeSearch", "episodeIds": missing}))
    else:
        log("no One Piece request in Jellyseerr; monitoring left as it is")

    # 4. view -------------------------------------------------------------------------------------------
    files = sonarr("GET", "/episodefile", seriesId=sid)
    eps_of = {}
    for e in episodes:
        if e.get("episodeFileId"):
            eps_of.setdefault(e["episodeFileId"], []).append(e["absoluteEpisodeNumber"])
    planned = {}
    for f in files:
        src = f["path"]
        if not os.path.normpath(src).startswith(SOURCE_DIR + os.sep):
            log(f"skip {src}: not under {SOURCE_DIR} (move still running?)")
            return
        absolutes = sorted(eps_of.get(f["id"], []))
        places = [arc_of(arcs, a) for a in absolutes]
        if not absolutes or None in places or len({p[0] for p in places}) != 1:
            log(f"skip {os.path.basename(src)}: episodes {absolutes} are not inside one known arc")
            continue
        season, first = places[0]
        name = f"{TITLE} - S{season:02d}E{first:02d}" + (f"-E{places[-1][1]:02d}" if len(places) > 1 else "")
        stem, ext = os.path.splitext(src)
        planned[os.path.join(VIEW_DIR, f"Season {season:02d}", name + ext)] = src
        folder, base = os.path.split(stem)
        for side in (os.listdir(folder) if os.path.isdir(folder) else []):
            if side.startswith(base + ".") and os.path.splitext(side)[1].lower() in SUB_EXT:
                planned[os.path.join(VIEW_DIR, f"Season {season:02d}", name + side[len(base):])] = os.path.join(folder, side)
    log(f"view: {len(planned)} files planned from {len(files)} episode files")
    if not planned:
        log("nothing planned; the view is left as it is")
        return

    made = 0
    for dst, src in sorted(planned.items()):
        if os.path.exists(dst) and os.path.samefile(dst, src):
            continue
        made += 1

        def link(dst=dst, src=src):
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            if os.path.lexists(dst):
                os.unlink(dst)
            os.link(src, dst)
        change(f"link {os.path.relpath(dst, VIEW_DIR)}", link)
    log(f"view: {made} links created or replaced")

    ours = re.compile(re.escape(TITLE) + r" - S\d{2}E\d{2,4}(?:-E\d{2,4})?[.]")
    removed = 0
    for season_dir in (sorted(os.listdir(VIEW_DIR)) if os.path.isdir(VIEW_DIR) else []):
        path = os.path.join(VIEW_DIR, season_dir)
        if not (season_dir.startswith("Season ") and os.path.isdir(path)):
            continue
        for name in os.listdir(path):
            full = os.path.join(path, name)
            ext = os.path.splitext(name)[1].lower()
            if full not in planned and ours.match(name) and ext in SUB_EXT | VIDEO_EXT:
                removed += 1
                change(f"remove stale {season_dir}/{name}", lambda full=full: os.unlink(full))
        if not DRY and not os.listdir(path):
            os.rmdir(path)
    log(f"view: {removed} stale files removed")


if __name__ == "__main__":
    main()
