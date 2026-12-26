// Offline: node tool/test_call_playback.mjs (Node 22.15+). No SDK, devices or network.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {registerHooks} from 'node:module';
import {test} from 'node:test';
import {setImmediate as flush} from 'node:timers/promises';

const base = new URL('../assets/calls_web/', import.meta.url);
const html = readFileSync(new URL('index.html', base), 'utf8');
let serial = 0;
registerHooks({
  resolve(name, context, next) {
    if (name === './vendor/C5-Rnmn1.js') return {shortCircuit:true, url:'data:text/javascript,export{}'};
    if (name === './session.mjs') {
      const stub = 'export class CallsSession {' +
        'constructor(sdk,rpc,emit,attach) { window.attach = attach; }' +
        'launch() {} stopTracks() {} hangup() {} finish() {} }';
      return {shortCircuit:true, url:'data:text/javascript,' + encodeURIComponent(stub)};
    }
    return next(name, context);
  }
});

async function page(t) {
  const playback = {hidden:/<button[^>]+id="playback"[^>]+hidden/.test(html),
    addEventListener(event, fn) { this[event] = fn; }};
  const status = {}, media = [];
  const nodes = {playback, status, media:{appendChild: el => media.push(el)}};
  globalThis.document = {
    getElementById: id => nodes[id],
    createElement() {
      return {
        isConnected:true, calls:0,
        play() { this.calls++; return this.srcObject.play(); },
        pause() {}, remove() { this.isConnected = false; }
      };
    }
  };
  globalThis.window = {
    maximBridge:{addEventListener() {}, postMessage() {}},
    addEventListener(event, fn) { this[event] = fn; }
  };
  t.after(() => {
    window.pagehide?.();
    delete globalThis.window;
    delete globalThis.document;
  });
  await import(new URL('main.mjs?playback=' + ++serial, base));
  await window.callsUI.launch({generation:1, mode:'outgoing'}, {});
  assert.equal(playback.hidden, true);
  return {playback, status, media, attach:window.attach};
}
const blocked = () => Promise.reject(new Error('blocked'));

test('one tap retries remote playback only, survives clock ticks and repeated denial', async t => {
  const {attach, playback, status, media} = await page(t);
  attach({local:true, stream:{play:blocked}});
  await flush();
  assert.equal(playback.hidden, true);
  const stream = {play:blocked};
  attach({stream});
  await flush();
  status.textContent = '0:08';
  assert.equal(playback.hidden, false);
  playback.click();
  assert.equal(media[1].calls, 2);
  assert.equal(media[0].calls, 1);
  await flush();
  assert.equal(playback.hidden, false);
  const pending = Promise.withResolvers();
  stream.play = () => pending.promise;
  playback.click();
  playback.click();
  assert.equal(media[1].calls, 3);
  pending.resolve();
  await flush();
  assert.equal(playback.hidden, true);
  assert.equal(status.textContent, '0:08');
});

test('a replaced stream cannot leave a stale prompt or retry against its replacement', async t => {
  const {attach, playback, media} = await page(t);
  const pending = Promise.withResolvers();
  attach({stream:{play:blocked}});
  await flush();
  assert.equal(playback.hidden, false);
  attach({stream:{play:() => pending.promise}});
  assert.equal(playback.hidden, true);
  attach({stream:{play:async () => {}}});
  pending.reject(new Error('old stream'));
  await flush();
  playback.click();
  assert.equal(playback.hidden, true);
  assert.equal(media[0].calls, 3);
});

test('automatic playback and detached streams clear their retry actions', async t => {
  const {attach, playback, media} = await page(t);
  attach({stream:{play:blocked}});
  await flush();
  media[0].onplaying();
  assert.equal(playback.hidden, true);
  attach({stream:{play:blocked}});
  await flush();
  media[0].remove();
  playback.click();
  assert.equal(playback.hidden, true);
  assert.equal(media[0].calls, 2);
});

test('the end of a remote stream invalidates a pending retry', async t => {
  const {attach, playback, media} = await page(t);
  const pending = Promise.withResolvers();
  const stream = {play:blocked};
  attach({stream});
  await flush();
  stream.play = () => pending.promise;
  playback.click();
  media[0].onended();
  assert.equal(playback.hidden, true);
  pending.reject(new Error('stream ended'));
  await flush();
  assert.equal(playback.hidden, true);
});

for (const action of ['stopTracks', 'hangup', 'pagehide']) {
  test(action + ' clears the prompt and ignores late playback failures', async t => {
    const {attach, playback, media} = await page(t);
    const pending = Promise.withResolvers();
    const stream = {play:blocked};
    attach({stream});
    await flush();
    assert.equal(playback.hidden, false);
    stream.play = () => pending.promise;
    playback.click();
    if (action === 'pagehide') window.pagehide();
    else await window.callsUI[action]();
    assert.equal(playback.hidden, true);
    pending.reject(new Error('late failure'));
    await flush();
    playback.click();
    assert.equal(playback.hidden, true);
    assert.equal(media[0].calls, 2);
  });
}
