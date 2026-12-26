#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || (cd "$(dirname "$0")/.." && pwd))"

python3 - "$REPO_ROOT" "$@" <<'PY'
import os
import re
import sys
import urllib.parse
from pathlib import Path

repo_root = Path(sys.argv[1]).resolve()
cli_files = sys.argv[2:]

if cli_files:
    md_files = [Path(f).resolve() for f in cli_files if Path(f).is_file()]
else:
    candidates = [
        repo_root / "README.md",
        repo_root / "AGENTS.md",
        repo_root / "ml" / "README.md",
    ]
    docs_dir = repo_root / "docs"
    if docs_dir.is_dir():
        candidates.extend(sorted(docs_dir.rglob("*.md")))
    md_files = [p.resolve() for p in candidates if p.is_file()]

EXTERNAL_PREFIXES = (
    "http://",
    "https://",
    "mailto:",
    "tel:",
    "data:",
    "file://",
    "conversation://",
    "app://",
)

LINK_RE = re.compile(r"!?\[[^\]]*\]\(([^)\n]+)\)")
INLINE_CODE_RE = re.compile(r"`[^`]*`")
FENCE_RE = re.compile(r"^\s*(`{3,}|~{3,})")

errors: list[str] = []

for md_path in md_files:
    in_fence = False
    fence_char = ""
    fence_len = 0

    with md_path.open("r", encoding="utf-8") as fh:
        for line_no, raw_line in enumerate(fh, start=1):
            fence_match = FENCE_RE.match(raw_line)
            if fence_match:
                marker = fence_match.group(1)
                if not in_fence:
                    in_fence = True
                    fence_char = marker[0]
                    fence_len = len(marker)
                elif marker[0] == fence_char and len(marker) >= fence_len:
                    in_fence = False
                continue

            if in_fence:
                continue

            cleaned_line = INLINE_CODE_RE.sub("", raw_line)
            for match in LINK_RE.finditer(cleaned_line):
                raw_target = match.group(1).strip()
                if not raw_target:
                    continue

                if raw_target.startswith("<"):
                    end_angle = raw_target.find(">")
                    target = raw_target[1:end_angle] if end_angle != -1 else raw_target
                else:
                    target = raw_target.split()[0]

                if target.startswith("#") or target.startswith(EXTERNAL_PREFIXES):
                    continue

                path_part = target.split("#", 1)[0].split("?", 1)[0]
                path_part = urllib.parse.unquote(path_part)
                if not path_part:
                    continue

                if path_part.startswith("/"):
                    resolved = (repo_root / path_part.lstrip("/")).resolve()
                else:
                    resolved = (md_path.parent / path_part).resolve()

                if not resolved.exists():
                    rel_md = os.path.relpath(md_path, repo_root)
                    errors.append(f"{rel_md}:{line_no}: broken local link -> {target}")

if errors:
    print("Broken local Markdown links found:", file=sys.stderr)
    for err in errors:
        print(f"  - {err}", file=sys.stderr)
    sys.exit(1)

print(f"✓ Checked {len(md_files)} Markdown file(s); all local links valid.")
PY
