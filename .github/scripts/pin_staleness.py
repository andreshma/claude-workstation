#!/usr/bin/env python3
"""pin_staleness.py — reports the kit's pins that have fallen more than 90 days behind upstream (D-07, WS-SEC-016).

Pins read from the kit checkout:
  files/home/.local/lib/ws-tools.lock            github:<owner>/<repo> rows (release tag) and pypi:<pkg> rows
  files/home/.config/tmux-claude/plugins.lock    TPM and the tmux plugins (commit on the default branch)
  files/home/.local/lib/ws-py/*/requirements.in  the hash-pinned Python tools (the top-level pkg==X.Y.Z lines)
  .github/workflows/*.yml                        the *_VERSION env pins whose upstream is known (KNOWN_ENV)

A pin is stale when upstream has a newer final release (drafts, GitHub prereleases and PEP 440 pre/dev releases are
ignored) and the pinned release is more than --days (default 90) older than that newest one; for a commit pin, when
the default branch has moved and its head is more than --days newer than the pinned commit. Network or API errors are
reported as warnings and never fail the run: the script answers "what is stale", not "is upstream reachable".

Usage:
  pin_staleness.py [--kit DIR] [--days N] [--summary FILE] [--issue FILE] [--fixtures FILE]
    --summary FILE   append the markdown report to FILE (GITHUB_STEP_SUMMARY)
    --issue FILE     write the issue body to FILE when at least one pin is stale (nothing is written otherwise)
    --fixtures FILE  a JSON object {url: response}: answers instead of the network (tests); a missing url, or a
                     response {"__error__": "..."}, is a network error
GITHUB_TOKEN, when set, authenticates the GitHub API calls. Exit 0 unless the arguments are wrong.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import re
import sys
import urllib.error
import urllib.request
from pathlib import Path

GH_API = "https://api.github.com"
PYPI = "https://pypi.org/pypi"
# CI env pins whose upstream is known: <NAME>_VERSION → (kind, upstream, tag prefix). CI's Python tools (bandit) are
# read from .github/requirements/<tool>/requirements.in instead (ADR 0041).
KNOWN_ENV = {
    "ZIZMOR": ("github", "zizmorcore/zizmor", "v"),
    "GITLEAKS": ("github", "gitleaks/gitleaks", "v"),
}
FINAL = re.compile(
    r"^v?\d+(\.\d+)*$"
)  # a final release: no rc, beta, dev or post suffix


class Fetcher:
    """GET JSON from the network, or from a fixtures map (tests)."""

    def __init__(self, fixtures: dict | None, token: str | None):
        self.fixtures, self.token = fixtures, token

    def get(self, url: str):
        if self.fixtures is not None:
            if url not in self.fixtures:
                raise OSError(f"no fixture for {url}")
            body = self.fixtures[url]
            if isinstance(body, dict) and "__error__" in body:
                raise OSError(body["__error__"])
            return body
        headers = {"Accept": "application/json", "User-Agent": "pin-staleness"}
        if self.token and url.startswith(GH_API):
            headers["Authorization"] = f"Bearer {self.token}"
        req = urllib.request.Request(url, headers=headers)
        with urllib.request.urlopen(req, timeout=20) as r:  # nosec B310 — fixed https hosts above
            return json.load(r)


def when(s: str) -> dt.datetime:
    return dt.datetime.fromisoformat(s)


def collect(kit: Path) -> list[dict]:
    """Every pin the kit carries that has an upstream to compare with."""
    pins: list[dict] = []
    lock = kit / "files/home/.local/lib/ws-tools.lock"
    if lock.is_file():
        for line in lock.read_text(encoding="utf-8").splitlines():
            f = line.split()
            if not f or f[0].startswith("#") or len(f) < 3:
                continue
            if f[2].startswith("github:"):
                pins.append(
                    {
                        "name": f[0],
                        "kind": "github",
                        "up": f[2][7:],
                        "pin": f[1],
                        "where": "ws-tools.lock",
                    }
                )
            elif f[2].startswith("pypi:"):
                pins.append(
                    {
                        "name": f[0],
                        "kind": "pypi",
                        "up": f[2][5:],
                        "pin": f[1],
                        "where": "ws-tools.lock",
                    }
                )
    plugins = kit / "files/home/.config/tmux-claude/plugins.lock"
    if plugins.is_file():
        for line in plugins.read_text(encoding="utf-8").splitlines():
            f = line.split()
            m = (
                re.match(r"https://github\.com/([^/]+/[^/]+?)(\.git)?/?$", f[1])
                if len(f) >= 3
                else None
            )
            if f and not f[0].startswith("#") and m:
                pins.append(
                    {
                        "name": f[0],
                        "kind": "commit",
                        "up": m.group(1),
                        "pin": f[2],
                        "where": "plugins.lock",
                    }
                )
    reqs = [
        *kit.glob("files/home/.local/lib/ws-py/*/requirements.in"),
        *kit.glob(".github/requirements/*/requirements.in"),
    ]
    for req in sorted(reqs):
        for line in req.read_text(encoding="utf-8").splitlines():
            m = re.match(
                r"^\s*([A-Za-z0-9][A-Za-z0-9._-]*)(\[[^\]]*\])?\s*==\s*([^\s;#]+)", line
            )
            if m:
                pins.append(
                    {
                        "name": m.group(1),
                        "kind": "pypi",
                        "up": m.group(1),
                        "pin": m.group(3),
                        "where": f"{req.parent.parent.name}/{req.parent.name}",
                    }
                )
    for wf in sorted(kit.glob(".github/workflows/*.yml")):
        for m in re.finditer(
            r"^\s+([A-Z][A-Z0-9]*)_VERSION:\s*\"?([0-9][^\s\"]*)\"?\s*(#.*)?$",
            wf.read_text(encoding="utf-8"),
            re.MULTILINE,
        ):
            if m.group(1) in KNOWN_ENV:
                kind, up, prefix = KNOWN_ENV[m.group(1)]
                pins.append(
                    {
                        "name": m.group(1).lower(),
                        "kind": kind,
                        "up": up,
                        "pin": prefix + m.group(2),
                        "where": wf.name,
                    }
                )
    # The same pin named in two places (a Python tool's lock row and its requirements.in) is checked once.
    seen: set[tuple[str, str, str]] = set()
    unique = []
    for p in pins:
        key = (p["kind"], p["up"].lower(), p["pin"])
        if key not in seen:
            seen.add(key)
            unique.append(p)
    return unique


def github_release(f: Fetcher, p: dict) -> tuple[str, dt.datetime, dt.datetime]:
    """Newest final release tag, its date and the pinned release's date."""
    rels = f.get(f"{GH_API}/repos/{p['up']}/releases?per_page=100")
    final = [
        r
        for r in rels
        if not r.get("draft")
        and not r.get("prerelease")
        and r.get("published_at")
        and FINAL.match(r["tag_name"].split("/")[-1])
    ]
    if not final:
        raise ValueError("no final release upstream")
    newest = max(final, key=lambda r: when(r["published_at"]))
    alt = {p["pin"], p["pin"].lstrip("v"), "v" + p["pin"].lstrip("v")}
    mine = next(
        (r for r in rels if r["tag_name"] in alt and r.get("published_at")), None
    )
    if mine is None:  # older than the 100 newest: ask for it by tag
        mine = f.get(f"{GH_API}/repos/{p['up']}/releases/tags/{p['pin']}")
    return newest["tag_name"], when(newest["published_at"]), when(mine["published_at"])


