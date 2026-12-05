"""XSD checks for the inbound APIs (I-01 to I-04): the schemas compile, references resolve, and every
representative request is accepted or rejected as declared in tests/integration/apim/cases/cases.json."""

import re

import pytest
from lxml import etree

from conftest import CASE_DIR, POLICY_DIR, SCHEMA_DIR, load_cases, load_schema

ENVELOPES = ["cim-meterreadings", "cim-enddeviceevents", "ama17-customers"]
MESSAGE_NS = "http://iec.ch/TC57/2011/schema/message"
CUSTOMERS_NS = "urn:ama17:demo:CustomerAgreements:1.0"


@pytest.mark.parametrize("schema_id", ENVELOPES)
def test_envelope_compiles_with_its_references(schema_id):
    load_schema(schema_id)


def test_every_schema_reference_points_to_a_file():
    for xsd in SCHEMA_DIR.glob("*.xsd"):
        for ref in re.findall(r'schemaLocation="/schemas/([^"]+)"', xsd.read_text(encoding="utf-8")):
            assert (SCHEMA_DIR / f"{ref}.xsd").exists(), f"{xsd.name} references missing schema {ref}"


def test_policies_use_registered_schema_ids():
    for policy in POLICY_DIR.glob("i0*.xml"):
        for schema_id in re.findall(r'schema-id="([^"]+)"', policy.read_text(encoding="utf-8")):
            assert schema_id in ENVELOPES, f"{policy.name} uses unknown schema {schema_id}"


@pytest.mark.parametrize("case", load_cases(), ids=lambda c: c["name"])
def test_case_matches_declared_validity(case):
    schema = load_schema(case["schemaId"])
    document = etree.parse(str(CASE_DIR / case["request"]))
    valid = schema.validate(document)
    errors = "; ".join(str(e) for e in schema.error_log)
    assert valid == case["xsdValid"], errors or "expected the XSD to reject this request"
    if case.get("xsdErrorContains"):  # the request fails for the intended reason, not another one
        assert case["xsdErrorContains"] in errors, errors


def _customers_case():
    return etree.parse(str(CASE_DIR / "i04-customers.xml"))


def _header_properties(document):
    return document.getroot().findall(f"{{{MESSAGE_NS}}}Header/{{{MESSAGE_NS}}}Property")


def _remarks_case(length: int):
    document = etree.parse(str(CASE_DIR / "invalid-i04-remarks-501.xml"))
    remarks = document.getroot().find(f".//{{{CUSTOMERS_NS}}}remarks")
    remarks.text = "x" * length
    return document


def test_remarks_of_500_characters_pass_and_501_fail():
    schema = load_schema("ama17-customers")
    assert schema.validate(_remarks_case(500)), str(schema.error_log)
    assert not schema.validate(_remarks_case(501))


def test_customer_header_needs_both_part_properties():
    schema = load_schema("ama17-customers")
    document = _customers_case()
    first, _ = _header_properties(document)
    first.getparent().remove(first)
    assert not schema.validate(document)


def test_customer_header_rejects_a_duplicated_part_property():
    schema = load_schema("ama17-customers")
    document = _customers_case()
    first, second = _header_properties(document)
    second.find(f"{{{MESSAGE_NS}}}Name").text = first.find(f"{{{MESSAGE_NS}}}Name").text
    assert not schema.validate(document)
    assert "OnePartPropertyEach" in str(schema.error_log)


def test_shared_header_is_unchanged_for_meter_readings():
    """I-01 to I-03 keep the shared HeaderType: a header property is not accepted there (T-64 changes I-04 only)."""
    schema = load_schema("cim-meterreadings")
    document = etree.parse(str(CASE_DIR / "i01-readings.xml"))
    header = document.getroot().find(f"{{{MESSAGE_NS}}}Header")
    prop = etree.SubElement(header, f"{{{MESSAGE_NS}}}Property")
    etree.SubElement(prop, f"{{{MESSAGE_NS}}}Name").text = "partNumber"
    etree.SubElement(prop, f"{{{MESSAGE_NS}}}Value").text = "1"
    assert not schema.validate(document)


def test_customer_schema_has_no_personal_fields():
    text = (SCHEMA_DIR / "ama17-customers-payload.xsd").read_text(encoding="utf-8")
    for field in ("name", "address", "phone"):
        assert f'name="{field}"' not in text


def test_attribute_expressions_have_no_generics():
    # API Management rejects generics (escaped as &lt;) in attribute expressions such as choose/when conditions.
    for policy in POLICY_DIR.glob("*.xml"):
        for value in re.findall(r'="(@\(.*?)"', policy.read_text(encoding="utf-8")):
            assert "&lt;" not in value, f"{policy.name}: move generic calls out of attribute expressions"


@pytest.mark.parametrize("member", ["GroupBy", "ToLookup", "IGrouping"])
def test_expressions_avoid_types_rejected_by_api_management(member):
    # System.Linq.IGrouping is not in the API Management allow-list (rejected at deployment in T-08).
    for policy in POLICY_DIR.glob("*.xml"):
        assert member not in policy.read_text(encoding="utf-8"), f"{policy.name} uses {member}"
