"""The "Download conversation" button (browser only): one session's questions and answers as Markdown."""

import json
import shutil
import subprocess
from pathlib import Path

import pytest

STATIC = Path(__file__).resolve().parents[1] / "app" / "static"
NODE = shutil.which("node")


def run_node(script: str) -> str:
    return subprocess.run([NODE, "-e", script], capture_output=True, text=True, check=True, cwd=STATIC).stdout


@pytest.mark.skipif(NODE is None, reason="Node.js is not installed")
def test_the_conversation_is_markdown_with_who_said_what_and_when():
    entries = [{"role": "user", "text": "What does A-02 do?", "at": "2026-11-30T04:00:05Z"},
               {"role": "assistant", "text": "It looks for meters that may have been tampered with.",
                "at": "2026-11-30T04:00:09Z"}]
    out = run_node(
        "const t = require('./transcript.js');"
        f"const e = {json.dumps(entries)}.map(x => ({{...x, at: new Date(x.at)}}));"
        "process.stdout.write(JSON.stringify({md: t.formatConversation(e, new Date('2026-11-30T04:00:00Z'),"
        " new Date('2026-11-30T04:10:00Z')), name: t.fileName(new Date('2026-11-30T04:00:00.123Z'))}));")
    result = json.loads(out)
    md = result["md"]
    assert "- Started: 2026-11-30T04:00:00Z" in md and "- Ended: 2026-11-30T04:10:00Z" in md
    assert md.index("## You (2026-11-30T04:00:05Z)") < md.index("What does A-02 do?") < md.index("## Avatar (2026-11-30T04:00:09Z)")
    assert result["name"] == "avatar-conversation-20261130-040000Z.txt"


def test_the_page_loads_the_formatter_before_the_app_and_has_the_button():
    page = (STATIC / "index.html").read_text(encoding="utf-8")
    assert 'id="download"' in page and page.index('src="transcript.js"') < page.index('src="app.js"')
    script = (STATIC / "app.js").read_text(encoding="utf-8")
    assert "conversation = [];" in script and "ui.download.disabled = conversation.length === 0" in script