def pypi_release(f: Fetcher, p: dict) -> tuple[str, dt.datetime, dt.datetime]:
    data = f.get(f"{PYPI}/{p['up']}/json")

    def first(files: list) -> dt.datetime | None:
        t = [
            when(x.get("upload_time_iso_8601") or x["upload_time"] + "Z")
            for x in files
            if not x.get("yanked")
        ]
        return min(t) if t else None

    rels = {v: first(files) for v, files in data.get("releases", {}).items()}
    final = {v: t for v, t in rels.items() if t and FINAL.match(v)}
    if not final:
        raise ValueError("no final release on PyPI")
    newest = max(final, key=lambda v: final[v])
    if not rels.get(p["pin"]):
        raise ValueError(f"the pinned {p['pin']} is not on PyPI (or yanked)")
    return newest, final[newest], rels[p["pin"]]


def github_commit(f: Fetcher, p: dict) -> tuple[str, dt.datetime, dt.datetime]:
    branch = f.get(f"{GH_API}/repos/{p['up']}")["default_branch"]
    head = f.get(f"{GH_API}/repos/{p['up']}/commits/{branch}")
    mine = (
        head
        if head["sha"] == p["pin"]
        else f.get(f"{GH_API}/repos/{p['up']}/commits/{p['pin']}")
    )
    return (
        head["sha"][:12],
        when(head["commit"]["committer"]["date"]),
        when(mine["commit"]["committer"]["date"]),
    )


