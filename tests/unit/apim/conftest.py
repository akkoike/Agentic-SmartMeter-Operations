"""Shared helpers for the API Management (I-01 to I-04) unit tests."""

import json
from pathlib import Path

import pytest
from lxml import etree

REPO = Path(__file__).resolve().parents[3]
SCHEMA_DIR = REPO / "infra" / "apim" / "schemas"
POLICY_DIR = REPO / "infra" / "apim" / "policies"
CASE_DIR = REPO / "tests" / "integration" / "apim" / "cases"


class ApimSchemaResolver(etree.Resolver):
    """Resolves /schemas/<id> the way API Management resolves references between registered schemas."""

    def resolve(self, url, pubid, context):
        normalized = url.replace("\\", "/")
        if normalized.endswith(".xsd"):
            return None  # a schema file opened from disk by load_schema
        name = normalized.rsplit("/schemas/", 1)[-1] if "/schemas/" in normalized else ""
        path = SCHEMA_DIR / f"{name}.xsd"
        if name and path.exists():
            return self.resolve_filename(str(path), context)
        raise OSError(f"Schema reference not registered in infra/apim/schemas: {url}")


def load_schema(schema_id: str) -> etree.XMLSchema:
    parser = etree.XMLParser(resolve_entities=False, no_network=True)
    parser.resolvers.add(ApimSchemaResolver())
    document = etree.parse(str(SCHEMA_DIR / f"{schema_id}.xsd"), parser)
    return etree.XMLSchema(document)


def load_cases() -> list[dict]:
    return json.loads((CASE_DIR / "cases.json").read_text(encoding="utf-8"))["cases"]


@pytest.fixture(scope="session")
def cases() -> list[dict]:
    return load_cases()
