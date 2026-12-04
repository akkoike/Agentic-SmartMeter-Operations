"""CIM XML of the mock HES/MDMS (spec 7.2, 7.3; schemas in infra/apim/schemas, transformations in infra/apim/policies).

The rows are the D-01 to D-04 JSON rows of the generator (ama17_data); APIM turns the XML back into the same JSON
(contract C2, checked in T-67). Numbers are written as plain decimals (no exponent) and text is XML-escaped.
"""

from datetime import datetime, timedelta
from decimal import Decimal
from xml.sax.saxutils import escape, quoteattr

MSG_NS = "http://iec.ch/TC57/2011/schema/message"
MR_NS = "http://iec.ch/TC57/2011/MeterReadings#"
EV_NS = "http://iec.ch/TC57/2011/EndDeviceEvents#"
CA_NS = "urn:ama17:demo:CustomerAgreements:1.0"
REVISION = "1.0"  # I-01 to I-03
CUSTOMERS_REVISION = "1.1"  # I-04 with parts, billingHistory and remarks (T-64)
READING_FIELDS = ("importKWh", "exportKWh", "voltageV", "currentA", "powerFactor", "balance")
PERSONAL_FIELDS = ("name", "address", "phone")
MAX_REMARKS = 500


def iso(ts: datetime) -> str:
    return ts.strftime("%Y-%m-%dT%H:%M:%SZ")


def number(value) -> str:
    if isinstance(value, bool):
        raise TypeError("booleans are not numbers here")
    text = repr(value) if isinstance(value, float) else str(value)
    return format(Decimal(text), "f")


def money(value) -> str:
    return f"{Decimal(repr(float(value))):.2f}"


def _el(name: str, value) -> str:
    if isinstance(value, bool):
        value = "true" if value else "false"
    return f"<{name}>{escape(str(value))}</{name}>"


def _envelope(noun: str, message_id: str, timestamp: datetime, source: str, payload: str,
              revision: str = REVISION, properties: tuple[tuple[str, int], ...] = ()) -> bytes:
    props = "".join(f"<Property><Name>{n}</Name><Value>{v}</Value></Property>" for n, v in properties)
    return (
        '<?xml version="1.0" encoding="utf-8"?>'
        f'<RequestMessage xmlns="{MSG_NS}"><Header><Verb>created</Verb><Noun>{noun}</Noun>'
        f"<Revision>{revision}</Revision><Timestamp>{iso(timestamp)}</Timestamp>{_el('Source', source)}"
        f"{_el('MessageID', message_id)}{props}</Header><Payload>{payload}</Payload></RequestMessage>"
    ).encode("utf-8")


def _period(start: str, minutes: int) -> str:
    end = datetime.strptime(start, "%Y-%m-%dT%H:%M:%SZ") + timedelta(minutes=minutes)
    return f"<timePeriod><start>{start}</start><end>{end:%Y-%m-%dT%H:%M:%SZ}</end></timePeriod>"


def readings_xml(rows: list[dict], *, message_id: str, timestamp: datetime, source: str) -> bytes:
    """I-01: one MeterReading per meter, one Readings per value; the quality goes with importKWh."""
    by_meter: dict[str, list[dict]] = {}
    for row in rows:
        by_meter.setdefault(row["meterId"], []).append(row)
    out = []
    for meter_id, meter_rows in by_meter.items():
        readings = []
        for row in meter_rows:
            period = _period(row["intervalStart"], row["intervalMinutes"])
            for field in READING_FIELDS:
                if field not in row:
                    continue
                quality = (f"<ReadingQualities><ReadingQualityType ref={quoteattr(row['quality'])}/></ReadingQualities>"
                           if field == "importKWh" else "")
                readings.append(f"<Readings>{period}<value>{number(row[field])}</value>{quality}"
                                f"<ReadingType ref={quoteattr(field)}/></Readings>")
        out.append(f"<MeterReading><Meter>{_el('mRID', meter_id)}</Meter>{''.join(readings)}</MeterReading>")
    return _envelope("MeterReadings", message_id, timestamp, source, f'<MeterReadings xmlns="{MR_NS}">{"".join(out)}</MeterReadings>')


