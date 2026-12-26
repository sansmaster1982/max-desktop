// Offline DOM fixture. No SDK, native channel, microphone or network required.
import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {runInNewContext} from 'node:vm';

const asset = name => readFileSync(new URL('../assets/calls_web/' + name, import.meta.url), 'utf8');
const html = asset('index.html');
const adapter = asset('adapter.js');

function page(lang, ios) {
  const el = Object.fromEntries([...html.matchAll(/ id="(\w+)"/g)].map(([, id]) =>
    [id, {addEventListener() {}, setAttribute() {}, querySelector: () => el[id + 'Label']}]));
  const footer = {hidden: true};
  const document = {
    getElementById: id => el[id], querySelector: () => footer,
    documentElement: {lang: ios ? 'ru' : lang}
  };
  const sent = [];
  const window = {addEventListener() {}, MaximNative: {
    postMessage: raw => sent.push(JSON.parse(raw)), uiLanguage: ios ? lang : undefined
  }};
  runInNewContext(adapter, {document, window, clearInterval});
  const report = name => window.maximBridge.postMessage({type:'report', name});
  const receive = data => window.maximReceive(JSON.stringify(data));
  return {document, el, sent, report, receive};
}

const titles = {ru:'Завершить', en:'End call', es:'Colgar', pt:'Encerrar',
  fr:'Raccrocher', uz:'Tugatish', be:'Завяршыць'};
for (const [lang, end] of Object.entries(titles)) {
  for (const ios of [false, true]) {
    test((ios ? 'iOS ' : 'Android ') + lang, () => {
      const {document, el, sent, report, receive} = page(lang, ios);
      assert.equal(document.documentElement.lang, lang);
      assert.equal(el.endLabel.textContent, end);
      assert.match(el.warning.textContent, /MAXIM .*Dark Message/);
      const values = [document.title, ...Object.values(el).map(x => x.textContent).filter(Boolean)];
      report('ready');
      values.push(el.status.textContent);
      assert.deepEqual(sent, [{type:'report', name:'ready'}]);
      receive({type:'command', method:'launch', args:[{title:'Тест <name>', isVideo:true}]});
      assert.equal(el.peer.textContent, 'Тест <name>');
      values.push(el.status.textContent);
      for (const kind of ['audio', 'video']) {
        const node = el[kind + 'Label'];
        const initial = node.textContent;
        report(kind + '_off');
        assert.notEqual(node.textContent, initial);
        values.push(node.textContent);
        report(kind + '_on');
        assert.equal(node.textContent, initial);
      }
      for (const name of ['permissions', 'ringing', 'ended']) {
        report(name);
        values.push(el.status.textContent);
      }
      for (const data of [{type:'check'}, {type:'command', method:'checkAccess'}]) {
        const check = page(lang, ios);
        check.receive(data);
        values.push(check.el.peer.textContent, check.el.status.textContent);
        assert.deepEqual(check.sent, []);
      }
      for (const value of values) {
        assert.ok(value?.trim());
        if (lang !== 'be' && lang !== 'ru') assert.doesNotMatch(value, /\p{Script=Cyrillic}/u);
      }
    });
  }
}
test('unknown locale falls back to Russian', () => {
  assert.equal(page('__proto__', true).el.endLabel.textContent, titles.ru);
});
