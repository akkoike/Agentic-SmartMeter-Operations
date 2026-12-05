'use strict';
// postToolUse: append an audit record for every executed tool call. Denied calls are recorded by guard.cjs.
const { readEvent, respond, appendAudit } = require('./lib.cjs');

try {
  appendAudit(readEvent(), { hook: 'postToolUse', decision: 'executed' });
} catch (err) {
  process.stderr.write(`[harness audit] ${err && err.message}\n`);
}
respond({});
