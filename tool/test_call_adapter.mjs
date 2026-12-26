// Offline: node tool/test_call_adapter.mjs (Node 22.15+). No browser or network.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { registerHooks } from 'node:module';
import { test } from 'node:test';
import { setImmediate as flush } from 'node:timers/promises';
import { runInThisContext } from 'node:vm';

const base = new URL('../assets/calls_web/', import.meta.url);
const read = file => readFileSync(new URL(file, base), 'utf8');
const html = read('index.html');
let serial = 0;
// Resolve only the SDK import to a fixture. The three application scripts run unchanged.
const fake = 'export const {init,authorize,callTo,acceptCall,declineCall,hangup,processPush,' +
  'toggleLocalAudio,toggleLocalVideo,MediaOption,ExternalIdType}=window.sdk;';
registerHooks({
  resolve(name, context, next) {
    if (name === './vendor/C5-Rnmn1.js') {
      return {shortCircuit: true, url: 'data:text/javascript,' + encodeURIComponent(fake) + '#' + serial};
    }
    return next(name, context);
  }
});

function element(tag) {
  const attributes = new Map(), span = {};
  return {
    hidden: /\bhidden\b/.test(tag), disabled: /\bdisabled\b/.test(tag),
    addEventListener(type, fn) { this[type] = fn; },
    setAttribute: (key, value) => attributes.set(key, value),
    getAttribute: key => attributes.get(key) ?? 'false',
    querySelector: () => span,
    async play() { this.playing = true; },
    pause() { this.playing = false; },
    remove() { this.removed = true; }
  };
}

async function page(t) {
  const events = [], toggles = [], media = [], hidden = [], state = {};
  const el = Object.fromEntries([...html.matchAll(/<[^>]* id="(\w+)"[^>]*>/g)]
    .map(([tag, id]) => [id, element(tag)]));
  el.footer = element(html.match(/<footer[^>]*>/)[0]);
  el.media.appendChild = video => media.push(video);
  const tracks = [0, 1].map(() => ({stops: 0, stop() { this.stops++; }}));
  const stream = n => ({getTracks: () => [tracks[n]]});
  const sdk = {
    MediaOption: {AUDIO: 'a', VIDEO: 'v'}, ExternalIdType: {USER: 1},
    init(options) { state.options = options; },
    authorize(value) { state.auth = value; },
    acceptCall() {}, declineCall() {}, processPush() {},
    async callTo(peer, kinds, flags, ...rest) {
      Object.assign(state, {peer, kinds, flags: JSON.parse(flags)});
      state.options.onPermissionsRequested();
      state.options.onLocalStream(stream(0), 'camera', 'c');
      state.options.onRemoteStream(peer, stream(1), 'c');
      await rest.at(-1)({conversationId: 'c', internalParams: '{}', isVideo: kinds.includes('v')});
      return {id: 'c'};
    },
    toggleLocalAudio: (value, id) => toggles.push(['audio', value, id]),
    toggleLocalVideo: (value, id) => toggles.push(['video', value, id]),
    hangup({conversationId, onFastHangup}) {
      state.stopsAtHangup = tracks.map(track => track.stops);
      return onFastHangup({conversationId, reason: 'user'});
    }
  };
  globalThis.document = {getElementById: id => el[id], querySelector: () => el.footer, createElement: element};
  globalThis.window = {
    sdk, MaximNative: {postMessage: text => events.push(JSON.parse(text))},
    addEventListener: (type, fn) => { if (type === 'pagehide') hidden.push(fn); }
  };
  const hide = () => hidden.forEach(fn => fn());
  t.after(() => { hide(); delete globalThis.window; delete globalThis.document; });
  runInThisContext(read('adapter.js'), {filename: 'adapter.js'});
  await import(new URL('main.mjs?page=' + ++serial, base));
  assert.deepEqual(events, [{type:'report', name:'ready'}]);
  const send = obj => window.maximReceive(JSON.stringify(obj));
  const command = (method, ...args) => send({type:'command', method, args});
  const launch = isVideo => command('launch',
    {generation: 1, mode: 'outgoing', contactId: '42', title: 'Тест', isVideo},
    {apiBaseUrl: 'https://example.invalid/', apiKey: 'test', appVersion: 'test', fastHangup: true});
  async function reply(op, result) {
    await flush();
    const req = events.at(-1);
    assert.equal(req.op, op);
    assert.equal(req.generation, 1);
    send({type:'reply', id:req.id, raw:JSON.stringify({ok: !!result, result})});
    await flush();
    return JSON.parse(req.payload);
  }
  return {el, state, tracks, toggles, media, events, send, command, launch, reply, hide};
}

