// Pure orchestration over the pinned public SDK; dependencies are injected in offline tests.
function stopStream(stream) {
  for (const track of stream?.getTracks?.() || []) {
    try { track.stop(); } catch { /* Still stop the other tracks. */ }
  }
}

// Only fixed labels may cross the bridge. SDK messages can contain private data.
function authStage(error) {
  const detail = error?.callError;
  if (detail?.scope === 'network')
    return detail.code === 'timeout' ? 'stage_auth_timeout' : 'stage_auth_network';
  if (detail?.scope === 'server') {
    switch (detail.code) {
      case 401: case 403: case 'http-401': case 'http-403': return 'stage_auth_denied';
      case 429: case 'http-429': return 'stage_auth_limit';
      default: return 'stage_auth_server';
    }
  }
  return 'stage_auth_sdk';
}

export class CallsSession {
  constructor(sdk, rpc, emit = () => {}, attach = () => {}) {
    this.sdk = sdk; this.rpc = rpc; this.emit = emit; this.attach = attach;
    this.streams = new Set(); this.started = false; this.ended = false; this.id = null;
    this.active = false;
    this.authorized = false;
    this.accessOnly = false;
    this.waiting = [];
    this.rejected = new WeakSet();
    this.toggling = new Set();
    // Local classification only. Do not send SDK errors or media/device identifiers to Qt.
    this.failureStage = 'stage_startup';
  }
  get cancelled() {
    // A decline needs signaling, even if Qt already stopped the media.
    return this.ended || (this.mediaStopped && !this.declining);
  }
  bind(id) {
    if (this.ended || typeof id !== 'string' || !id || (this.id && id !== this.id))
      throw new Error('invalid-conversation');
    this.id = id;
    for (const item of this.waiting.splice(0)) this.receive(item);
    if (this.connectedId === id) this.connected(id);
  }
  connected(id) {
    if (this.ended || this.mediaStopped || this.active || this.declining) return;
    if (!this.id) { this.connectedId = id; return; }
    if (id !== this.id) return;
    this.active = true;
    this.emit('active');
  }
  receive(item) {
    const {stream, id} = item;
    if (!stream) return;
    if (this.rejected.has(stream)) {
      // A discarded stream may be reported a second time under another id.
      if (stream.active) stopStream(stream);
      return;
    }
    if (this.ended || this.mediaStopped || this.declining || (this.id && id && id !== this.id)) {
      this.rejected.add(stream);
      stopStream(stream);
      return;
    }
    // Some SDKs deliver tracks before resolving callTo or joinCallByLink.
    if (!this.id) { this.waiting.push(item); return; }
    this.streams.add(stream);
    try { this.attach(item); } catch { void this.fail('stage_media'); }
  }
  finish(name) {
    if (this.ended) return false;
    this.ended = true;
    this.stopTracks();
    if (name) this.emit(name);
    return true;
  }
  async initialize(config) {
    if (!config?.appVersion || !config.apiKey || !/^https:\/\//.test(config.apiBaseUrl || ''))
      throw new Error('missing-call-config');
    this.fastHangupEnabled = config.fastHangup === true;
    const options = {apiKey: config.apiKey, appVersion: config.appVersion,
      apiBaseUrl: config.apiBaseUrl, domain: config.domain || undefined,
      apiTimeout: 15000, apiMaxAttempt: 1, hold: false, maxParallelCalls: 1, webtransport: false,
      debug: false, debugLog: false, autoStartStats: false, statQueueEnabled: false};
    if (this.accessOnly) return this.sdk.init({...options, onTokenExpired: () => {}});
    const local = (stream, kind, id) => this.receive({stream, local: true, id});
    const remote = (peer, stream, id) => this.receive({stream, local: false, id, peer});
    await this.sdk.init({...options,
      onLocalStream: local, onRemoteStream: remote,
      onScreenStream: local, onRemoteScreenStream: remote,
      onPermissionsRequested: () => { if (!this.cancelled) this.emit('permissions'); },
      onPermissionsError: () => { if (!this.cancelled) return this.fail('stage_permissions'); },
      onDeviceChange: () => { if (!this.cancelled) this.emit('device_change'); },
      onTokenExpired: async () => {
        // The SDK may call this while rejecting the initial authorization.
        if (!this.authorized || this.cancelled) return;
        try { await this.authorize(); } catch { await this.fail(this.failureStage); }
      },
      onCallState: (connected, state, data) => {
        if (connected) this.connected(data?.id);
      },
      onHangup: (reason, id) => {
        if (this.id && id && id !== this.id) return;
        this.finish('ended');
      }});
  }
  async authorize() {
    this.authorized = false;
    this.failureStage = 'stage_token';
    const result = await this.rpc('call_token', {});
    if (this.cancelled) return;
    if (typeof result?.token !== 'string' || !result.token.trim()) throw new Error('missing-call-token');
    try {
      await this.sdk.authorize(result.token); // Only the call credential, never a MAX LOGIN token.
    } catch (error) {
      this.failureStage = authStage(error);
      throw new Error('call-authorization-failed');
    }
    this.authorized = true;
    this.failureStage = 'stage_call';
  }
  async checkAccess(config) {
    if (this.started || this.ended) return;
    this.started = this.accessOnly = true;
    try {
      await this.initialize(config);
      if (this.cancelled) return;
      await this.authorize();
      if (!this.cancelled) this.finish('access_ready');
    } catch {
      if (!this.cancelled) this.finish('error');
    }
  }
  fastStart = async data => {
    if (this.mediaStopped) throw new Error('call-ended');
    this.bind(data.conversationId);
    if (this.mediaStopped) throw new Error('call-ended');
    const response = await this.rpc('fast_start', {conversationId: data.conversationId,
      internalParams: data.internalParams, isVideo: data.isVideo});
    if (this.mediaStopped) throw new Error('call-ended');
    return response;
  };
  fastJoin = async data => {
    if (this.mediaStopped) throw new Error('call-ended');
    const response = await this.rpc('fast_join', {
      joinLink: data.joinLink, internalParams: data.internalParams, isVideo: data.isVideo});
    if (this.mediaStopped) throw new Error('call-ended');
    this.bind(response.conversationId);
    return response;
  };
  fastHangup = async data => this.rpc('fast_hangup', {
    conversationId: data.conversationId, reason: data.reason, internalParams: data.internalParams});
  async launch(intent, config) {
    if (this.started || this.ended) throw new Error('already-started');
    this.started = true;
    try {
      if (intent.mode === 'incoming') {
        this.declining = !intent.accept;
        this.bind(intent.conversationId);
      }
      await this.initialize(config);
      if (this.cancelled) return;
      await this.authorize();
      if (this.cancelled) return;
      const media = [this.sdk.MediaOption.AUDIO];
      if (intent.isVideo) media.push(this.sdk.MediaOption.VIDEO);
      let call;
      if (intent.mode === 'outgoing') {
        call = await this.sdk.callTo({id: intent.contactId, type: this.sdk.ExternalIdType.USER},
          media, JSON.stringify({is_video: intent.isVideo}), undefined, undefined, undefined, this.fastStart);
      } else if (intent.mode === 'join') {
        call = await this.sdk.joinCallByLink(intent.joinLink, media, undefined, undefined,
          JSON.stringify({is_video: intent.isVideo}), this.fastJoin);
      } else if (intent.mode === 'incoming') {
        await this.sdk.processPush(this.id, intent.vcp);
        if (this.cancelled) return;
        if (!intent.accept) {
          this.declineSent = true;
          await this.sdk.declineCall({conversationId: this.id,
            onFastHangup: this.fastHangupEnabled ? this.fastHangup : undefined});
          this.finish('ended'); return;
        }
        call = await this.sdk.acceptCall(media, this.id);
      } else throw new Error('unsupported-intent');
      if (this.mediaStopped) return;
      this.bind(call?.id);
      if (!this.active && !this.ended) this.emit('ringing');
    } catch {
      if (this.cancelled) return;
      this.finish('error');
      throw new Error('call-operation-failed');
    }
  }
  async fail(stage) {
    // Stop capture immediately even if signaling is slow or unavailable.
    if (this.cancelled) return;
    this.failureStage = stage;
    if (!this.id || this.declining) { this.finish('error'); return; }
    try { await this.hangup('error'); } catch { /* Already reported. */ }
  }
  async hangup(outcome = 'ended') {
    if (this.accessOnly) { this.finish(); return; }
    if (this.declineSent || !this.finish()) return;
    if (outcome === 'ended') this.failureStage = 'stage_call';
    try {
      await this.sdk.hangup({conversationId: this.id || undefined,
        onFastHangup: this.fastHangupEnabled ? this.fastHangup : undefined});
      this.emit(outcome);
    } catch { this.emit('error'); throw new Error('hangup-not-confirmed'); }
  }
  async toggle(kind, enabled) {
    if (this.mediaStopped || !this.id || this.declining || this.toggling.has(kind)) return;
    this.toggling.add(kind);
    try {
      const result = kind === 'audio'
        ? await this.sdk.toggleLocalAudio(enabled, this.id)
        : await this.sdk.toggleLocalVideo(enabled, this.id);
      if (this.mediaStopped) return;
      if (result === false) throw new Error('toggle-rejected');
      this.emit(kind + (enabled ? '_on' : '_off'));
    } catch {
      await this.fail('stage_media');
    } finally { this.toggling.delete(kind); }
  }
  audio(enabled) { return this.toggle('audio', Boolean(enabled)); }
  video(enabled) { return this.toggle('video', Boolean(enabled)); }
  async changeDevice(kind, id) {
    if (!['audioinput', 'videoinput', 'audiooutput'].includes(kind) || typeof id !== 'string')
      throw new Error('invalid-device');
    if (!this.cancelled) await this.sdk.changeDevice(kind, id);
  }
  stopTracks() {
    this.mediaStopped = true;
    for (const {stream} of this.waiting.splice(0)) stopStream(stream);
    for (const stream of this.streams) stopStream(stream);
    this.streams.clear();
  }
}
