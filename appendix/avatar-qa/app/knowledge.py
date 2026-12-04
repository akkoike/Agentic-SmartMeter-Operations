"""Keyword search (BM25) over the repository's publishable Markdown files.

The avatar calls this through a function tool, so answers are grounded in the files listed in sources.json.
Japanese text has no spaces, so CJK runs are indexed as character bigrams; other text is indexed as words.
"""

from __future__ import annotations

import json
import math
import re
from collections import Counter
from dataclasses import dataclass
from pathlib import Path

FORBIDDEN_TOP_DIRS = {"docs", ".playwright-mcp", ".git", ".venv", ".data"}
MAX_CHUNK_CHARS = 1500

_WORD = re.compile(r"[a-z0-9][a-z0-9_.\-]*[a-z0-9]|[a-z0-9]")
_CJK = re.compile(r"[\u3040-\u30ff\u3400-\u4dbf\u4e00-\u9fff\uff66-\uff9f]+")
_HEADING = re.compile(r"^(#{1,4})\s+(.*)$")


def tokenize(text: str) -> list[str]:
    text = text.lower()
    tokens = _WORD.findall(_CJK.sub(" ", text))
    for run in _CJK.findall(text):
        if len(run) == 1:
            tokens.append(run)
        else:
            tokens.extend(run[i : i + 2] for i in range(len(run) - 1))
    return tokens


@dataclass(frozen=True)
class Chunk:
    source: str
    heading: str
    text: str


def _split_long(text: str) -> list[str]:
    if len(text) <= MAX_CHUNK_CHARS:
        return [text]
    parts: list[str] = []
    current = ""
    for para in re.split(r"\n\s*\n", text):
        while len(para) > MAX_CHUNK_CHARS:
            if current:
                parts.append(current)
                current = ""
            parts.append(para[:MAX_CHUNK_CHARS])
            para = para[MAX_CHUNK_CHARS:]
        if current and len(current) + len(para) + 2 > MAX_CHUNK_CHARS:
            parts.append(current)
            current = para
        else:
            current = f"{current}\n\n{para}" if current else para
    if current:
        parts.append(current)
    return parts


def chunk_markdown(source: str, markdown: str) -> list[Chunk]:
    chunks: list[Chunk] = []
    trail: list[str] = []
    lines: list[str] = []

    def flush() -> None:
        body = "\n".join(lines).strip()
        if body:
            heading = " > ".join(trail)
            chunks.extend(Chunk(source, heading, part) for part in _split_long(body))
        lines.clear()

    in_code = False
    for line in markdown.splitlines():
        if line.lstrip().startswith("```"):
            in_code = not in_code
        match = None if in_code else _HEADING.match(line)
        if match:
            flush()
            level = len(match.group(1))
            del trail[level - 1 :]
            trail.append(match.group(2).strip())
        lines.append(line)
    flush()
    return chunks


INTERNAL_TOP_DIR = "docs"
PRIVATE_SOURCES = "sources.private.json"


def resolve_sources(repo_root: Path, files: list[str], allow_internal: bool = False) -> list[Path]:
    root = repo_root.resolve()
    paths: list[Path] = []
    for rel in files:
        path = (root / rel).resolve()
        if not path.is_relative_to(root):
            raise ValueError(f"Source outside the repository: {rel}")
        top = path.relative_to(root).parts[0]
        if top in FORBIDDEN_TOP_DIRS and not (allow_internal and top == INTERNAL_TOP_DIR):
            raise ValueError(f"Source in a forbidden folder: {rel}")
        if path.suffix.lower() != ".md":
            raise ValueError(f"Only Markdown files are allowed: {rel}")
        paths.append(path)
    return paths


def load_source_paths(repo_root: Path, app_dir: Path) -> list[Path]:
    """Publishable files from sources.json, plus the operator's Git-ignored sources.private.json if present.

    Only the private list may name internal materials, so their file names never reach the public repository.
    """
    public = json.loads((app_dir / "sources.json").read_text(encoding="utf-8"))["files"]
    paths = resolve_sources(repo_root, public)
    private_path = app_dir / PRIVATE_SOURCES
    if private_path.exists():
        private = json.loads(private_path.read_text(encoding="utf-8"))["files"]
        paths += resolve_sources(repo_root, private, allow_internal=True)
    return paths


def load_chunks(repo_root: Path, app_dir: Path) -> list[Chunk]:
    root = repo_root.resolve()
    chunks: list[Chunk] = []
    for path in load_source_paths(root, app_dir):
        if path.exists():
            chunks.extend(chunk_markdown(path.relative_to(root).as_posix(), path.read_text(encoding="utf-8")))
    return chunks


class KnowledgeIndex:
    def __init__(self, chunks: list[Chunk], k1: float = 1.2, b: float = 0.75) -> None:
        self.chunks = chunks
        self.k1 = k1
        self.b = b
        self._tf = [Counter(tokenize(f"{c.heading}\n{c.text}")) for c in chunks]
        self._len = [sum(tf.values()) for tf in self._tf]
        self._avg = (sum(self._len) / len(self._len)) if self._len else 0.0
        df: Counter[str] = Counter()
        for tf in self._tf:
            df.update(tf.keys())
        n = len(chunks)
        self._idf = {t: math.log(1 + (n - d + 0.5) / (d + 0.5)) for t, d in df.items()}

    @classmethod
    def from_sources(cls, repo_root: Path, app_dir: Path) -> "KnowledgeIndex":
        return cls(load_chunks(repo_root, app_dir))

    def search(self, query: str, top_k: int = 4) -> list[Chunk]:
        terms = set(tokenize(query))
        if not terms or not self.chunks:
            return []
        scored: list[tuple[float, int]] = []
        for i, tf in enumerate(self._tf):
            norm = self.k1 * (1 - self.b + self.b * self._len[i] / self._avg)
            score = sum(
                self._idf[t] * tf[t] * (self.k1 + 1) / (tf[t] + norm) for t in terms if t in tf
            )
            if score > 0:
                scored.append((score, i))
        scored.sort(reverse=True)
        return [self.chunks[i] for _, i in scored[:top_k]]
