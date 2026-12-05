'use strict';
// preToolUse: enforce the PERMISSION LAYER of the harness.
const fs = require('node:fs');
const path = require('node:path');
const { ROOT, readEvent, respond, toolInfo, collectStrings, targetPaths, relToRoot, appendAudit } = require('./lib.cjs');
const { checkDeployCommands, checkIacContent, checkScriptContent } = require('./azure-tags.cjs');

const WRITE_TOOL = /edit|create|write|replace|patch|insert|delete|move|rename/i;
const SHELL_TOOL = /bash|powershell|terminal|shell|execute|run_in|command/i;
const SCRIPT_FILE = /\.(ps1|psm1|sh|bash)$/i;
// Shell constructs that write files. `2>&1` / `2>$null` (stream redirection) and `=>` / `->` are excluded.
const SHELL_WRITE = /\b(?:Set-Content|Add-Content|Out-File|New-Item|Copy-Item|Move-Item|Rename-Item|Tee-Object|tee|cp|mv|copy|move|robocopy|xcopy)\b|WriteAll(?:Text|Lines|Bytes)|sed\s+-i|(?<![0-9&>=-])>{1,2}(?![&>=])/i;
const STEP_FILE_IN_SHELL = /specs[\\/][^\\/\s'"]+[\\/]0[2-8]-[^\\/\s'"]+\.md/gi;

const SECRET_PATTERNS = [
  [/-----BEGIN [A-Z ]*PRIVATE KEY-----/, 'a private key'],
  [/AccountKey=[A-Za-z0-9+/=]{20,}/, 'a storage account key'],
  [/SharedAccessSignature=|[?&]sig=[A-Za-z0-9%+/=]{20,}/, 'a SAS token'],
  [/\b(?:ghp|gho|ghu|ghs|github_pat)_[A-Za-z0-9_]{20,}/, 'a GitHub token'],
  [/\bAKIA[0-9A-Z]{16}\b/, 'an AWS access key'],
  [/\bsk-[A-Za-z0-9]{20,}/, 'an API key'],
  [/(?:password|passwd|pwd|secret|api[_-]?key)\s*["']?\s*[:=]\s*["'][^"'\s]{8,}["']/i, 'a password / API key literal'],
];

let currentEvent = {};

function deny(reason) {
  const message = `[harness guard] ${reason}`;
  try { appendAudit(currentEvent, { hook: 'preToolUse', decision: 'deny', reason: message }); } catch { /* never block on logging */ }
  respond({ permissionDecision: 'deny', permissionDecisionReason: message });
  process.exit(0);
}

function checkStepOrder(rels) {
  for (const rel of rels) {
    const m = rel.match(/^specs\/([^/]+)\/(0([2-8]))-[^/]+\.md$/);
    if (!m) continue;
    const dir = path.join(ROOT, 'specs', m[1]);
    const prevNo = `0${Number(m[3]) - 1}-`;
    const prev = fs.existsSync(dir) ? fs.readdirSync(dir).find((f) => f.startsWith(prevNo) && f.endsWith('.md')) : undefined;
    const filled = prev && fs.readFileSync(path.join(dir, prev), 'utf8').trim().length > 0;
    if (!filled) deny(`8-step order violation. Complete ${prev || prevNo + '*.md'} before writing ${path.posix.basename(rel)}.`);
  }
}

function checkSecrets(args) {
  const bodies = collectStrings(args, (k) => /content|text|new_?str|newString|patch|input|code|body|value/i.test(k));
  for (const body of bodies) {
    for (const [re, label] of SECRET_PATTERNS) {
      if (re.test(body)) deny(`You are about to write a string that looks like ${label}. Use Key Vault or a managed identity.`);
    }
  }
}

function checkShell(args, cwd) {
  const cmd = collectStrings(args, (k) => /command|cmd|script|input/i.test(k)).join('\n');
  if (!cmd) return;
  if (/\bgit\s+push\b[^\n]*(?:\s-f\b|--force)/.test(cmd)) deny('git push --force is not allowed.');
  if (/\bgit\s+add\b[^\n]*(?:\s-f\b|--force)/.test(cmd)) deny('git add --force is not allowed because it ignores .gitignore (prevents secrets and local artifacts from leaking into the public repository).');
  // The 8-step order applies to shell writes too.
  if (SHELL_WRITE.test(cmd)) {
    checkStepOrder([...cmd.matchAll(STEP_FILE_IN_SHELL)].map((m) => relToRoot(path.resolve(cwd, m[0]))));
  }
  // Scripts executed from the shell are checked for untagged deployments, because the hook cannot see inside them.
  for (const m of cmd.matchAll(/[^\s'"&|;()]+\.(?:ps1|sh|bash)\b/gi)) {
    const abs = path.resolve(cwd, m[0]);
    if (!abs.startsWith(ROOT) || !fs.existsSync(abs)) continue;
    const reason = checkScriptContent(abs, fs.readFileSync(abs, 'utf8'), ROOT);
    if (reason) deny(`Required Azure tag rule violation — ${reason}`);
  }
}

function firstString(args, keyRe) {
  return collectStrings(args, (k) => keyRe.test(k))[0];
}

// The file content after the write (full content, or old/new string replacement), or undefined.
function resultingText(args, abs) {
  const full = firstString(args, /^(file_?text|content|contents)$/i);
  if (full !== undefined) return full;
  const oldStr = firstString(args, /^old_?str(ing)?$/i);
  const newStr = firstString(args, /^new_?str(ing)?$/i);
  if (oldStr === undefined || newStr === undefined || !fs.existsSync(abs)) return undefined;
  return fs.readFileSync(abs, 'utf8').replace(oldStr, () => newStr);
}

// Simulate the write and check IaC files (every tracked resource has tags) and scripts (deployments are tagged).
function checkIacWrite(args, cwd) {
  const paths = targetPaths(args).filter((p) => /\.(bicep|tf|json)$/i.test(p) || SCRIPT_FILE.test(p));
  if (paths.length !== 1) return;
  const abs = path.isAbsolute(paths[0]) ? paths[0] : path.resolve(cwd, paths[0]);
  const text = resultingText(args, abs);
  if (text === undefined) return;
  const reason = SCRIPT_FILE.test(abs) ? checkScriptContent(abs, text, ROOT) : checkIacContent(abs, text);
  if (reason) deny(`Required Azure tag rule violation — ${reason}`);
}

try {
  const event = readEvent();
  currentEvent = event;
  const { name, args } = toolInfo(event);
  const cwd = typeof event.cwd === 'string' && event.cwd ? event.cwd : ROOT;
  if (WRITE_TOOL.test(name)) {
    const rels = targetPaths(args).map(relToRoot);
    checkStepOrder(rels);
    checkSecrets(args);
    checkIacWrite(args, cwd);
  } else {
    // Shell tools: inspect the command; other tools (e.g. MCP): inspect every string argument.
    const keyTest = SHELL_TOOL.test(name) ? (k) => /command|cmd|script|input/i.test(k) : () => true;
    const reason = checkDeployCommands(collectStrings(args, keyTest).join('\n'), cwd);
    if (reason) deny(`Required Azure tag rule violation — ${reason}`);
  }
  if (SHELL_TOOL.test(name)) checkShell(args, cwd);
  respond({});
} catch (err) {
  // A guard bug must not block all work; fall through to the normal permission flow.
  process.stderr.write(`[harness guard] internal error: ${err && err.message}\n`);
  respond({});
}
