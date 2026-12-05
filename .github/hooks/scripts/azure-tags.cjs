'use strict';
// Enforces required Azure tags (SecurityControl=Ignore, CostControl=Ignore) on control-plane deployments.
const fs = require('node:fs');
const path = require('node:path');

const REQUIRED_TAGS = { SecurityControl: 'Ignore', CostControl: 'Ignore' };
const TAG_HINT = 'SecurityControl=Ignore and CostControl=Ignore';

// `az <group> create` commands that do not accept --tags (data plane, child/proxy resources, template deployments).
const AZ_EXEMPT = [
  'account', 'ad', 'bicep', 'boards', 'cloud', 'config', 'devops', 'extension', 'lock', 'pipelines',
  'policy', 'repos', 'rest', 'role', 'tag',
  'keyvault secret', 'keyvault key', 'keyvault certificate', 'keyvault role',
  'storage container', 'storage blob', 'storage share', 'storage file', 'storage fs', 'storage queue',
  'storage table', 'storage entity', 'storage message', 'storage directory',
  'monitor diagnostic-settings', 'network nsg rule', 'network vnet subnet', 'network lb rule',
  'network lb probe', 'network lb address-pool', 'network private-endpoint dns-zone-group',
  'network dns record-set', 'network private-dns record-set', 'identity federated-credential',
  'webapp config', 'webapp deployment', 'functionapp config', 'functionapp deployment',
  // Child resources whose create commands have no --tags option.
  'eventhubs eventhub', 'eventhubs namespace authorization-rule', 'eventhubs namespace network-rule-set',
  'cognitiveservices account deployment', 'apim api', 'apim product', 'apim nv',
  'monitor log-analytics workspace table',
];
const PS_EXEMPT = /^New-Az(?:RoleAssignment|RoleDefinition|AD\w*|Storage(?:Context|Container|Blob|Share|Queue|Table|Directory|File)\w*|DiagnosticSetting\w*|Policy\w*|ResourceLock|Tag|\w*Config|\w*Object|\w*Context|\w*Credential)$/i;
const SKIP_DIRS = new Set(['.git', 'node_modules', '.terraform', 'docs', '.venv', 'venv', 'bin', 'obj']);

function tagValues(text, key) {
  const re = new RegExp(`(?<![A-Za-z0-9_])["']?${key}["']?\\s*[=:]\\s*["']?([A-Za-z0-9_-]*)`, 'gi');
  return [...text.matchAll(re)].map((m) => m[1]);
}

function missingTags(text) {
  return Object.entries(REQUIRED_TAGS)
    .filter(([k, v]) => !tagValues(text, k).includes(v))
    .map(([k, v]) => `${k}=${v}`);
}

