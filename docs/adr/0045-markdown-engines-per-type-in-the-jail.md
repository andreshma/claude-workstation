# 0045. Documents become Markdown with the best engine per type, inside ws-mcp-jail, through the secret screen

- Status: Accepted
- Date: 2026-12-01

## Context and problem statement

Referred to in code and changelog as ADR-045. The owner decided on 2026-11-29 to convert everything possible to
Markdown with the best engine for each type, all inside `ws-mcp-jail`, and to run the secret screen on the converted
text.

Review 360 found four gaps in the converter (`ws-tomd`) and its hook (`read-convert.sh`):

- **T-02, G-3.** The converter's jail was `bwrap --ro-bind / /`, so a parser could read `~/.ssh`, `~/.azure`,
  `~/.claude` and `/mnt/c/Users`; when the bubblewrap probe failed it ran with no jail and with network.
- **T-03.** Hooks run in parallel: `read-screen.sh` sees the binary `.docx` and exits, so the converted text never
  passed the secret screen.
- **T-04.** With MarkItDown missing, every PDF and Office read was denied with no useful reason.
- **T-10.** The cache never expired, and its key was the content only.

The measurements in the same review (C-tokens, "Documents → Markdown") show no single engine wins:

| Format | MarkItDown | pandoc | Docling |
|---|---|---|---|
| docx | Good | As good, 0.17 s | As good, 23 s |
| xlsx | Good | Fails | Good |
| pdf with tables | Tables lost | — | Tables and headings kept |
| html | 2,180 tokens | 870 tokens | 860 tokens |
| eml | — | 1,546 tokens | 547; Python's `email` module 521 |

## Decision drivers

- The parsers handle untrusted files. Each must run with no network, no credentials and no write access beyond its
  output (WS-AI-011).
- Fail closed: no jail means no conversion.
- What Claude reads, and what the cache keeps, has been through the kit's one secret list (WS-AI-022).
- Every engine is pinned and kept current the way the kit already does it: apt for pandoc and poppler, hash-pinned
  `ws-py` venvs for the Python ones, Dependabot plus `dependabot-sync` (ADR 0041).
- The hook has 180 s. A slow engine must leave time for the next one.

## Considered options

- **A. One chain per type, every engine in `ws-mcp-jail`.** pandoc, MarkItDown, Python's `email` module and Docling,
  each where it measured best, with fallbacks. Costs: four engines to keep pinned, and a heavy optional one.
- **B. MarkItDown for everything.** One pinned engine. Costs: PDF tables are lost, pandoc does better on html and
  docx, and MarkItDown does not read eml.
- **C. Docling for everything.** The best layout. Costs: about 3 GB of wheels, about 23 s for a docx, and nothing
  converts until it is installed.
- **D. A converter service, for example `markitdown-mcp`.** Costs: it reads any file or URL the agent names, which is
  a wider surface than a Read hook on one file. Rejected in the review, with Unstructured (telemetry, CVEs) and Marker
  (licence).

## Decision

Option A.

**Engines by type.** `ws-tomd` picks the chain by extension. For PDFs it sniffs with `pdftotext -layout` (first 20
pages, in the jail): below 25 visible characters per page means a scan; three or more consecutive rows of three or
more cells mean tables.

| Type | Chain |
|---|---|
| docx | pandoc → MarkItDown → Docling |
| odt, epub, rtf | pandoc → MarkItDown |
| html, htm, xhtml | pandoc → MarkItDown → Docling |
| xlsx, xls, pptx, msg | MarkItDown → Docling |
| csv | MarkItDown → pandoc |
| eml | `email` → Docling |
| doc, ppt | MarkItDown |
| pdf with a text layer, no tables | MarkItDown → pdftotext → Docling |
| pdf with tables, or a scan | Docling → MarkItDown → pdftotext |

A missing engine, a failure, a timeout or an empty output (fewer than 20 visible characters) hands over to the next
engine. The `.md` header, `meta.json` and stderr name the engine used and why the earlier ones were not.
`--engine NAME` forces one engine; `--plan` prints the chain and converts nothing.

