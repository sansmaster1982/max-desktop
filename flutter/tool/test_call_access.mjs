// Offline. Exercise real adapter, controller and session with a fixture SDK.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {registerHooks} from 'node:module';
import {test} from 'node:test';
import {setImmediate as flush} from 'node:timers/promises';
import {runInThisContext} from 'node:vm';
import {CallsSession} from '../assets/calls_web/session.mjs';

const base = new URL('../assets/calls_web/', import.meta.url);
const config = {apiKey:'test', appVersion:'test', apiBaseUrl:'https://calls.example.invalid'};
const intent = {mode:'outgoing', contactId:'42', generation:1, title:'fixture'};
let serial = 0;
registerHooks({
  resolve(name, context, next) {
    if (name !== './vendor/C5-Rnmn1.js') return next(name, context);
    const fake = 'export const {init,authorize,callTo,hangup,toggleLocalAudio,toggleLocalVideo}=window.sdk;';
    return {shortCircuit:true, url:'data:text/javascript,'+encodeURIComponent(fake)+'#'+serial};
  }
});

async function page(t, {error, pending} = {}) {
  const events = [], calls = [], nodes = {};
  const node = id => nodes[id] ??= {hidden:true, addEventListener() {}};
  const forbidden = () => calls.push('unexpected call or media');
  let options;
  const sdk = {
    init(opts) { options = opts; calls.push('init'); },
    async authorize(token) {
      calls.push('authorize');
      assert.equal(token, 'fixture');
      await options.onTokenExpired();
      if (error) throw error;
      await pending;
    },
    callTo:forbidden, hangup:forbidden, toggleLocalAudio:forbidden, toggleLocalVideo:forbidden
  };
  const cleanups = [];
  globalThis.document = {getElementById:node, querySelector:node, createElement:forbidden};
  globalThis.window = {sdk, MaximNative:{postMessage:json => events.push(JSON.parse(json))},
    addEventListener(type,fn) { if (type === 'pagehide') cleanups.push(fn); }};
  t.after(() => { cleanups.forEach(fn=>fn()); delete globalThis.window; delete globalThis.document; });
  runInThisContext(readFileSync(new URL('adapter.js',base),'utf8'));
  await import(new URL('main.mjs?access='+(++serial),base));
  const send = obj => window.maximReceive(JSON.stringify(obj));
  const command = (method,...args) => send({type:'command',method,args});
  command('checkAccess',config);
  await flush();
  assert.deepEqual(events, [{type:'report',name:'ready'},
    {type:'rpc',id:'1',generation:1,op:'call_token',payload:'{}'}]);
  assert.equal(nodes.peer.textContent,'Проверка доступа к звонкам');
  assert.equal(nodes.footer.hidden,true);
  assert.equal(options.apiTimeout,15000);
  assert.equal(options.apiMaxAttempt,1);
  assert.equal(options.onLocalStream,undefined);
  const reply = async (token='fixture') => {
    send({type:'reply', id:'1', raw:JSON.stringify({ok:true,result:{token}})});
    await flush();
  };
  return {command, reply, events, calls, options};
}

test('access check authorizes exactly once without a peer, media, hangup or ended', async t => {
  const {command, reply, events, calls, options} = await page(t);
  command('checkAccess',config);
  command('launch',intent,config);
  command('video',true);
  command('audio',true);
  await reply();
  await options.onTokenExpired();
  command('hangup');
  await flush();
  assert.deepEqual(calls,['init','authorize']);
  assert.deepEqual(events.slice(2),[{type:'report',name:'access_ready'}]);
});

test('cancelling an access check while authorizing never hangs up or reports late success', async t => {
  const pending = Promise.withResolvers();
  const {command,reply,events,calls} = await page(t,{pending:pending.promise});
  await reply();
  command('stopTracks');
  command('hangup');
  pending.resolve();
  await flush();
  assert.equal(events.length,2);
  assert.deepEqual(calls,['init','authorize']);
});

test('empty call credential stops at token stage', async t => {
  const {reply,events,calls} = await page(t);
  await reply('');
  assert.deepEqual(calls,['init']);
  assert.deepEqual(events.slice(2).map(e=>e.name),['stage_token','error']);
});

for (const [scope,code,expected] of [
  ['network','timeout','timeout'], ['network','fetch-failed','network'],
  ['server',401,'denied'], ['server','http-401','denied'], ['server','http-403','denied'],
  ['server','http-429','limit'], ['server',429,'limit'], ['server','http-500','server'],
  ['server','authentication','server'], ['internal','configuration','sdk'], [undefined,undefined,'sdk']
]) test('authorization '+String(code)+' sends only a fixed diagnostic', async t => {
  const error = {message:'sensitive detail', callError:{scope,code,description:'private'}};
  const {reply,events,calls} = await page(t,{error});
  await reply();
  assert.deepEqual(calls,['init','authorize']);
  assert.deepEqual(events.slice(2),[
    {type:'report',name:'stage_auth_'+expected},{type:'report',name:'error'}
  ]);
});

test('ordinary calls ignore the expiry callback during initial rejection', async () => {
  let options, requests = 0;
  const events = [];
  const session = new CallsSession({
    init(opts) { options = opts; },
    async authorize() {
      await options.onTokenExpired();
      throw {callError:{scope:'server',code:401}};
    }
  }, async () => { requests++; return {token:'fixture'}; }, name=>events.push(name));
  await assert.rejects(session.launch(intent,config));
  assert.equal(options.apiTimeout,15000);
  assert.equal(options.apiMaxAttempt,1);
  assert.equal(requests,1);
  assert.equal(session.failureStage,'stage_auth_denied');
  assert.deepEqual(events,['error']);
});

test('ordinary calls allow one refresh at a time after successful authorization', async () => {
  let options, requests = 0, authorizations = 0;
  const session = new CallsSession({
    init(opts) { options = opts; },
    async authorize() { authorizations++; await options.onTokenExpired(); },
    MediaOption:{AUDIO:'audio'}, ExternalIdType:{USER:1}, callTo:async()=>({id:'fixture'})
  }, async () => { requests++; return {token:'fixture'}; });
  await session.launch(intent,config);
  assert.equal(authorizations,1);
  await Promise.all([options.onTokenExpired(),options.onTokenExpired()]);
  assert.equal(requests,2);
  assert.equal(authorizations,2);
  assert.equal(session.failureStage,'stage_call');
});
