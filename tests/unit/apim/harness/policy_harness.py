"""Runs the C# of the API Management policies (infra/apim/policies) locally with .NET (T-07/T-08, D-Q08).

Shared by tests/unit/apim/test_policy_transform.py (expected JSON of the APIM cases) and tests/contract (contract C2,
T-67). Extracts each policy's set-body code and the guard expressions computed in X-Ama17-* header values, generates
Transforms.cs, builds this folder's PolicyHarness project in a work folder and runs it on request files.
The API Management allow-list of .NET types is enforced only by the deployed gateway.
"""

import json
import re
import shutil
import subprocess
from pathlib import Path

HARNESS_DIR = Path(__file__).resolve().parent
REPO = HARNESS_DIR.parents[3]
POLICY_DIR = REPO / "infra" / "apim" / "policies"
SET_BODY = re.compile(r"<set-body>@\{(?P<code>.*)\}</set-body>", re.DOTALL)
GUARD = re.compile(r'<set-header name="(?P<name>X-Ama17-[\w-]+)" exists-action="override">\s*<value>@\{(?P<code>.*?)\}</value>',
                   re.DOTALL)
TEST_REQUEST_ID = "00000000-0000-4000-8000-000000000001"  # PolicyContext.TestRequestId in Program.cs


def extract_code(policy_file: str) -> str:
    match = SET_BODY.search((POLICY_DIR / policy_file).read_text(encoding="utf-8"))
    if not match:
        raise ValueError(f"{policy_file} has no set-body expression")
    return match.group("code")


def extract_guards(policy_file: str) -> dict[str, str]:
    text = (POLICY_DIR / policy_file).read_text(encoding="utf-8")
    return {f"{policy_file}#{m.group('name')}": m.group("code") for m in GUARD.finditer(text)}


def method_name(key: str) -> str:
    return "T_" + re.sub(r"\W", "_", key)


def generate_transforms(policy_files: list[str]) -> str:
    code = {policy: extract_code(policy) for policy in policy_files}
    for policy in policy_files:
        code.update(extract_guards(policy))
    methods, entries = [], []
    for key, body in code.items():
        name = method_name(key)
        methods.append(f"    public static string {name}(PolicyContext context)\n    {{{body}}}\n")
        entries.append(f'            ["{key}"] = {name},')
    return (
        "using System;\nusing System.Collections.Generic;\nusing System.Linq;\nusing System.Xml.Linq;\n"
        "using Newtonsoft.Json.Linq;\n\npublic static class Transforms\n{\n"
        + "\n".join(methods)
        + "\n    public static Dictionary<string, Func<PolicyContext, string>> All() =>\n"
        "        new Dictionary<string, Func<PolicyContext, string>>\n        {\n"
        + "\n".join(entries)
        + "\n        };\n}\n"
    )


def dotnet() -> str | None:
    return shutil.which("dotnet")


def build(policy_files: list[str], work: Path) -> Path:
    """Builds the harness for the given policies in `work` and returns it. Raises on a compile error."""
    for file in ("PolicyHarness.csproj", "Program.cs"):
        shutil.copy(HARNESS_DIR / file, work / file)
    (work / "Transforms.cs").write_text(generate_transforms(policy_files), encoding="utf-8")
    result = subprocess.run([dotnet(), "build", "-nologo", "-v", "q", "-c", "Release"], cwd=work, capture_output=True,
                            text=True, encoding="utf-8", errors="replace")
    if result.returncode != 0:
        raise RuntimeError(result.stdout[-4000:] + result.stderr[-2000:])
    return work


def run(work: Path, pairs: list[tuple[str, Path]]) -> list[dict]:
    """Runs (transform key, request file) pairs; returns one {"name", "output"|"error"} per pair, in order."""
    args = []
    for key, path in pairs:
        args += [key, str(path)]
    result = subprocess.run([dotnet(), "run", "--no-build", "-c", "Release", "--", *args], cwd=work,
                            capture_output=True, text=True, encoding="utf-8", errors="replace")
    if result.returncode != 0:
        raise RuntimeError(result.stderr[-2000:])
    lines = [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]
    if len(lines) != len(pairs):
        raise RuntimeError(f"expected {len(pairs)} results, got {len(lines)}")
    return lines