def check(
    f: Fetcher, pins: list[dict], days: int
) -> tuple[list[dict], list[dict], list[str]]:
    stale, current, warnings = [], [], []
    how = {"github": github_release, "pypi": pypi_release, "commit": github_commit}
    for p in pins:
        try:
            newest, newest_at, pin_at = how[p["kind"]](f, p)
        except (OSError, urllib.error.URLError, ValueError, KeyError, TypeError) as e:
            warnings.append(
                f"{p['name']} ({p['up']}): {type(e).__name__}: {str(e)[:120]}"
            )
            continue
        lag = (newest_at - pin_at).days
        moved = newest not in (p["pin"], p["pin"][:12]) and newest.lstrip("v") != p[
            "pin"
        ].lstrip("v")
        row = dict(p, newest=newest, lag=lag)
        (stale if moved and lag > days else current).append(row)
    return stale, current, warnings


def report(
    stale: list[dict], current: list[dict], warnings: list[str], days: int
) -> str:
    out = [f"## Pins more than {days} days behind upstream", ""]
    if stale:
        out += [
            "| Pin | Where | Upstream | Pinned | Newest | Behind |",
            "|---|---|---|---|---|---|",
        ]
        out += [
            f"| {s['name']} | {s['where']} | {s['up']} | {s['pin'][:12]} | {s['newest']} | {s['lag']} days |"
            for s in sorted(stale, key=lambda s: -s["lag"])
        ]
        out += [
            "",
            (
                "Move each pin as docs/runbook.md says (Pinned npm packages, Pinned tools and tmux plugins): read the "
                "release notes, change the version and its hash together, run the supply tests."
            ),
        ]
    else:
        out.append("No pin is stale.")
    out += ["", f"{len(current)} pins within {days} days of upstream."]
    if warnings:
        out += ["", "Warnings (not checked this run):", ""] + [
            f"- {w}" for w in warnings
        ]
    return "\n".join(out) + "\n"


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--kit", default=str(Path(__file__).resolve().parents[2]))
    ap.add_argument("--days", type=int, default=90)
    ap.add_argument("--summary")
    ap.add_argument("--issue")
    ap.add_argument("--fixtures")
    a = ap.parse_args(argv)
    fixtures = (
        json.loads(Path(a.fixtures).read_text(encoding="utf-8")) if a.fixtures else None
    )
    f = Fetcher(fixtures, os.environ.get("GITHUB_TOKEN"))
    stale, current, warnings = check(f, collect(Path(a.kit)), a.days)
    text = report(stale, current, warnings, a.days)
    sys.stdout.write(text)
    for w in warnings:
        print(f"::warning::pin staleness: {w}", file=sys.stderr)
    if a.summary:
        with open(a.summary, "a", encoding="utf-8") as s:
            s.write(text)
    if a.issue and stale:
        Path(a.issue).write_text(text, encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