// Split shell text into individual commands, keeping quoted strings and {...}/(...) groups intact.
function splitCommands(text) {
  const s = text.replace(/[`\\]\r?\n/g, ' ');
  const out = [];
  let cur = '';
  let depth = 0;
  let quote = null;
  for (let i = 0; i < s.length; i++) {
    const c = s[i];
    if (quote) { cur += c; if (c === quote) quote = null; continue; }
    if (c === '"' || c === "'") { quote = c; cur += c; continue; }
    if (c === '{' || c === '(') depth++;
    if (c === '}' || c === ')') depth = Math.max(0, depth - 1);
    if (depth === 0 && (c === '\n' || c === ';' || c === '|' || (c === '&' && s[i + 1] === '&'))) {
      out.push(cur);
      cur = '';
      if (c === '&') i++;
      continue;
    }
    cur += c;
  }
  out.push(cur);
  return out.map((x) => x.trim().replace(/^(?:&\s*|sudo\s+)/, '')).filter(Boolean);
}

function tokenize(seg) {
  const out = [];
  const re = /"([^"]*)"|'([^']*)'|(\S+)/g;
  let m;
  while ((m = re.exec(seg))) out.push(m[1] ?? m[2] ?? m[3]);
  return out;
}

function optValue(tokens, names) {
  const lower = names.map((n) => n.toLowerCase());
  for (let i = 0; i < tokens.length; i++) {
    const t = tokens[i].toLowerCase();
    if (lower.includes(t)) return tokens[i + 1];
    const eq = lower.find((n) => t.startsWith(n + '=') || t.startsWith(n + ':'));
    if (eq) return tokens[i].slice(eq.length + 1);
  }
  return undefined;
}

function blockBody(text, from) {
  const start = text.indexOf('{', from);
  if (start < 0) return '';
  let depth = 0;
  for (let i = start; i < text.length; i++) {
    if (text[i] === '{') depth++;
    else if (text[i] === '}' && --depth === 0) return text.slice(start, i + 1);
  }
  return text.slice(start);
}

// Tracked (taggable) resources are those that declare a location; each of them must declare tags.
// Microsoft.Authorization/* (policy and role assignments) take no tags; a Modify policy assignment still needs a
// location for its managed identity.
function untaggedResources(file, text) {
  const result = [];
  if (/\.bicep$/i.test(file)) {
    for (const m of text.matchAll(/^\s*resource\s+(\w+)\s+'([^']+)'\s+(existing\s+)?=/gm)) {
      if (m[3] || /^Microsoft\.Authorization\//i.test(m[2])) continue;
      const body = blockBody(text, m.index + m[0].length);
      if (/^\s*location\s*:/m.test(body) && !/^\s*tags\s*:/m.test(body)) result.push(`${m[1]} (${m[2]})`);
    }
  } else if (/\.tf$/i.test(file)) {
    for (const m of text.matchAll(/^\s*resource\s+"(\w+)"\s+"([^"]+)"\s*\{/gm)) {
      const body = blockBody(text, m.index);
      if (/^\s*location\s*=/m.test(body) && !/^\s*tags\s*=/m.test(body)) result.push(`${m[1]}.${m[2]}`);
    }
  } else if (/\.json$/i.test(file) && /deploymentTemplate\.json/i.test(text)) {
    let doc;
    try { doc = JSON.parse(text); } catch { return result; }
    const walk = (resources) => {
      const list = Array.isArray(resources) ? resources : resources && typeof resources === 'object' ? Object.values(resources) : [];
      for (const r of list) {
        if (!r || typeof r !== 'object' || r.existing) continue;
        if ('location' in r && !('tags' in r)) result.push(`${r.name ?? '?'} (${r.type ?? '?'})`);
        if (r.resources) walk(r.resources);
      }
    };
    walk(doc.resources);
  }
  return result;
}

function isIacFile(file, text) {
  if (/\.(bicep|bicepparam|tf|tfvars)$/i.test(file)) return true;
  return /\.json$/i.test(file) && /deployment(Template|Parameters)\.json/i.test(text);
}

function walkIac(dir, out = []) {
  if (!fs.existsSync(dir) || !fs.statSync(dir).isDirectory()) return out;
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) { if (!SKIP_DIRS.has(e.name)) walkIac(p, out); continue; }
    if (!/\.(bicep|bicepparam|tf|tfvars|json)$/i.test(e.name)) continue;
    const text = fs.readFileSync(p, 'utf8');
    if (isIacFile(p, text)) out.push({ file: p, text });
  }
  return out;
}

function checkIacDir(dir, label) {
  const files = walkIac(dir);
  if (!files.length) return `${label}: no IaC files found in ${dir}, so the tags (${TAG_HINT}) cannot be verified.`;
  const untagged = files.flatMap(({ file, text }) => untaggedResources(file, text).map((r) => `${path.basename(file)}: ${r}`));
  const missing = missingTags(files.map((f) => f.text).join('\n'));
  const problems = [];
  if (missing.length) problems.push(`tag definitions are missing (${missing.join(', ')})`);
  if (untagged.length) problems.push(`resources without tags: ${untagged.slice(0, 5).join(' / ')}${untagged.length > 5 ? ` and ${untagged.length - 5} more` : ''}`);
  return problems.length ? `${label}: ${problems.join('. ')}. Add ${TAG_HINT} to every resource that has a location.` : null;
}

function checkTemplateDeploy(tokens, cwd, label, opts = {}) {
  if (optValue(tokens, ['--template-uri', '-u', '--template-spec', '-s', '-TemplateUri', '-TemplateSpecId'])) {
    return `${label}: remote templates cannot be used because their tags (${TAG_HINT}) cannot be verified. Specify a local IaC file.`;
  }
  let file = optValue(tokens, ['--template-file', '-f', '-TemplateFile']);
  if (!file) return `${label}: the template file cannot be identified, so the tags (${TAG_HINT}) cannot be verified.`;
  if (opts.scriptDir) file = file.replace(/\$\{?PSScriptRoot\}?/gi, opts.scriptDir);
  // Inside a script the path may be a variable; fall back to the repository's IaC folder.
  if (file.includes('$')) return checkIacDir(path.resolve(cwd, 'infra'), label);
  return checkIacDir(path.dirname(path.resolve(cwd, file)), label);
}

function azdInfraDir(cwd) {
  const yml = path.join(cwd, 'azure.yaml');
  const text = fs.existsSync(yml) ? fs.readFileSync(yml, 'utf8') : '';
  // Read the indented block under "infra:" line by line (a single regex here backtracks badly, CodeQL js/redos).
  const lines = text.split(/\r?\n/);
  const start = lines.findIndex((l) => /^infra:[ \t]*$/.test(l));
  let dir;
  for (const line of start < 0 ? [] : lines.slice(start + 1)) {
    if (!/^[ \t]/.test(line)) break;
    const m = line.match(/^[ \t]+path:[ \t]*["']?([^"'\s]+)/);
    if (m) { dir = m[1]; break; }
  }
  return path.resolve(cwd, dir || 'infra');
}

// opts.tagContext: extra text (e.g. the whole script) where a tag variable may be defined.
function checkCommand(seg, cwd, opts = {}) {
  const tokens = tokenize(seg);
  if (!tokens.length) return null;
  const cmd = path.basename(tokens[0]).replace(/\.(cmd|exe|ps1)$/i, '').toLowerCase();
  const positional = [];
  for (const t of tokens.slice(1)) { if (t.startsWith('-')) break; positional.push(t.toLowerCase()); }
  const tagText = `${seg}\n${opts.tagContext || ''}`;

  if (cmd === 'az') {
    // `az group update --tags` replaces every tag, so it must keep the required ones.
    if (positional.join(' ') === 'group update' && /(?:^|\s)--tags(?:\s|=|$)/.test(seg)) {
      const missing = missingTags(tagText);
      return missing.length ? `az group update --tags replaces the existing tags. Include ${missing.join(', ')}.` : null;
    }
    const ci = positional.indexOf('create');
    if (ci < 0) return null;
    const group = positional.slice(0, ci).join(' ');
    if (/^(deployment|stack)\b/.test(group)) return checkTemplateDeploy(tokens, cwd, `az ${group} create`, opts);
    if (AZ_EXEMPT.some((p) => group === p || group.startsWith(p + ' '))) return null;
    if (!/(?:^|\s)--tags(?:\s|=|$)/.test(seg)) return `az ${group} create has no --tags. Add --tags SecurityControl=Ignore CostControl=Ignore.`;
    const missing = missingTags(tagText);
    return missing.length ? `--tags of az ${group} create is missing ${missing.join(', ')}.` : null;
  }
  if (cmd === 'azd' && ['up', 'provision'].includes(positional[0])) {
    return checkIacDir(azdInfraDir(cwd), `azd ${positional[0]}`);
  }
  if (cmd === 'terraform' && tokens.slice(1).some((t) => t === 'apply')) {
    const chdir = optValue(tokens, ['-chdir']);
    return checkIacDir(path.resolve(cwd, chdir || '.'), 'terraform apply');
  }
  if (/^new-az\w+$/.test(cmd)) {
    const name = path.basename(tokens[0]);
    if (/Deployment$/i.test(name)) return checkTemplateDeploy(tokens, cwd, name, opts);
    if (PS_EXEMPT.test(name)) return null;
    if (!/(?:^|\s)-Tags?(?:\s|:|$)/i.test(seg)) return `${name} has no -Tag. Add -Tag @{SecurityControl='Ignore'; CostControl='Ignore'}.`;
    const missing = missingTags(tagText);
    return missing.length ? `-Tag of ${name} is missing ${missing.join(', ')}.` : null;
  }
  return null;
}

// Returns a deny reason, or null when the text contains no non-compliant control-plane deployment.
function checkDeployCommands(text, cwd, opts = {}) {
  for (const seg of splitCommands(text)) {
    const reason = checkCommand(seg, cwd, opts);
    if (reason) return reason;
  }
  return null;
}

// Checks a shell script (written or executed) as a whole: tags may be defined in a variable elsewhere in it.
function checkScriptContent(file, text, cwd) {
  const reason = checkDeployCommands(text, cwd, { tagContext: text, scriptDir: path.dirname(file) });
  return reason ? `${path.basename(file)}: ${reason}` : null;
}

// Returns a deny reason when the resulting IaC file content declares a tracked resource without tags.
function checkIacContent(file, text) {
  const untagged = untaggedResources(file, text);
  if (!untagged.length) return null;
  return `${path.basename(file)} has resources without tags: ${untagged.slice(0, 5).join(' / ')}. Add tags that include ${TAG_HINT}.`;
}

module.exports = { checkDeployCommands, checkIacContent, checkScriptContent, missingTags };
