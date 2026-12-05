// Browser side of the avatar Q&A agent.
// Mic audio -> this page's server (WebSocket) -> Voice Live. Avatar video and voice -> WebRTC directly from Azure.
'use strict';

const ICE_GATHER_TIMEOUT_MS = 8000;
const RETRY_DELAY_S = 35;
const MAX_RETRIES = 2;
const BUSY_MESSAGE = 'The avatar service is busy right now and could not start the avatar. '
  + 'Wait about a minute, or choose another avatar, and press Start again.';

const ui = {
  avatar: document.getElementById('avatar'),
  avatarSelect: document.getElementById('avatarSelect'),
  voiceSelect: document.getElementById('voiceSelect'),
  start: document.getElementById('start'),
  mic: document.getElementById('mic'),
  stop: document.getElementById('stop'),
  download: document.getElementById('download'),
  status: document.getElementById('status'),
  log: document.getElementById('log'),
  sources: document.getElementById('sources'),
};

let ws = null;
let pc = null;
let audioContext = null;
let micStream = null;
let micMuted = false;
let retryCount = 0;
let retryTimer = null;
// Questions and answers of the current session (Start to End), kept in this page only for the download.
let conversation = [];
let sessionStartedAt = null;
let sessionEndedAt = null;

function setStatus(text) { ui.status.textContent = text; }

function downloadConversation() {
  if (!conversation.length || !sessionStartedAt) return;
  const text = Transcript.formatConversation(conversation, sessionStartedAt, sessionEndedAt || new Date());
  // BOM so that Notepad and Excel read the UTF-8 text (Japanese, Hindi) correctly.
  const url = URL.createObjectURL(new Blob(['\uFEFF', text], { type: 'text/plain;charset=utf-8' }));
  const link = document.createElement('a');
  link.href = url;
  link.download = Transcript.fileName(sessionStartedAt);
  link.style.display = 'none';
  document.body.append(link);  // some browsers ignore the file name of a link that is not in the page
  link.click();
  link.remove();
  setTimeout(() => URL.revokeObjectURL(url), 60000);  // keep it while a "Save as" dialog is open
}

function addLog(role, text) {
  const li = document.createElement('li');
  li.className = role;
  const who = document.createElement('span');
  who.className = 'who';
  who.textContent = role === 'user' ? 'You' : role === 'assistant' ? 'Avatar' : 'System';
  li.append(who, document.createTextNode(text));
  ui.log.append(li);
  ui.log.scrollTop = ui.log.scrollHeight;
}

function showSources(items) {
  ui.sources.replaceChildren(...items.map((s) => {
    const li = document.createElement('li');
    li.textContent = s.section ? `${s.source} — ${s.section}` : s.source;
    return li;
  }));
}

function setChoicesEnabled(enabled) {
  ui.avatarSelect.disabled = !enabled;
  ui.voiceSelect.disabled = !enabled;
}

function fillSelect(select, items, selected) {
  select.replaceChildren(...items.map((item) => {
    const option = document.createElement('option');
    option.value = item.id;
    option.textContent = item.label;
    option.selected = item.id === selected;
    return option;
  }));
}

async function loadOptions() {
  try {
    const response = await fetch('api/options', { credentials: 'same-origin' });
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    const options = await response.json();
    fillSelect(ui.avatarSelect, options.avatars, options.defaultAvatar);
    fillSelect(ui.voiceSelect, options.voices, options.defaultVoice);
    setChoicesEnabled(true);
    ui.start.disabled = false;
  } catch (err) {
    addLog('error', `Could not load the avatar and voice choices (${err.message}). Reload the page.`);
  }
}

function send(message) {
  if (ws && ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(message));
}

function toBase64(buffer) {
  const bytes = new Uint8Array(buffer);
  let binary = '';
  for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(binary);
}

async function connectAvatar(iceServers) {
  pc = new RTCPeerConnection({ iceServers });
  pc.ontrack = (event) => {
    const el = document.createElement(event.track.kind);
    el.autoplay = true;
    el.playsInline = true;
    el.srcObject = event.streams[0];
    if (event.track.kind === 'video') {
      ui.avatar.replaceChildren(el);
    } else {
      el.style.display = 'none';
      document.body.append(el);
    }
  };
  pc.oniceconnectionstatechange = () => {
    if (pc && ['failed', 'disconnected'].includes(pc.iceConnectionState)) addLog('error', `Avatar connection ${pc.iceConnectionState}.`);
  };
  pc.addTransceiver('video', { direction: 'sendrecv' });
  pc.addTransceiver('audio', { direction: 'sendrecv' });
  pc.createDataChannel('eventChannel');

  const gathered = new Promise((resolve) => {
    pc.onicecandidate = (e) => { if (!e.candidate) resolve(); };
    setTimeout(resolve, ICE_GATHER_TIMEOUT_MS);
  });
  await pc.setLocalDescription(await pc.createOffer());
  await gathered;
  send({ type: 'avatar_offer', clientSdp: btoa(JSON.stringify(pc.localDescription)) });
}

