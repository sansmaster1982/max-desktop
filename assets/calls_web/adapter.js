(() => {
  'use strict';
  const byId = id => document.getElementById(id);
  const status = byId('status'), footer = document.querySelector('footer');
  // iOS supplies a local enum at document start. Android sets the HTML lang.
  const languages = ['ru', 'en', 'es', 'pt', 'fr', 'uz', 'be'];
  const requested = window.MaximNative.uiLanguage || document.documentElement?.lang;
  const column = Math.max(0, languages.indexOf(requested));
  const label = (...choices) => choices[column];
  const text = {
    title: label('Звонок в MAXIM', 'MAXIM call', 'Llamada de MAXIM', 'Chamada no MAXIM', 'Appel MAXIM', 'MAXIM qo‘ng‘irog‘i', 'Выклік у MAXIM'),
    warning: label('Без защиты Dark Message', 'No Dark Message protection', 'Sin protección de Dark Message', 'Sem proteção do Dark Message', 'Sans protection Dark Message', 'Dark Message himoyasisiz', 'Без абароны Dark Message'),
    prepare: label('Подготовка', 'Preparing', 'Preparando', 'Preparando', 'Préparation', 'Tayyorlanmoqda', 'Падрыхтоўка'),
    initial: label('Проверяем модуль звонков…', 'Checking call module…', 'Comprobando el módulo de llamadas…', 'Verificando o módulo de chamadas…', 'Vérification du module d’appel…', 'Qo‘ng‘iroqlar moduli tekshirilmoqda…', 'Правяраем модуль выклікаў…'),
    playback: label('Включить звук собеседника', 'Enable incoming audio', 'Activar el audio de la otra persona', 'Ativar o áudio da outra pessoa', 'Activer le son de l’interlocuteur', 'Suhbatdosh ovozini yoqish', 'Уключыць гук суразмоўцы'),
    audio_on: label('Выкл. микрофон', 'Mute', 'Silenciar', 'Silenciar', 'Couper le micro', 'Mikrofonni o‘chirish', 'Выкл. мікрафон'),
    audio_off: label('Вкл. микрофон', 'Unmute', 'Activar micro', 'Ativar microfone', 'Activer le micro', 'Mikrofonni yoqish', 'Укл. мікрафон'),
    video_on: label('Выкл. видео', 'Stop video', 'Desactivar vídeo', 'Desativar vídeo', 'Couper la vidéo', 'Videoni o‘chirish', 'Выкл. відэа'),
    video_off: label('Вкл. видео', 'Start video', 'Activar vídeo', 'Ativar vídeo', 'Activer la vidéo', 'Videoni yoqish', 'Укл. відэа'),
    end: label('Завершить', 'End call', 'Colgar', 'Encerrar', 'Raccrocher', 'Tugatish', 'Завяршыць'),
    ending: label('Завершаем звонок…', 'Ending call…', 'Finalizando llamada…', 'Encerrando chamada…', 'Fin de l’appel…', 'Qo‘ng‘iroq tugatilmoqda…', 'Завяршаем выклік…'),
    ready: label('Обычный звонок MAX', 'Standard MAX call', 'Llamada normal de MAX', 'Chamada comum do MAX', 'Appel MAX standard', 'Oddiy MAX qo‘ng‘irog‘i', 'Звычайны выклік MAX'),
    permissions: label('Подключаем устройства…', 'Connecting devices…', 'Conectando dispositivos…', 'Conectando dispositivos…', 'Connexion des appareils…', 'Qurilmalar ulanmoqda…', 'Падключаем прылады…'),
    ringing: label('Ждём ответа…', 'Waiting for an answer…', 'Esperando respuesta…', 'Aguardando resposta…', 'En attente de réponse…', 'Javob kutilmoqda…', 'Чакаем адказу…'),
    check: label('Проверка звонков', 'Call check', 'Prueba de llamadas', 'Teste de chamadas', 'Test des appels', 'Qo‘ng‘iroqlarni tekshirish', 'Праверка выклікаў'),
    loading: label('Загружаем модуль…', 'Loading module…', 'Cargando módulo…', 'Carregando módulo…', 'Chargement du module…', 'Modul yuklanmoqda…', 'Загружаем модуль…'),
    access: label('Проверка доступа к звонкам', 'Call access check', 'Comprobar acceso a llamadas', 'Verificar acesso a chamadas', 'Vérification de l’accès aux appels', 'Qo‘ng‘iroqlarga ruxsatni tekshirish', 'Праверка доступу да выклікаў'),
    checking: label('Проверяем доступ к звонкам без вызова собеседника…', 'Checking access without placing a call…', 'Comprobando el acceso sin realizar una llamada…', 'Verificando o acesso sem fazer uma chamada…', 'Vérification de l’accès sans passer d’appel…', 'Qo‘ng‘iroq qilmasdan ruxsat tekshirilmoqda…', 'Правяраем доступ да выклікаў без званка суразмоўцу…'),
    peer: label('Собеседник', 'Contact', 'Contacto', 'Contato', 'Interlocuteur', 'Suhbatdosh', 'Суразмоўца'),
    connecting: label('Соединяем…', 'Connecting…', 'Conectando…', 'Conectando…', 'Connexion…', 'Ulanmoqda…', 'Усталёўваем злучэнне…')
  };
  if (document.documentElement) document.documentElement.lang = languages[column];
  document.title = text.title;
  byId('warning').textContent = 'MAXIM · ' + text.warning;
  byId('peer').textContent = text.prepare;
  status.textContent = text.initial;
  byId('playback').textContent = text.playback;
  byId('audioLabel').textContent = text.audio_on;
  byId('videoLabel').textContent = text.video_on;
  byId('endLabel').textContent = text.end;
  let listen, timer, started, ending = false, diagnostic = false;
  const send = obj => window.MaximNative.postMessage(JSON.stringify(obj));
  function tick() {
    const elapsed = Math.floor((performance.now() - started) / 1000);
    status.textContent = Math.floor(elapsed / 60) + ':' + String(elapsed % 60).padStart(2,'0');
  }
  function stop() {
    ending = true;
    clearInterval(timer);
    footer.hidden = true;
    status.textContent = text.ending;
  }
  function event(name) {
    if (ending) return;
    if (['ended','error','cancel'].includes(name)) return stop();
    if (!timer && ['ready','permissions','ringing'].includes(name)) status.textContent = text[name];
    if (!timer && name === 'active') {
      started = performance.now();
      tick();
      timer = setInterval(tick, 500);
      byId('audio').disabled = false;
      byId('video').disabled = byId('video').hidden;
    }
    if (/^(audio|video)_(on|off)$/.test(name)) {
      const [kind, state] = name.split('_');
      const off = state === 'off', button = byId(kind);
      button.setAttribute('aria-pressed', String(off));
      button.querySelector('span').textContent = text[name];
    }
  }
  window.maximBridge = {
    addEventListener(type, fn) { if (type === 'message') listen = fn; },
    postMessage(obj) {
      if (obj.type === 'report') event(obj.name);
      send(obj);
    }
  };
  window.maximReceive = raw => {
    const data = JSON.parse(raw);
    if (data.type === 'check') {
      diagnostic = true;
      byId('peer').textContent = text.check;
      status.textContent = text.loading;
    }
    if (data.type === 'command' && data.method === 'checkAccess' && !ending) {
      diagnostic = true;
      byId('peer').className = 'diagnostic';
      byId('peer').textContent = text.access;
      status.textContent = text.checking;
    }
    if (data.type === 'command' && data.method === 'launch' && !ending && !diagnostic) {
      const intent = data.args[0];
      byId('peer').textContent = intent.title || text.peer;
      status.textContent = text.connecting;
      byId('video').hidden = !intent.isVideo;
      footer.hidden = false;
    }
    listen?.({data});
  };
  for (const kind of ['audio','video']) {
    const button = byId(kind);
    button.addEventListener('click', async () => {
      if (ending || button.hidden || button.disabled) return;
      button.disabled = true;
      try { await window.callsUI[kind](button.getAttribute('aria-pressed') === 'true'); }
      finally { button.disabled = false; }
    });
  }
  byId('end').addEventListener('click', () => {
    if (ending || footer.hidden) return;
    stop();
    window.callsUI.stopTracks();
    send({type:'report', name:'cancel'});
    window.callsUI.hangup().catch(() => send({type:'report',name:'error'}));
  });
  window.addEventListener('pagehide', stop);
})();
