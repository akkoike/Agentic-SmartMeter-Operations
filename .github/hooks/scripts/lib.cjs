'use strict';
// Shared helpers for the harness hooks.
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.resolve(__dirname, '..', '..', '..');

function readEvent() {
  try {
    const raw = fs.readFileSync(0, 'utf8');
    return raw.trim() ? JSON.parse(raw) : {};
  } catch {
    return {};
  }
}

function respond(obj) {
  process.stdout.write(JSON.stringify(obj || {}));
}

// Accept both camelCase (Copilot) and snake_case (VS Code compatible) payloads.
function toolInfo(event) {
  const name = String(event.toolName ?? event.tool_name ?? '');
  let args = event.toolArgs ?? event.tool_input ?? {};
  if (typeof args === 'string') {
    try { args = JSON.parse(args); } catch { args = { input: args }; }
  }
  return { name, args: args && typeof args === 'object' ? args : {} };
}

// Collect string values whose key matches the predicate (recursive).
function collectStrings(obj, keyTest, out = []) {
  if (!obj || typeof obj !== 'object') return out;
  for (const [k, v] of Object.entries(obj)) {
    if (typeof v === 'string' && keyTest(k)) out.push(v);
    else if (Array.isArray(v) && keyTest(k)) v.forEach((x) => typeof x === 'string' && out.push(x));
    else if (v && typeof v === 'object') collectStrings(v, keyTest, out);
  }
  return out;
}

function targetPaths(args) {
  const paths = collectStrings(args, (k) => /path|file|uri|target|dest/i.test(k) && !/content|text/i.test(k));
  for (const patch of collectStrings(args, (k) => /patch|input/i.test(k))) {
    for (const m of patch.matchAll(/^\*\*\* (?:Add|Update|Delete) File: (.+)$/gm)) paths.push(m[1].trim());
  }
  return paths.map((p) => {
    let s = p.replace(/^file:\/\/\/?/i, '');
    try { s = decodeURIComponent(s); } catch { /* keep as-is */ }
    return s;
  });
}

function relToRoot(p) {
  const abs = path.isAbsolute(p) ? p : path.resolve(ROOT, p);
  return path.relative(ROOT, abs).split(path.sep).join('/');
}

// Append one record to the harness audit log (no tool arguments or results, to avoid logging sensitive data).
function appendAudit(event, fields) {
  const { name, args } = toolInfo(event);
  const record = {
    ts: new Date().toISOString(),
    session: event.sessionId ?? event.session_id ?? null,
    agent: event.agentType ?? event.agent_type ?? null,
    tool: name,
    paths: [...new Set(targetPaths(args).map(relToRoot))].filter((p) => !p.startsWith('..')),
    ...fields,
  };
  const dir = path.join(ROOT, '.github', 'hooks', 'logs');
  fs.mkdirSync(dir, { recursive: true });
  fs.appendFileSync(path.join(dir, 'audit.jsonl'), JSON.stringify(record) + '\n');
}

module.exports = { ROOT, readEvent, respond, toolInfo, collectStrings, targetPaths, relToRoot, appendAudit };
