"""ws_tomd — the parts of ws-tomd that are easier in Python (ADR 0045).

Inside the jail (ws-mcp-jail --no-net, called by ws-tomd):
  run ENGINE EXE IN OUT ASSETS   runs one engine on IN and writes Markdown (or, for «sniff», plain text) to OUT, from
                                 a fresh empty working folder, with a scrubbed environment and the model hubs offline
Outside the jail (on text the jail produced; nothing here parses the document itself):
  classify TEXT                  a PDF's «pdftotext -layout» text → «text|scan tables|plain»
  screen IN OUT MAX OLD NEW      masks secrets (ws_secrets, the kit's one list), rewrites the jail's work path OLD to
                                 the cache path NEW, cuts above MAX bytes; prints {"masked": n, "truncated": bool}.
                                 Exit 2 when the secret list cannot be loaded: the text is withheld, never passed on
                                 unchecked

The «email» engine is here too: Python's email module turns an .eml into Markdown (headers, the text body or the HTML
one reduced to text, the list of attachments, which are not opened).
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from html.parser import HTMLParser
from typing import ClassVar

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))

# Environment variables an engine may read to reach a service or load code; dropped before it starts.
DROP_ENV = re.compile(
    r"^(DOCLING_|HF_|HUGGING|TRANSFORMERS_|TORCH_|OMP_|PYTHON|PIP_|VIRTUAL_ENV|LD_|.*PROXY)",
    re.IGNORECASE,
)
OFFLINE_ENV = {
    "HF_HUB_OFFLINE": "1",
    "TRANSFORMERS_OFFLINE": "1",
    "HF_HUB_DISABLE_TELEMETRY": "1",
    "DO_NOT_TRACK": "1",
    "OMP_NUM_THREADS": "4",
    "LC_ALL": "C.UTF-8",
}
# A Markdown escape of a character secrets are made of (base64, JWT, URL, key=value), undone before the screen.
TOKEN_ESCAPE = re.compile(r"\\([_\-.+=/~:])")
# Text below this many non-space characters per page is not a text layer (a scan, or only page numbers).
SCAN_CHARS_PER_PAGE = 25
# A table: at least this many consecutive lines with three or more cells separated by runs of two or more spaces.
TABLE_ROWS = 3


def argv_for(engine: str, exe: str, src: str, out: str, assets: str) -> list[str]:
    """The command line of an engine; «email» has none (it runs in this process)."""
    ext = os.path.splitext(src)[1].lower().lstrip(".")
    if engine == "pandoc":
        fmt = {"htm": "html", "xhtml": "html"}.get(ext, ext)
        # --sandbox: the readers and writers can open no file but the input and do no network IO.
        return [
            exe,
            "--sandbox",
            "-f",
            fmt,
            "-t",
            "gfm",
            "--wrap=none",
            f"--extract-media={assets}",
            src,
            "-o",
            out,
        ]
    if engine == "markitdown":
        return [exe, src, "-o", out]
    if engine == "docling":
        models = os.environ.get("WS_TOMD_DOCLING_MODELS", "")
        return [
            exe,
            "--to",
            "md",
            "--output-file",
            out,
            "--artifacts-path",
            models,
            "--ocr-engine",
            "rapidocr",
            "--device",
            "cpu",
            "--image-export-mode",
            "placeholder",
            "--num-threads",
            "4",
            src,
        ]
    if engine == "pdftotext":
        return [exe, "-enc", "UTF-8", "-layout", src, out]
    if engine == "sniff":
        return [exe, "-enc", "UTF-8", "-layout", "-l", "20", src, out]
    if engine == "unzip":
        pats = [
            "word/media/*",
            "ppt/media/*",
            "xl/media/*",
            "Pictures/*",
            "OEBPS/images/*",
            "OEBPS/Images/*",
        ]
        return [exe, "-o", "-j", "-q", src, *pats, "-d", assets]
    if engine == "pdfimages":
        return [exe, "-png", src, os.path.join(assets, "img")]
    raise SystemExit(f"ws_tomd: unknown engine {engine}")


class _Text(HTMLParser):
    """HTML → plain text: script and style dropped, a line break after each block element."""

    BLOCK: ClassVar[set[str]] = {
        "p",
        "div",
        "br",
        "li",
        "tr",
        "h1",
        "h2",
        "h3",
        "h4",
        "h5",
        "h6",
        "table",
        "blockquote",
        "pre",
    }

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.out: list[str] = []
        self.skip = 0

    def handle_starttag(self, tag, attrs):
        if tag in ("script", "style", "head"):
            self.skip += 1
        elif tag in self.BLOCK:
            self.out.append("\n")

    def handle_endtag(self, tag):
        if tag in ("script", "style", "head") and self.skip:
            self.skip -= 1
        elif tag in self.BLOCK:
            self.out.append("\n")

    def handle_data(self, data):
        if not self.skip:
            self.out.append(data)

    def text(self) -> str:
        t = re.sub(r"[ \t\r\f\v]+", " ", "".join(self.out))
        return re.sub(r"\n\s*\n+", "\n\n", t).strip()


def _clean(v) -> str:
    return re.sub(r"[\x00-\x08\x0b-\x1f\x7f]", " ", str(v or "")).strip()


def eml_to_md(src: str, out: str) -> None:
    """An RFC 822 message → Markdown: subject, the address headers, the body, the attachments by name."""
    import email
    import email.policy

    with open(src, "rb") as f:
        msg = email.message_from_binary_file(f, policy=email.policy.default)
    lines = [f"# {_clean(msg.get('subject')) or '(no subject)'}", ""]
    for h in ("From", "To", "Cc", "Date"):
        if msg.get(h):
            lines.append(f"- **{h}:** {_clean(msg.get(h))}")
    lines.append("")
    body = msg.get_body(preferencelist=("plain", "html"))
    if body is not None:
        try:
            text = body.get_content()
        except (LookupError, ValueError):
            text = body.get_payload(decode=True).decode("utf-8", "replace")
        if body.get_content_type() == "text/html":
            p = _Text()
            p.feed(text)
            text = p.text()
        lines.append(text.strip())
    atts = list(msg.iter_attachments())
    if atts:
        lines += ["", f"## Attachments ({len(atts)}, not opened)", ""]
        for a in atts:
            size = len(a.get_payload(decode=True) or b"")
            lines.append(
                f"- {_clean(a.get_filename()) or '(unnamed)'} ({a.get_content_type()}, {size} bytes)"
            )
    with open(out, "w", encoding="utf-8") as f:
        f.write("\n".join(lines).rstrip() + "\n")


def run(engine: str, exe: str, src: str, out: str, assets: str) -> int:
    """Runs one engine from a fresh empty folder (no .env or config of a parent folder is read: Docling's
    GHSA-73f3-fm24-hwwp), with the environment scrubbed and every model hub offline."""
    cwd = os.path.join(os.path.dirname(out), "cwd")
    os.makedirs(cwd, mode=0o700, exist_ok=True)
    os.chdir(cwd)
    env = {k: v for k, v in os.environ.items() if not DROP_ENV.match(k)}
    env.update(OFFLINE_ENV)
    env["HOME"] = env["XDG_CONFIG_HOME"] = env["XDG_CACHE_HOME"] = env[
        "XDG_DATA_HOME"
    ] = cwd
    env["TMPDIR"] = "/tmp"
    if engine == "email":
        eml_to_md(src, out)
        return 0
    os.makedirs(assets, mode=0o700, exist_ok=True)
    return subprocess.run(
        argv_for(engine, exe, src, out, assets),
        env=env,
        stdin=subprocess.DEVNULL,
        check=False,
    ).returncode


def classify(path: str) -> str:
    """«text» or «scan», and «tables» or «plain», from the text pdftotext -layout extracted."""
    with open(path, encoding="utf-8", errors="replace") as f:
        text = f.read()
    pages = text.split("\f")
    if pages and not pages[-1].strip():
        pages.pop()
    n = max(1, len(pages))
    chars = sum(len(re.sub(r"\s", "", p)) for p in pages)
    layer = "text" if chars / n >= SCAN_CHARS_PER_PAGE else "scan"
    run_len = best = 0
    for line in text.splitlines():
        cells = [c for c in re.split(r" {2,}|\t", line.strip()) if c]
        run_len = run_len + 1 if len(cells) >= 3 else 0
        best = max(best, run_len)
    return f"{layer} {'tables' if best >= TABLE_ROWS else 'plain'}"


def screen(src: str, out: str, max_bytes: int, old: str, new: str) -> dict:
    """Secrets masked, work paths rebased, cut at a line end below max_bytes."""
    import ws_secrets

    with open(src, encoding="utf-8", errors="replace") as f:
        text = f.read()
    if old:
        text = text.replace(old, new)
    # Markdown writers escape punctuation (MarkItDown writes «ghp\_…»), which hides a token from the secret shapes:
    # the escapes of the characters tokens are made of go first. The cost is a literal «_» that could read as
    # emphasis in a rare place; a secret passing the screen would cost more.
    text = TOKEN_ESCAPE.sub(r"\1", text)
    text, n = ws_secrets.redact(text)
    data = text.encode("utf-8")
    cut = len(data) > max_bytes
    if cut:
        data = data[:max_bytes]
        data = data[: data.rfind(b"\n") + 1 or len(data)]
        text = data.decode("utf-8", "ignore") + (
            f"\n\n[ws-tomd: cut at {max_bytes} bytes (WS_TOMD_MAX_OUT_MB); the rest of the document is not here]\n"
        )
    with open(out, "w", encoding="utf-8") as f:
        f.write(text)
    return {"masked": n, "truncated": cut}


def main(argv: list[str]) -> int:
    if len(argv) == 6 and argv[0] == "run":
        return run(*argv[1:])
    if len(argv) == 2 and argv[0] == "classify":
        print(classify(argv[1]))
        return 0
    if len(argv) == 6 and argv[0] == "screen":
        import ws_secrets

        try:
            print(json.dumps(screen(argv[1], argv[2], int(argv[3]), argv[4], argv[5])))
        except ws_secrets.PatternsError as e:
            print(f"ws-tomd: {e}; the converted text is withheld", file=sys.stderr)
            return 2
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