test('SDK check imports only, with no authorization or capture', async t => {
  const {send, el, events, state} = await page(t);
  send({type: 'check'});
  await flush();
  assert.equal(el.footer.hidden, true);
  assert.deepEqual(state, {});
  assert.deepEqual(events.slice(1), [{type:'checked', ok:true}]);
});

for (const video of [false, true]) test(video ? 'video / UI hangup' : 'audio / host hangup', async t => {
  const {launch, state, el, events, reply, command, toggles, media, tracks} = await page(t);
  launch(video);
  assert.equal(el.peer.textContent, 'Тест');
  assert.equal(el.video.hidden, !video);
  assert.equal(el.audio.disabled, true);
  assert.deepEqual(await reply('call_token', {token:'fixture'}), {});
  assert.equal(state.auth, 'fixture');
  assert.equal(state.peer.id, '42');
  assert.deepEqual(state.kinds, video ? ['a', 'v'] : ['a']);
  assert.equal(state.flags.is_video, video);
  assert.equal((await reply('fast_start', {rejectedParticipants:[]})).isVideo, video);
  assert.equal(events.at(-1).name, 'ringing');
  assert.deepEqual(media.map(v => [v.className, v.muted]), [['local',true], ['remote',false]]);
  state.options.onCallState(true, null, {id:'c'});
  assert.equal(events.at(-1).name, 'active');
  assert.equal(el.audio.disabled, false);
  assert.equal(el.video.disabled, !video);
  assert.match(el.status.textContent, /^0:0\d$/);
  for (const kind of video ? ['audio', 'video'] : ['audio']) {
    await el[kind].click();
    assert.deepEqual(toggles.at(-1), [kind, false, 'c']);
    assert.equal(el[kind].getAttribute('aria-pressed'), 'true');
    command(kind, true);
    await flush();
    assert.deepEqual(toggles.at(-1), [kind, true, 'c']);
    assert.equal(el[kind].getAttribute('aria-pressed'), 'false');
  }
  if (video) {
    el.end.click();
    el.end.click();
    assert.equal(events.filter(e => e.name === 'cancel').length, 1);
  } else {
    command('stopTracks');
    command('hangup');
  }
  assert.deepEqual(state.stopsAtHangup, [1,1]);
  assert.equal((await reply('fast_hangup', {success:true})).conversationId, 'c');
  assert.equal(events.at(-1).name, 'ended');
  assert.equal(el.footer.hidden, true);
  assert.ok(tracks.every(track => track.stops === 1));
  assert.ok(media.every(v => v.removed && !v.playing && v.srcObject === null));
});

test('rejected authorization stops before dialing', async t => {
  const {launch, reply, state, events, el} = await page(t);
  launch(true);
  await reply('call_token', null);
  assert.equal(state.peer, undefined);
  assert.deepEqual(events.slice(-2).map(e => e.name), ['stage_token', 'error']);
  assert.equal(el.footer.hidden, true);
});

test('leaving while setup is pending stops early tracks and ignores late replies', async t => {
  const {launch, reply, hide, tracks, media, events} = await page(t);
  launch(true);
  await reply('call_token', {token:'fixture'});
  assert.equal(events.at(-1).op, 'fast_start');
  hide();
  await reply('fast_start', {rejectedParticipants:[]});
  assert.ok(tracks.every(track => track.stops === 1));
  assert.ok(media.every(v => v.removed));
  assert.equal(events.at(-1).op, 'fast_start');
});
