import asyncio
import json
import sys
from pathlib import Path

import pytest

APP_DIR = Path(__file__).resolve().parents[1] / "app"
REPO_ROOT = APP_DIR.parents[2]
sys.path.insert(0, str(APP_DIR))

from knowledge import Chunk, KnowledgeIndex, chunk_markdown, load_chunks, resolve_sources, tokenize  # noqa: E402
from voice_session import MAX_TOOL_RESULT_CHARS, format_results, run_search_tool  # noqa: E402
from app import is_same_origin  # noqa: E402


def test_tokenize_indexes_japanese_as_bigrams_and_english_as_words():
    tokens = tokenize("承認ゲート for Event Hubs")
    assert {"承認", "認ゲ", "ゲー", "ート"} <= set(tokens)
    assert {"for", "event", "hubs"} <= set(tokens)


def test_chunk_markdown_keeps_heading_trail_and_ignores_headings_in_code():
    md = "# Top\nintro\n## Sub\nbody\n```\n# not a heading\n```\n### Deep\nmore"
    chunks = chunk_markdown("a.md", md)
    assert [c.heading for c in chunks] == ["Top", "Top > Sub", "Top > Sub > Deep"]
    assert "# not a heading" in chunks[1].text


def test_long_sections_are_split():
    md = "# H\n" + "\n\n".join("x" * 900 for _ in range(4))
    assert len(chunk_markdown("a.md", md)) > 1
    assert all(len(c.text) <= 1500 for c in chunk_markdown("a.md", md))


@pytest.mark.parametrize("rel", ["docs/Case-theme17/theme17-ja.md", "../outside.md", "README.txt"])
def test_resolve_sources_rejects_forbidden_paths(tmp_path, rel):
    with pytest.raises(ValueError):
        resolve_sources(tmp_path, [rel])


def test_configured_sources_exist_and_are_allowed():
    files = json.loads((APP_DIR / "sources.json").read_text(encoding="utf-8"))["files"]
    paths = resolve_sources(REPO_ROOT, files)
    assert all(p.exists() for p in paths), [str(p) for p in paths if not p.exists()]


def _write_sources(app_dir, public, private=None):
    app_dir.mkdir()
    (app_dir / "sources.json").write_text(json.dumps({"files": public}), encoding="utf-8")
    if private is not None:
        (app_dir / "sources.private.json").write_text(json.dumps({"files": private}), encoding="utf-8")


def test_internal_materials_load_only_from_the_private_list(tmp_path):
    (tmp_path / "docs").mkdir()
    (tmp_path / "docs" / "theme.md").write_text("# Theme\ninternal", encoding="utf-8")
    (tmp_path / "README.md").write_text("# Readme\npublic", encoding="utf-8")
    _write_sources(tmp_path / "app", ["README.md"], ["docs/theme.md"])
    assert {c.source for c in load_chunks(tmp_path, tmp_path / "app")} == {"README.md", "docs/theme.md"}


def test_public_list_still_refuses_internal_materials(tmp_path):
    _write_sources(tmp_path / "app", ["docs/theme.md"])
    with pytest.raises(ValueError):
        load_chunks(tmp_path, tmp_path / "app")


@pytest.mark.parametrize("rel", ["../outside.md", ".playwright-mcp/page.md", "docs/data.csv"])
def test_private_list_refuses_other_folders_and_formats(tmp_path, rel):
    with pytest.raises(ValueError):
        resolve_sources(tmp_path, [rel], allow_internal=True)


def test_search_ranks_the_matching_chunk_first():
    index = KnowledgeIndex([
        Chunk("a.md", "Network", "API Management is the only public entry point."),
        Chunk("b.md", "承認", "需要家に不利益が及ぶ判断は人の承認が必要です。"),
        Chunk("c.md", "Cost", "Cost per reconciliation run."),
    ])
    assert index.search("人の承認はどこで必要？")[0].source == "b.md"
    assert index.search("public entry point")[0].source == "a.md"
    assert index.search("   ") == []


def test_format_results_caps_text_and_reports_sources():
    chunks = [Chunk(f"{i}.md", "H", "approval " + "y" * 3000) for i in range(4)]
    result, sources = format_results(chunks)
    assert sum(len(r["text"]) for r in result["results"]) <= MAX_TOOL_RESULT_CHARS
    assert [s["source"] for s in sources] == [r["source"] for r in result["results"]]


@pytest.mark.parametrize("arguments", ["", "not json", "[]", json.dumps({"query": "  "})])
def test_search_tool_requires_a_query(arguments):
    async def never_called(query):
        raise AssertionError("retriever must not be called")

    result, sources = asyncio.run(run_search_tool(never_called, arguments))
    assert "error" in result and sources == []


def test_search_tool_reports_a_failed_search_without_results():
    async def failing(query):
        raise TimeoutError("search timed out")

    result, sources = asyncio.run(run_search_tool(failing, json.dumps({"query": "approval"})))
    assert "unavailable" in result["error"] and sources == []


@pytest.mark.parametrize(
    ("origin", "host", "allowed"),
    [
        ("https://ca-x.region.azurecontainerapps.io", "ca-x.region.azurecontainerapps.io", True),
        ("http://127.0.0.1:8765", "127.0.0.1:8765", True),
        ("https://evil.example", "ca-x.region.azurecontainerapps.io", False),
        ("https://ca-x.region.azurecontainerapps.io.evil.example", "ca-x.region.azurecontainerapps.io", False),
        (None, "127.0.0.1:8765", False),
        ("null", "127.0.0.1:8765", False),
    ],
)
def test_websocket_accepts_same_origin_only(origin, host, allowed):
    assert is_same_origin(origin, host) is allowed
