"""Builds the I-04 customer snapshot of the synthetic data as one CIM XML part per feeder (T-65 measurement).

    .venv\\Scripts\\python tests\\integration\\apim\\new_customer_parts.py --out .data\\i04-parts

Uses the generator (src/data) and the mock side's XML builder (src/mock, T-15) with the default configuration; every
part is validated against the I-04 XSD before it is written.
"""

import argparse
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
for path in (REPO / "src" / "data", REPO / "src" / "mock", REPO / "tests" / "unit" / "apim"):
    sys.path.insert(0, str(path))

from ama17_data import GeneratorConfig, generate  # noqa: E402
from ama17_mock.cimxml import customers_xml  # noqa: E402

SNAPSHOT_ID = "MDMS-JW-20261102-SNAP"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    from conftest import load_schema  # tests/unit/apim: resolves /schemas/<id> like API Management
    from lxml import etree

    schema = load_schema("ama17-customers")
    config = GeneratorConfig()
    dataset = generate(config)
    dataset.billing()  # sets billingHistory and arrearsAmount
    by_feeder: dict[str, list[dict]] = {}
    for customer in dataset.topology.customers:
        by_feeder.setdefault(customer.feeder_id, []).append(customer.transport())
    args.out.mkdir(parents=True, exist_ok=True)
    for number, feeder in enumerate(sorted(by_feeder), start=1):
        body = customers_xml(by_feeder[feeder], snapshot_id=SNAPSHOT_ID, timestamp=config.end, source="MOCK-HES-JW",
                             part_number=number, part_count=len(by_feeder))
        if not schema.validate(etree.fromstring(body)):
            raise SystemExit(f"part {number} fails the XSD: {schema.error_log}")
        path = args.out / f"i04-part-{number}-of-{len(by_feeder)}.xml"
        path.write_bytes(body)
        print(f"{path.name}: {len(by_feeder[feeder])} customers, {len(body):,} bytes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