**The jail.** Every engine, the sniff and the image extraction run as follows:

```
ws-mcp-jail --name tomd --no-net --ro <work>/in --rw <work>/out -- python3 -I ws_tomd.py run …
```

- What the jail gives: an empty HOME, the system read-only, every capability dropped and no nested user namespaces.
- The input is a copy in a read-only folder. What is hashed is what is converted.
- `ws_tomd.py run` starts the engine:
  - from a fresh empty working folder, so no `.env` of a parent folder is read (Docling, GHSA-73f3-fm24-hwwp);
  - with `DOCLING_*`, `HF_*`, proxy, `PYTHON*` and `LD_*` variables dropped;
  - with every model hub offline.
- pandoc also runs with `--sandbox`.
- Without a working jail (`ws-mcp-jail --probe`), or without `ws-mcp-jail` itself, nothing is converted (exit 3).

**The screen.** The converted text goes through `ws_secrets.redact()` before it is cached or handed over. It first
undoes the Markdown escapes of the characters tokens are made of, because MarkItDown writes `ghp\_…`, which the
patterns would miss. If the pattern list cannot load, the text is withheld. `read-convert.sh` tells Claude how many
values were masked (T-03).

**Limits.**

| Limit | Default | Setting |
|---|---|---|
| Input size | 100 MB | `WS_TOMD_MAX_MB` |
| Whole conversion | 150 s | `WS_TOMD_TIMEOUT` |
| One engine | 100 s | `WS_TOMD_ENGINE_TIMEOUT` |
| Any file an engine writes | 512 MB | `ulimit -f` |
| Markdown output (cut at a line end, with a note) | 8 MB | `WS_TOMD_MAX_OUT_MB` |

**The cache.** The key is the content, the engines installed (path and date), Docling's `SHA256SUMS` and a revision
of the script. The cache is 0700. Entries unused for 30 days, and the oldest beyond `WS_TOMD_CACHE_MB` (2048), are
removed (T-10).

**Docling.**

- Pinned like the other `ws-py` tools: `docling[rapidocr]==2.151.1` and its 125 packages by sha256, from PyPI only,
  each older than seven days when compiled.
- It has a `ws-tools.lock` row. Dependabot watches `ws-py/docling`. `dependabot-sync.sh` moves the row, because its
  pypi handling is generic.
- It is optional: group `optional`, installed only with `ws-tools install docling`.
- `fn_docling` fetches the layout, TableFormer and RapidOCR models once, with the network, into
  `~/.local/share/ws-kit/docling-models`. It records their sha256 in `SHA256SUMS` and makes them read-only.
- `ws-tomd` skips Docling when a model no longer matches its recorded sha256.

**The hook.** `read-convert.sh` also converts `.eml`, `.msg`, and `.html` outside the session's working directory.
Inside it, html is source code and is read as it is.

## Consequences

- Positive: each type gets the engine that measured best, and a missing engine degrades to the next with a stated
  reason. No parser sees the network, a credential or the rest of HOME. The converted text is screened before Claude
  or the cache sees it. The cache expires and is private.
- Negative: no conversion without bubblewrap 0.8 or newer. On such a machine Office and PDF reads are denied, with
  the reason; before this change they ran unjailed.
- Negative: Docling is heavy. About 3 GB download and 6 GB installed, because PyTorch comes from PyPI with its CUDA
  libraries. The CPU-only index of PyTorch would save about 2.5 GB, but it means a second index (dependency-confusion
  risk, Dependabot registry configuration), so it is left as a later choice for the owner.
- Negative: Docling's models are fetched at revision `main`, which is how Docling 2.151.1 names them. The first
  download is trusted, and `SHA256SUMS` only detects later changes. The AI-BOM lists the models as a gap.
- Negative: undoing escapes before the screen can turn a literal `\_` into an underscore that reads as emphasis in a
  rare place.
- Negative: four engines to keep current. pandoc and poppler come from apt, as before.
