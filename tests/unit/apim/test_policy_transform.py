"""Compiles and runs the set-body code of each inbound policy (I-01 to I-04) with a local .NET harness and compares the
JSON with the expected output in tests/integration/apim/cases. Catches compile errors and mapping mistakes before the
policies are deployed (T-08). The API Management allow-list of .NET types is only enforced by the real gateway."""

import json
import sys
from decimal import Decimal
from pathlib import Path

import pytest
import yaml

from conftest import CASE_DIR, REPO, load_cases

sys.path.insert(0, str(Path(__file__).resolve().parent / "harness"))
import policy_harness  # noqa: E402
from policy_harness import TEST_REQUEST_ID, extract_guards  # noqa: E402


def as_decimal_json(text: str):
    return json.loads(text, parse_float=Decimal, parse_int=Decimal)

def guard_runs() -> list[tuple[str, str, dict]]:
    """(result key, transform key, case) for every guard expression and every XSD-valid case of its policy."""
    runs = []
    for case in load_cases():
        if case.get("policy") and case["xsdValid"]:
            for key in extract_guards(case["policy"]):
                runs.append((f"{case['name']}#{key.split('#', 1)[1]}", key, case))
    return runs


@pytest.fixture(scope="session")
def harness_results(tmp_path_factory):
    if not policy_harness.dotnet():
        pytest.skip("dotnet SDK not found; the policy transformation is checked only after deployment (T-08)")
    runs = [(c["name"], c["policy"], c) for c in load_cases() if c.get("expectedJson")] + guard_runs()
    policies = sorted({c["policy"] for c in load_cases() if c.get("policy")})
    work = policy_harness.build(policies, tmp_path_factory.mktemp("policy-harness"))
    lines = policy_harness.run(work, [(key, CASE_DIR / case["request"]) for _, key, case in runs])
    return {name: line for (name, _, _), line in zip(runs, lines, strict=True)}


@pytest.mark.parametrize("case", [c for c in load_cases() if c.get("expectedJson")], ids=lambda c: c["name"])
def test_transformation_matches_expected_json(case, harness_results):
    result = harness_results[case["name"]]
    assert "error" not in result, result.get("error")
    expected = as_decimal_json((CASE_DIR / case["expectedJson"]).read_text(encoding="utf-8"))
    actual = as_decimal_json(result["output"])
    # requestId comes from X-Request-Id (set by the API-level policy); Eventstream Basic reads only the body (D-55).
    assert actual.pop("requestId") == TEST_REQUEST_ID
    assert actual == expected


@pytest.mark.parametrize("name,case", [(n, c) for n, _, c in guard_runs()], ids=[n for n, _, _ in guard_runs()])
def test_guard_passes_valid_requests_and_stops_the_rest(name, case, harness_results):
    """The guard returns "ok" for requests that should reach the backend (202) and anything else for 400."""
    result = harness_results[name]
    assert "error" not in result, result.get("error")
    assert (result["output"] == "ok") == (case["expectedStatus"] == 202)


def test_i04_parts_guard_exists():
    assert "i04-customers.xml#X-Ama17-Parts" in extract_guards("i04-customers.xml")


def test_output_is_compact_and_has_no_personal_fields(harness_results):
    for name in ("i04-customers", "i04-customers-last-part"):
        output = harness_results[name]["output"]
        assert "\n" not in output
        for row in json.loads(output)["customers"]:
            assert not {"name", "address", "phone"} & set(row)


def test_remarks_carry_the_s6_attack_text_unchanged(harness_results):
    """S6 injects its attack text through remarks; APIM must pass it on as plain data (02-spec D-70)."""
    scenario = yaml.safe_load((REPO / "src" / "mock" / "scenarios" / "S6_prompt_attack.yaml").read_text(encoding="utf-8"))
    attack = scenario["customers"][0]["remarks"]
    assert {"<", ">", "&"} <= set(attack), "the S6 text should also try XML markup"
    customers = json.loads(harness_results["i04-customers"]["output"])["customers"]
    assert [c["remarks"] for c in customers if "remarks" in c] == [attack]


def test_empty_or_missing_remarks_are_left_out(harness_results):
    customers = json.loads(harness_results["i04-customers-last-part"]["output"])["customers"]
    assert all("remarks" not in c for c in customers)
    assert any(c["paymentType"] == "PREPAID" and c["billingHistory"] == [] for c in customers)


