import {CallsSession} from './session.mjs';
let bridge, session, generation = 0, seq = 0, cancelled = false, finished = false;
let mediaStopped = false;
let accessOnly = false, moduleOnly = false;
const pending = new Map(), elements = new Map();
const status = document.getElementById('status');
const playback = document.getElementById('playback');
const blocked = new Map();
function clearRetry(element) {
  if (element) blocked.delete(element);
  else blocked.clear();
  playback.hidden = blocked.size === 0;
}
playback.addEventListener('click', () => {
  // play() must run in the tap handler, before any asynchronous work.
  for (const retry of blocked.values()) retry();
});
status.textContent = 'Обычный звонок MAX';
const rpc = (operation, payload) => new Promise((resolve, reject) => {
  if (finished || (cancelled && operation !== 'fast_hangup')) return reject(new Error('call-ended'));
  const id = String(++seq); pending.set(id, {resolve, reject});
  bridge.rpc(id, operation, JSON.stringify(payload), generation);
});
function dispose() {
  if (finished) return;
  finished = true;
  clearRetry();
  session?.finish();
  for (const item of pending.values()) item.reject(new Error('call-ended'));
  pending.clear();
  for (const element of elements.values()) {
    element.pause();
    element.srcObject = null;
    element.remove();
  }
  elements.clear();
}
const emit = name => {
  if (finished) return;
  // Report one coarse cause before the terminal event, including an import failure.
  // No server response, stack, URL or device name crosses this bridge.
  if (name === 'error') bridge.report(session?.failureStage ?? 'stage_startup', '{}');
  if (name === 'error' || name === 'ended' || name === 'access_ready') dispose();
  bridge.report(name, '{}');
};
function attach({stream, local, peer}) {
  if (finished || cancelled || mediaStopped) return;
  const key = local ? 'local' : String(peer?.id || 'remote');
  let element = elements.get(key);
  if (!element) {
    element = document.createElement('video'); element.autoplay = true;
    element.playsInline = true; element.muted = local; element.className = local ? 'local' : 'remote';
    elements.set(key, element); document.getElementById('media').appendChild(element);
  }
  clearRetry(element);
  element.srcObject = stream;
  if (local) {
    element.play().catch(() => {});
    return;
  }
  const clear = () => clearRetry(element);
  element.onplaying = clear;
  element.onended = () => {
    if (element.onplaying !== clear) return;
    element.onplaying = null;
    clear();
  };
  const current = () => !finished && !cancelled && !mediaStopped &&
    element.onplaying === clear && element.srcObject === stream && element.isConnected !== false;
  let attempting = false;
  async function play() {
    if (!current()) return clear();
    if (attempting) return;
    attempting = true;
    try {
      await element.play();
      if (current()) clear();
    } catch {
      if (current() && element.paused !== false) {
        blocked.set(element, play);
        playback.hidden = false;
      }
    } finally {
      attempting = false;
      if (!current() && blocked.get(element) === play) clear();
    }
  }
  play();
}
{
  const native = window.maximBridge;
  bridge = {
    rpc(id, op, payload, generation) {
      native.postMessage({type:'rpc',id,op,payload,generation});
    },
    report(name) { native.postMessage({type:'report',name}); }
  };
  native.addEventListener('message', ({data}) => {
    if (data?.type === 'command') {
      const methods = ['launch','checkAccess','audio','video','stopTracks','hangup'];
      if (methods.includes(data.method) && Array.isArray(data.args)) {
        window.callsUI[data.method](...data.args);
      }
      return;
    }
    if (data?.type === 'check' && !moduleOnly && !generation && !finished) {
      moduleOnly = true;
      import('./vendor/C5-Rnmn1.js').then(sdk => {
        const methods = ['init','authorize','callTo','acceptCall','declineCall','hangup',
                         'processPush','toggleLocalAudio','toggleLocalVideo'];
        const ok = methods.every(key => typeof sdk[key] === 'function') &&
          !!sdk.MediaOption && 'AUDIO' in sdk.MediaOption && 'VIDEO' in sdk.MediaOption;
        native.postMessage({type:'checked',ok});
      }).catch(() => native.postMessage({type:'checked',ok:false}));
      return;
    }
    if (data?.type !== 'reply') return;
    const {id, raw} = data;
    const item = pending.get(id); if (!item) return; pending.delete(id);
    try { const data = JSON.parse(raw); data.ok ? item.resolve(data.result) : item.reject(new Error('call-rpc-failed')); }
    catch { item.reject(new Error('invalid-call-response')); }
  });
  window.callsUI = {
    async checkAccess(config) {
      if (moduleOnly || generation || cancelled || finished || mediaStopped) return;
      accessOnly = true;
      generation = 1;
      try {
        const SDK = await import('./vendor/C5-Rnmn1.js');
        if (cancelled || finished || mediaStopped) return;
        session = new CallsSession(SDK, rpc, emit);
        await session.checkAccess(config);
      } catch { emit('error'); }
    },
    async launch(intent, config) {
      if (moduleOnly || generation || cancelled || finished) return;
      generation = intent.generation;
      try {
        const SDK = await import('./vendor/C5-Rnmn1.js');
        const declining = intent.mode === 'incoming' && !intent.accept;
        if (cancelled || finished || (mediaStopped && !declining)) return;
        session = new CallsSession(SDK, rpc, emit, attach);
        await session.launch(intent, config);
      } catch { emit('error'); }
    },
    async hangup() {
      if (cancelled || finished) return;
      cancelled = true;
      if (accessOnly || moduleOnly) return dispose();
      clearRetry();
      try { if (session) await session.hangup(); else emit('ended'); } catch { emit('error'); }
    },
    audio(enabled) { if (!accessOnly) return session?.audio(enabled); },
    video(enabled) { if (!accessOnly) return session?.video(enabled); },
    // The host stops capture before asking the SDK to hang up. The bridge must
    // remain open until the final acknowledgment or the teardown timeout.
    stopTracks() { mediaStopped = true; clearRetry(); session?.stopTracks(); }
  };
  bridge.report('ready', '{}');
}
window.addEventListener('pagehide', dispose);
