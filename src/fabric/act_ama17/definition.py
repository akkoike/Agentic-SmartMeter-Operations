"""ReflexEntities.json of the Activator act_ama17 (T-20; design doc 7.4.6; 04 D-33, D-66 (f)).

One KQL source per rule (rule_outage AQ-01, rule_tamper AQ-02, rule_lowcredit AQ-03, rule_drop AQ-04) on kqldb_ama17,
one event view per source, one rule per event that starts pl_trigger_agent for every row (OnEveryValue) with the row's
fields as pipeline parameters. The state change is decided in KQL (src/fabric/kqldb_ama17/DatabaseSchema.kql, section
"Alerts"): a query returns a row only in the window in which its condition became true, so each row is one alert.
Shapes follow Learn "Reflex definition" and "Consume events with Activator REST APIs" (pipeline action), except the
KQL source: the documented `eventhouseItem.targetUniqueIdentifier` is rejected by the definition API ("importArtifactRequest
field is required", 2026-11-06), so the source takes the shape the portal writes for an alert from the KQL database's
query editor (`eventhouseItem` = {itemId, workspaceId, itemType KustoDatabase}, `runSettings.isStopped`,
`queryParameters`). Identifiers are derived from the names so that an update keeps them.

Usage:  python src/fabric/act_ama17/definition.py --workspace <id> --pipeline <pl_trigger_agent id> --database <kqldb id>
prints the JSON array (the caller base64-encodes it as the ReflexEntities.json part).
"""

import argparse
import json
import uuid

NAMESPACE = uuid.UUID("2b0f5b55-7c1e-4d8e-9a17-a17a17a17020")
TEMPLATE_VERSION = "1.3.1"  # what the portal writes (2026-11-06)
# (rule name, KQL source name, query, seconds between queries). The query window equals the interval.
RULES = (
    ("rule_outage", "AQ-01 outage cluster", "let e = AlertWindowEnd(1m); AlertOutage(e - 1m, e)", 60),
    ("rule_tamper", "AQ-02 tamper event", "let e = AlertWindowEnd(1m); AlertTamper(e - 1m, e)", 60),
    ("rule_lowcredit", "AQ-03 low credit (one row per window)", "let e = AlertWindowEnd(1m); AlertLowCredit(e - 1m, e)", 60),
    ("rule_drop", "AQ-04 consumption drop", "let e = AlertWindowEnd(5m); AlertConsumptionDrop(e - 5m, e)", 300),
)
# pl_trigger_agent parameter <- field of the alert row
PARAMETERS = (("agent", "agent"), ("trigger", "trigger"), ("target", "target"), ("rule", "rule"), ("route", "route"),
              ("correlation_id", "alertKey"), ("data_time", "dataTime"))


def uid(name: str) -> str:
    return str(uuid.uuid5(NAMESPACE, name))


def _instance(template: str, steps: list[dict]) -> str:
    return json.dumps({"templateId": template, "templateVersion": TEMPLATE_VERSION, "steps": steps}, separators=(",", ":"))


def _parameter(name: str, field: str) -> dict:
    return {"type": "complex", "kind": "FabricItemParameter", "arguments": [
        {"name": "parameterName", "type": "string", "value": name},
        {"name": "parameterValue", "type": "complexArray", "values": [
            {"type": "complexReference", "kind": "EventFieldReference", "arguments": [{"name": "fieldName", "type": "string", "value": field}]}]},
        {"name": "parameterType", "type": "string", "value": "String"}]}


def build(workspace_id: str, pipeline_id: str, database_id: str, run: bool = True) -> list[dict]:
    container, action = uid("container"), uid("action:pl_trigger_agent")
    parent = {"targetUniqueIdentifier": container}
    entities = [
        {"uniqueIdentifier": container, "type": "container-v1", "payload": {"name": "AMA-17 alerts", "type": "kqlQueries"}},
        {"uniqueIdentifier": action, "type": "fabricItemAction-v1", "payload": {
            "name": "Run pl_trigger_agent", "fabricItem": {"itemId": pipeline_id, "workspaceId": workspace_id, "itemType": "Pipeline"},
            "jobType": "Pipeline", "parentContainer": parent}},
    ]
    for rule, source_name, query, seconds in RULES:
        source, event, rule_id = uid(f"source:{rule}"), uid(f"event:{rule}"), uid(f"rule:{rule}")
        entities.append({"uniqueIdentifier": source, "type": "kqlSource-v1", "payload": {
            "name": source_name, "runSettings": {"isStopped": not run, "executionIntervalInSeconds": seconds},
            "query": {"queryString": query},
            "eventhouseItem": {"itemId": database_id, "workspaceId": workspace_id, "itemType": "KustoDatabase"},
            "queryParameters": [], "parentContainer": parent}})
        entities.append({"uniqueIdentifier": event, "type": "timeSeriesView-v1", "payload": {
            "name": f"{source_name} alert", "parentContainer": parent, "definition": {"type": "Event", "instance": _instance("SourceEvent", [
                {"name": "SourceEventStep", "id": uid(f"step:source:{rule}"), "rows": [
                    {"name": "SourceSelector", "kind": "SourceReference", "arguments": [{"name": "entityId", "type": "string", "value": source}]}]}])}}})
        binding = [{"name": "workspaceId", "type": "string", "value": workspace_id}, {"name": "itemId", "type": "string", "value": pipeline_id},
                   {"name": "itemType", "type": "string", "value": "Pipeline"}, {"name": "jobType", "type": "string", "value": "Pipeline"},
                   {"name": "fabricJobConnectionDocumentId", "type": "string", "value": action},
                   {"name": "additionalInformation", "type": "array", "values": []},
                   {"name": "parameters", "type": "array", "values": [_parameter(n, f) for n, f in PARAMETERS]}]
        entities.append({"uniqueIdentifier": rule_id, "type": "timeSeriesView-v1", "payload": {
            "name": rule, "parentContainer": parent, "definition": {"type": "Rule", "instance": _instance("EventTrigger", [
                {"name": "FieldsDefaultsStep", "id": uid(f"step:fields:{rule}"), "rows": [
                    {"name": "EventSelector", "kind": "Event", "arguments": [
                        {"name": "event", "type": "complex", "kind": "EventReference", "arguments": [{"name": "entityId", "type": "string", "value": event}]}]}]},
                {"name": "EventDetectStep", "id": uid(f"step:detect:{rule}"), "rows": [{"name": "OnEveryValue", "kind": "OnEveryValue", "arguments": []}]},
                {"name": "ActStep", "id": uid(f"step:act:{rule}"), "rows": [{"name": "FabricItemBinding", "kind": "FabricItemInvocation", "arguments": binding}]}]),
                "settings": {"shouldRun": run, "shouldApplyRuleOnUpdate": False}}}})
    return entities


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--workspace", required=True)
    parser.add_argument("--pipeline", required=True)
    parser.add_argument("--database", required=True)
    parser.add_argument("--stopped", action="store_true", help="define the rules with shouldRun false")
    args = parser.parse_args()
    print(json.dumps(build(args.workspace, args.pipeline, args.database, run=not args.stopped), ensure_ascii=False))