async function startMic() {
  micStream = await navigator.mediaDevices.getUserMedia({
    audio: { channelCount: 1, echoCancellation: true, noiseSuppression: true },
  });
  audioContext = new AudioContext({ sampleRate: 24000 });
  await audioContext.audioWorklet.addModule('pcm-worklet.js');
  const node = new AudioWorkletNode(audioContext, 'pcm16-processor');
  // While muted, send silence instead of nothing: the service keeps a steady input stream (its echo cancellation and
  // turn handling follow it), so the avatar still speaks, but no speech of the visitor reaches it.
  node.port.onmessage = (e) => send({ type: 'audio', data: toBase64(micMuted ? new ArrayBuffer(e.data.byteLength) : e.data) });
  audioContext.createMediaStreamSource(micStream).connect(node);
}

async function handleMessage(msg) {
  switch (msg.type) {
    case 'session_ready':
      setStatus('Connecting the avatar...');
      await connectAvatar(msg.iceServers || []);
      break;
    case 'avatar_answer':
      await pc.setRemoteDescription(JSON.parse(atob(msg.serverSdp)));
      setStatus('Listening. Ask a question.');
      break;
    case 'speech_started':
      setStatus('Listening...');
      break;
    case 'transcript':
      addLog(msg.role, msg.text);
      if (msg.role === 'user' || msg.role === 'assistant') conversation.push({ role: msg.role, text: msg.text, at: new Date() });
      if (msg.role === 'assistant') setStatus('Listening. Ask a question.');
      break;
    case 'sources':
      showSources(msg.items || []);
      setStatus('Looking up the project documents...');
      break;
    case 'error':
      if (msg.code === 'avatar_busy') {
        scheduleRetry();
        break;
      }
      addLog('error', msg.message);
      if (!pc) stop();
      break;
    case 'session_closed':
      stop();
      break;
  }
}

function retryOrGiveUp() {
  if (retryCount >= MAX_RETRIES) {
    addLog('error', BUSY_MESSAGE);
    stop();
    return false;
  }
  retryCount += 1;
  return true;
}

// The avatar service has no free capacity right now ("resource exhausted"). Each attempt is a new avatar
// connection, and a resource allows 2 new connections per minute, so wait RETRY_DELAY_S between attempts.
function scheduleRetry() {
  teardown();
  ui.mic.disabled = true;
  if (!retryOrGiveUp()) return;
  if (retryCount === 1) addLog('system', 'The avatar service is busy right now. Retrying automatically...');
  let left = RETRY_DELAY_S;
  const tick = () => setStatus(`Avatar service busy. Retrying in ${left}s (attempt ${retryCount} of ${MAX_RETRIES})...`);
  tick();
  retryTimer = setInterval(() => {
    left -= 1;
    if (left > 0) { tick(); return; }
    clearInterval(retryTimer);
    retryTimer = null;
    start(true);
  }, 1000);
}

async function start(isRetry = false) {
  if (isRetry !== true) {
    retryCount = 0;
    conversation = [];  // a new session: only its own questions and answers can be downloaded
    sessionStartedAt = new Date();
    sessionEndedAt = null;
  }
  ui.start.disabled = true;
  ui.stop.disabled = false;
  ui.download.disabled = true;
  setChoicesEnabled(false);
  setStatus('Waiting for microphone permission...');
  try {
    await startMic();
    ui.mic.disabled = false;
  } catch (err) {
    addLog('error', `Microphone is not available (${err.name || err}). Allow the microphone and press Start again.`);
    stop();
    return;
  }
  setStatus(isRetry === true ? `Reconnecting (attempt ${retryCount} of ${MAX_RETRIES})...` : 'Starting the session...');
  ws = new WebSocket(`${location.protocol === 'https:' ? 'wss' : 'ws'}://${location.host}/ws`);
  ws.onopen = () => send({ type: 'start', avatar: ui.avatarSelect.value, voice: ui.voiceSelect.value });
  ws.onmessage = (e) => handleMessage(JSON.parse(e.data)).catch((err) => addLog('error', String(err)));
  ws.onclose = () => stop();
}

// Releases the session, the avatar connection and the microphone, but keeps the screen state.
function teardown() {
  if (ws) { send({ type: 'stop' }); ws.onclose = null; ws.onmessage = null; ws.close(); ws = null; }
  if (pc) { pc.close(); pc = null; }
  if (micStream) { micStream.getTracks().forEach((t) => t.stop()); micStream = null; }
  if (audioContext) { audioContext.close(); audioContext = null; }
  document.querySelectorAll('body > audio').forEach((el) => el.remove());
}

function stop() {
  if (retryTimer) { clearInterval(retryTimer); retryTimer = null; }
  retryCount = 0;
  teardown();
  ui.start.disabled = false;
  ui.mic.disabled = true;
  ui.stop.disabled = true;
  if (sessionStartedAt && !sessionEndedAt) sessionEndedAt = new Date();
  ui.download.disabled = conversation.length === 0;
  setChoicesEnabled(true);
  micMuted = false;
  ui.mic.textContent = 'Mute mic';
  setStatus('Idle');
}

ui.start.addEventListener('click', () => start());
loadOptions();
ui.stop.addEventListener('click', stop);
ui.download.addEventListener('click', downloadConversation);
ui.mic.addEventListener('click', () => {
  micMuted = !micMuted;
  ui.mic.textContent = micMuted ? 'Unmute mic' : 'Mute mic';
  setStatus(micMuted ? 'Mic muted' : 'Listening. Ask a question.');
});