def feeder_xml(rows: list[dict], *, message_id: str, timestamp: datetime, source: str, minutes: int = 15) -> bytes:
    """I-03: transformers and feeders as UsagePoint metering points."""
    out = []
    for row in rows:
        out.append(f"<MeterReading><UsagePoint>{_el('mRID', row['assetId'])}{_el('type', row['assetType'])}</UsagePoint>"
                   f"<Readings>{_period(row['intervalStart'], minutes)}<value>{number(row['suppliedKWh'])}</value>"
                   f'<ReadingType ref="suppliedKWh"/></Readings></MeterReading>')
    return _envelope("MeterReadings", message_id, timestamp, source, f'<MeterReadings xmlns="{MR_NS}">{"".join(out)}</MeterReadings>')


def events_xml(rows: list[dict], *, message_id: str, timestamp: datetime, source: str) -> bytes:
    """I-02: attributes become EndDeviceEventDetails (name/value strings)."""
    out = []
    for row in rows:
        details = "".join(f"<EndDeviceEventDetails>{_el('name', k)}{_el('value', v)}</EndDeviceEventDetails>"
                          for k, v in (row.get("attributes") or {}).items())
        out.append(f"<EndDeviceEvent>{_el('mRID', row['eventId'])}{_el('createdDateTime', row['occurredAt'])}"
                   f"<EndDeviceEventType ref={quoteattr(row['eventType'])}/>{_el('severity', row['severity'])}"
                   f"<Assets>{_el('mRID', row['meterId'])}</Assets>{details}</EndDeviceEvent>")
    return _envelope("EndDeviceEvents", message_id, timestamp, source, f'<EndDeviceEvents xmlns="{EV_NS}">{"".join(out)}</EndDeviceEvents>')


def agreement_xml(c: dict) -> str:
    """One CustomerAgreement from the fields sent to Azure (Customer.transport). Personal fields are refused."""
    leaked = [f for f in PERSONAL_FIELDS if f in c]
    if leaked:
        raise ValueError(f"personal fields must not be sent: {leaked}")
    remarks = c.get("remarks") or ""
    if len(remarks) > MAX_REMARKS:
        raise ValueError(f"remarks of {c['meterId']} exceed {MAX_REMARKS} characters")
    parts = [_el(k, c[k]) for k in ("customerId", "meterId", "transformerId", "feederId", "paymentType", "tariffCode")]
    parts.append(_el("vulnerable", c["vulnerableFlag"]))
    for item in c["consent"]:
        fields = [_el(k, item[k]) for k in ("type", "legalBasis", "purpose", "grantedOn")]
        fields += [_el(k, item[k]) for k in ("expiresOn", "withdrawnOn") if item.get(k)]
        parts.append(f"<Consent>{''.join(fields)}</Consent>")
    parts += [_el("preferredLanguage", c["preferredLanguage"]), _el("timeZone", c["timeZone"]),
              _el("arrearsAmount", money(c["arrearsAmount"]))]
    if c.get("lastNoticeAt"):
        parts.append(_el("lastNoticeAt", c["lastNoticeAt"]))
    for bill in c.get("billingHistory") or []:
        parts.append("<BillingHistory>" + "".join([
            _el("billingPeriod", bill["billingPeriod"]), _el("billedKWh", money(bill["billedKWh"])),
            _el("billedAmount", money(bill["billedAmount"])), _el("dueDate", bill["dueDate"]),
            _el("paidAmount", money(bill["paidAmount"])), _el("daysPastDue", int(bill["daysPastDue"]))]) + "</BillingHistory>")
    if remarks:
        parts.append(_el("remarks", remarks))
    return f"<CustomerAgreement>{''.join(parts)}</CustomerAgreement>"


def customers_xml(customers: list[dict], *, snapshot_id: str, timestamp: datetime, source: str, part_number: int,
                  part_count: int) -> bytes:
    """I-04: one part of a snapshot; the part number and count are header properties (T-64)."""
    if not 1 <= part_number <= part_count:
        raise ValueError("part_number must be between 1 and part_count")
    payload = f'<CustomerAgreements xmlns="{CA_NS}">{"".join(agreement_xml(c) for c in customers)}</CustomerAgreements>'
    return _envelope("CustomerAgreements", snapshot_id, timestamp, source, payload, CUSTOMERS_REVISION,
                     (("partNumber", part_number), ("partCount", part_count)))
