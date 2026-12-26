// Only injected by windows_call_host_test.dart. Real browser media transport,
// a local SDK fixture, no device capture, MAX session, STUN or TURN service.
export const MediaOption = { AUDIO: 1, VIDEO: 2 };
export const ExternalIdType = { USER: 1 };
const id = 'local-media';
let callbacks, peers, sources, paint, audio;
export function init(value) { callbacks = value; }
export function authorize(value) {
  if (value !== 'offline-test') throw Error('unexpected authorization');
}
const report = (event) => window.MaximNative.postMessage(JSON.stringify({
  type: 'fixture', event
}));
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));

function makeSource(side) {
  const tone = new OscillatorNode(audio, { frequency: side ? 670 : 420 });
  const output = audio.createMediaStreamDestination();
  tone.connect(output);
  tone.start();
  const canvas = document.createElement('canvas');
  canvas.width = 160;
  canvas.height = 120;
  const ctx = canvas.getContext('2d');
  const stream = canvas.captureStream(12);
  stream.addTrack(output.stream.getAudioTracks()[0]);
  return {tone, stream, draw(frame) {
    ctx.fillStyle = side ? '#2050c0' : '#80c050';
    ctx.fillRect(0, 0, 160, 120);
    ctx.fillStyle = 'white';
    ctx.fillRect((frame * 8) % 140, 40, 20, 20);
  }};
}

async function received(peer, details = false) {
  let sound = false, picture = false;
  const progress = [];
  for (const r of (await peer.getStats()).values()) {
    if (r.type !== 'inbound-rtp') continue;
    if (details) progress.push([r.kind, r.packetsReceived,
      r.kind === 'audio' ? r.totalAudioEnergy : r.framesDecoded].join('/'));
    if (r.kind === 'audio' && r.totalAudioEnergy > 0 && r.packetsReceived > 3) sound = true;
    if (r.kind === 'video' && r.framesDecoded >= 3) picture = true;
  }
  return details ? [peer.connectionState, ...progress].join(',') : sound && picture;
}

async function negotiate(a, b, description) {
  await a.setLocalDescription(description);
  if (a.iceGatheringState !== 'complete') {
    await new Promise(resolve => {
      a.onicegatheringstatechange = () => {
        if (a.iceGatheringState === 'complete') resolve();
      };
    });
  }
  await b.setRemoteDescription(a.localDescription);
}

export async function callTo(_, modes) {
  if (!modes.includes(MediaOption.VIDEO)) throw Error('video required');
  audio = new AudioContext();
  await audio.resume();
  sources = [makeSource(0), makeSource(1)];
  let frame = 0;
  paint = setInterval(() => { ++frame; sources.forEach(s => s.draw(frame)); }, 75);
  peers = sources.map(({stream}) => {
    const pc = new RTCPeerConnection({ iceServers: [] });
    for (const track of stream.getTracks()) pc.addTrack(track, stream);
    return pc;
  });
  const [a, b] = peers;
  const output = document.createElement('video');
  output.autoplay = true;
  output.hidden = true;
  document.body.append(output);
  b.ontrack = ({track, streams}) => {
    if (track.kind === 'video') output.srcObject = streams[0];
  };
  callbacks.onLocalStream(sources[0].stream, 'video', id);
  a.ontrack = ({track, streams}) => {
    if (track.kind === 'video') callbacks.onRemoteStream({id: 'test-peer'}, streams[0], id);
  };
  await negotiate(a, b, await a.createOffer());
  await negotiate(b, a, await b.createAnswer());
  void (async () => {
    for (let i = 0; i < 80; i++) {
      await delay(125);
      if (a.connectionState === 'closed') return;
      const remote = document.querySelector('video.remote');
      if (remote && !remote.paused && remote.videoWidth > 0 &&
          await received(a) && await received(b)) {
        callbacks.onCallState(true, 'active', {id});
        return;
      }
    }
    const remote = document.querySelector('video.remote');
    report(['no-media', audio.state, remote?.paused, remote?.videoWidth,
      await received(a, true), await received(b, true)].join(' '));
  })().catch(() => report('stats-error'));
  return {id};
}

function toggle(track, enabled) {
  if (track.readyState !== 'live' || track.enabled === enabled) return false;
  track.enabled = enabled;
  return track.enabled === enabled;
}
export const toggleLocalAudio = enabled => toggle(sources[0].stream.getAudioTracks()[0], enabled);
export const toggleLocalVideo = enabled => toggle(sources[0].stream.getVideoTracks()[0], enabled);
export async function hangup() {
  const stopped = sources[0].stream.getTracks().every(t => t.readyState === 'ended');
  clearInterval(paint);
  for (const pc of peers) pc.close();
  for (const source of sources) {
    source.tone.stop();
    source.stream.getTracks().forEach(t => t.stop());
  }
  await audio.close();
  report(stopped && peers.every(p => p.connectionState === 'closed') ? 'closed' : 'tracks-open');
}
