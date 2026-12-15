import {CallsSession} from './session.mjs';
let bridge, session, generation = 0, seq = 0, cancelled = false, finished = false;
let mediaStopped = false;
const pending = new Map(), elements = new Map();
const status = document.getElementById('status');
status.textContent = 'Обычный звонок MAX';
const rpc = (operation, payload) => new Promise((resolve, reject) => {
  if (finished || (cancelled && operation !== 'fast_hangup')) return reject(new Error('call-ended'));
  const id = String(++seq); pending.set(id, {resolve, reject});
  bridge.rpc(id, operation, JSON.stringify(payload), generation);
});
function dispose() {
  if (finished) return;
  finished = true;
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
  if (name === 'error' || name === 'ended') dispose();
  bridge.report(name, '{}');
};
function attach({stream, local, peer}) {
  const key = local ? 'local' : String(peer?.id || 'remote');
  let element = elements.get(key);
  if (!element) {
    element = document.createElement('video'); element.autoplay = true;
    element.playsInline = true; element.muted = local; element.className = local ? 'local' : 'remote';
    elements.set(key, element); document.getElementById('media').appendChild(element);
  }
  element.srcObject = stream;
  element.play().catch(() => {
    if (!finished && !local && element.srcObject === stream) {
      element.controls = true;
      status.textContent = 'Нажмите ▶ для воспроизведения';
      element.onplaying = () => { status.textContent = 'Обычный звонок MAX'; };
    }
  });
}
{
  const native = window.chrome.webview;
  bridge = {
    rpc(id, op, payload, generation) {
      native.postMessage({type:'rpc',id,op,payload,generation});
    },
    report(name) { native.postMessage({type:'report',name}); }
  };
  native.addEventListener('message', ({data}) => {
    if (data?.type === 'command') {
      const methods = ['launch','audio','video','stopTracks','hangup'];
      if (methods.includes(data.method) && Array.isArray(data.args)) {
        window.callsUI[data.method](...data.args);
      }
      return;
    }
    if (data?.type === 'check' && !generation && !finished) {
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
    async launch(intent, config) {
      if (generation || cancelled || finished) return;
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
      try { if (session) await session.hangup(); else emit('ended'); } catch { emit('error'); }
    },
    audio(enabled) { return session?.audio(enabled); },
    video(enabled) { return session?.video(enabled); },
    // Qt stops capture before asking the SDK to hang up. The bridge must
    // remain open until the final acknowledgment or the teardown timeout.
    stopTracks() { mediaStopped = true; session?.stopTracks(); }
  };
  bridge.report('ready', '{}');
}
window.addEventListener('pagehide', dispose);
