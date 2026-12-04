'use strict';
// Summarize the task table in 06-tasks.md: progress per phase, next actionable tasks, blocked tasks.
const fs = require('node:fs');
const path = require('node:path');

// Canonical status labels, each with the prefixes it accepts (English first; Japanese kept for compatibility).
const STATES = [
  ['done', /^(?:done|完了)/i],
  ['in progress', /^(?:in[ -]progress|作業中)/i],
  ['blocked', /^(?:blocked|ブロック)/i],
  ['not started', /^(?:not[ -]started|todo|未着手)/i],
];
const COLUMNS = {
  id: /^ID$/,
  phase: /^(?:phase|フェーズ)$/i,
  task: /^(?:task|タスク)$/i,
  deps: /^(?:depends on|dependencies|dependency|deps|prerequisites|依存)$/i,
  state: /^(?:status|state|状態)$/i,
};

function columnIndex(cols, re) {
  return cols.findIndex((c) => re.test(c));
}

function cells(line) {
  return line.trim().replace(/^\|/, '').replace(/\|$/, '').split('|').map((c) => c.trim());
}

function parseTasks(text) {
  const lines = text.split(/\r?\n/);
  const tasks = [];
  for (let i = 0; i < lines.length; i++) {
    const head = lines[i];
    if (!/^\s*\|/.test(head)) continue;
    const cols = cells(head);
    const idx = Object.fromEntries(Object.entries(COLUMNS).map(([k, re]) => [k, columnIndex(cols, re)]));
    if (idx.id < 0 || idx.state < 0) continue;
    for (i += 2; i < lines.length && /^\s*\|/.test(lines[i]); i++) {
      const c = cells(lines[i]);
      const id = c[idx.id];
      if (!id) continue;
      const rawState = c[idx.state] || '';
      tasks.push({
        id,
        phase: idx.phase >= 0 ? c[idx.phase] || '-' : '-',
        task: idx.task >= 0 ? c[idx.task] || '' : '',
        deps: idx.deps >= 0 ? (c[idx.deps] || '').split(/[、,\s]+/).filter((d) => d && d !== '-' && !/^(?:none|なし)$/i.test(d)) : [],
        state: (STATES.find(([, re]) => re.test(rawState)) || ['not started'])[0],
      });
    }
  }
  return tasks;
}

function summarize(tasks) {
  const done = new Set(tasks.filter((t) => t.state === 'done').map((t) => t.id));
  const phases = new Map();
  for (const t of tasks) {
    const p = phases.get(t.phase) || { done: 0, total: 0 };
    p.total += 1;
    if (t.state === 'done') p.done += 1;
    phases.set(t.phase, p);
  }
  const inProgress = tasks.filter((t) => t.state === 'in progress');
  const next = tasks.filter((t) => t.state === 'not started' && t.deps.every((d) => done.has(d)));
  const blocked = tasks.filter((t) => t.state === 'blocked');
  return { total: tasks.length, done: done.size, phases, inProgress, next, blocked };
}

function format(s, max = 3) {
  if (!s.total) return ['  Tasks: no task table in 06-tasks.md'];
  const label = (t) => `${t.id} (${t.phase}) ${t.task}`;
  const phaseText = [...s.phases].map(([p, v]) => `${p}=${v.done}/${v.total}`).join(', ');
  const lines = [`  Tasks: done ${s.done}/${s.total} (by phase: ${phaseText})`];
  if (s.inProgress.length) lines.push(`  In progress: ${s.inProgress.slice(0, max).map(label).join(' / ')}`);
  lines.push(`  Ready to start: ${s.next.length ? s.next.slice(0, max).map(label).join(' / ') : 'none'}`);
  if (s.blocked.length) lines.push(`  Blocked: ${s.blocked.map(label).join(' / ')}`);
  return lines;
}

function summarizeFile(file, max) {
  const text = fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : '';
  return format(summarize(parseTasks(text)), max);
}

module.exports = { parseTasks, summarize, summarizeFile };

if (require.main === module) {
  const file = process.argv[2] || path.join('specs', '001-loss-reduction', '06-tasks.md');
  process.stdout.write(summarizeFile(file, Infinity).join('\n') + '\n');
}
