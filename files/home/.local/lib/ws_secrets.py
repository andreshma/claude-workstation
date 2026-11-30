"""ws_secrets — the kit's one reader of its secret shapes (D-01, D-02, WS-AI-022).

The shapes live in ws-secret-patterns.txt, next to this module; every redactor of the kit uses them: ws-redact (a
command for the shell scripts), ws_mcp_policy (ws-mcp-filter), ws-mcp-keepalive and the OTel collector import this
module, and audit.sh reads the same file with jq. A missing or broken pattern file raises PatternsError: a redactor
that cannot load its list must not pass text through as if it had been checked.

It also holds the one rule for <private>…</private> spans (D-10): strip_private() is used on every path that stores
a text or sends it out (the MemPalace filter, the OTel collector, ws-handoff, tmux-summary, the shell copilot through
«ws-redact --private»).
"""

from __future__ import annotations

import os
import re

PATTERNS_FILE = os.path.join(
    os.path.dirname(os.path.realpath(__file__)), "ws-secret-patterns.txt"
)


# <private>…</private> spans: case-insensitive, across lines; an unclosed span runs to the end of the text and a stray
# closing tag goes too (H5).
PRIVATE = re.compile(
    r"<private>.*?(?:</private>|\Z)|</private>", re.IGNORECASE | re.DOTALL
)


def strip_private(text: str, repl: str = "[private]") -> str:
    """The text with every <private>…</private> span replaced by «[private]»."""
    return PRIVATE.sub(repl, text)


def scrub(v, mask: str = "***"):
    """strip_private() and redact() over a text, or every text inside a list or a mapping (a parsed JSON line)."""
    if isinstance(v, str):
        return redact(strip_private(v), mask)[0]
    if isinstance(v, list):
        return [scrub(x, mask) for x in v]
    if isinstance(v, dict):
        return {k: scrub(x, mask) for k, x in v.items()}
    return v


class PatternsError(RuntimeError):
    """The pattern file is missing or holds a row that does not compile."""


def load(path: str = PATTERNS_FILE) -> list[tuple[str, re.Pattern]]:
    """The rows of the pattern file, in order, as (id, compiled regex) with the kept part in the group «k»."""
    try:
        with open(path, encoding="utf-8") as f:
            text = f.read()
    except OSError as e:
        raise PatternsError(f"cannot read {path}: {e}") from e
    rows, notsecret = [], ""
    for n, line in enumerate(text.splitlines(), 1):
        if not line.strip() or line.startswith("#"):
            continue
        cols = line.split("\t")
        if len(cols) != 4:
            raise PatternsError(
                f"{path}:{n}: expected 4 tab-separated columns, got {len(cols)}"
            )
        if "N" in cols[1]:
            notsecret = cols[3]
        else:
            rows.append((n, *cols))
    out = []
    for n, rid, flags, keep, secret in rows:
        guard = f"(?!{notsecret})" if "k" in flags and notsecret else ""
        try:
            out.append(
                (
                    rid,
                    re.compile(
                        f"(?P<k>{keep}){guard}(?:{secret})",
                        re.IGNORECASE if "i" in flags else 0,
                    ),
                )
            )
        except re.error as e:
            raise PatternsError(f"{path}:{n} ({rid}): {e}") from e
    # Last, and never applied by redact(): the «notsecret» row on its own, for not_secret().
    out.append(("notsecret", re.compile(f"(?:{notsecret})" if notsecret else "(?!)")))
    return out


_ROWS: list[tuple[str, re.Pattern]] | None = None


def rows() -> list[tuple[str, re.Pattern]]:
    """The compiled rows, loaded once per process."""
    global _ROWS
    if _ROWS is None:
        _ROWS = load()
    return _ROWS[:-1]


def not_secret(value: str) -> bool:
    """True when a key's whole value is not a secret: a reference ($VAR, ${{ … }}), *** or a permission or boolean
    word (the «notsecret» row)."""
    rows()
    return bool(_ROWS[-1][1].match(value.strip()))


def redact(text: str, mask: str = "***") -> tuple[str, int]:
    """Masks every recognisable secret of a text (what precedes it, such as «password=», stays). Returns the text
    and how many secrets were masked."""
    n = 0

    def sub(m: re.Match) -> str:
        nonlocal n
        n += 1
        return m.group("k") + mask

    for _, rx in rows():
        text = rx.sub(sub, text)
    return text, n


def main() -> int:
    """stdin → stdout, masked (the ws-redact command); with --private, private spans are removed first."""
    import sys

    data = sys.stdin.read()
    if "--private" in sys.argv[1:]:
        data = strip_private(data)
    try:
        out, _ = redact(data)
    except PatternsError as e:
        print(f"ws-redact: {e}; the text is withheld", file=sys.stderr)
        return 2
    sys.stdout.write(out)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
