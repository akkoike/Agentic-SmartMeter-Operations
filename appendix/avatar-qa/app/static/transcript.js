// Conversation of one session (Start to End) as text (Markdown headings), for the "Download conversation" button.
// Kept in the browser only: nothing is stored on the server. Loaded before app.js; also usable from Node for tests.
'use strict';

(function (root) {
  function stamp(date) {
    return date.toISOString().replace(/\.\d{3}Z$/, 'Z');
  }

  function formatConversation(entries, startedAt, endedAt) {
    const lines = [
      '# AMA-17 Guide Avatar conversation',
      '',
      `- Started: ${stamp(startedAt)}`,
      `- Ended: ${stamp(endedAt)}`,
      '',
    ];
    for (const entry of entries) {
      lines.push(`## ${entry.role === 'user' ? 'You' : 'Avatar'} (${stamp(entry.at)})`, '', entry.text, '');
    }
    return lines.join('\n');
  }

  function fileName(startedAt) {
    return `avatar-conversation-${stamp(startedAt).replace(/[-:]/g, '').replace('T', '-').replace('Z', '')}Z.txt`;
  }

  const api = { formatConversation, fileName };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else root.Transcript = api;
}(typeof window !== 'undefined' ? window : globalThis));
