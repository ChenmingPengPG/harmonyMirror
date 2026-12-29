// macOS requests HEVC explicitly. Opening the phone app for audio must never request video.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const { EventEmitter } = require('node:events')
const { setImmediate: tick } = require('node:timers/promises')
const hvigor = path.join(process.env.DEVECO_CLI_CLT_PATH, 'hvigor', 'hvigor')
const ts = require(require.resolve('typescript', { paths: [hvigor] }))

function load(name, modules, storage) {
  const source = fs.readFileSync('AudioCompanion/entry/src/main/ets/' + name + '.ets', 'utf8')
  const js = ts.transpileModule(source, { compilerOptions: {
    module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020
  } }).outputText
  const api = {}
  new Function('exports', 'require', 'AppStorage', js)(api, key => modules[key], storage)
  return api
}

const der = Buffer.alloc(50, 0xff)
der[0] = 0xfb
const uid = 'ohos.aafwk.param.callerUid'
const request = { [uid]: 2000, mode: 'hevc', port: 65535, cert: der.toString('base64'),
  nonce: '0123456789abcdef'.repeat(2) }
const transport = {
  '@kit.ArkTS': { util: { Base64Helper: class {
    encodeToStringSync(bytes) { return Buffer.from(bytes).toString('base64') }
  } } },
  '@kit.DeviceCertificateKit': { cert: { EncodingFormat: { FORMAT_DER: 0 } } },
  '@kit.NetworkKit': { socket: { Protocol: { TLSv12: 'TLSv1.2', TLSv13: 'TLSv1.3' } } }
}
const links = load('Link', transport)

function checkRequest() {
  const requests = []
  const EntryAbility = load('entryability/EntryAbility', {
    '@kit.AbilityKit': { UIAbility: class {} }, '../Link': links
  }, { setOrCreate(key, value) { requests.push({ key, value }) } }).default
  const app = new EntryAbility()
  app.onCreate({})
  app.onNewWant({ parameters: { mode: 'hevc' } })
  app.onNewWant({ deviceId: 'remote', parameters: request })
  for (const invalid of [
    { [uid]: undefined }, { [uid]: '2000' }, { [uid]: 20123456 },
    { 'ohos.ability.params.abilityRecoveryRestart': true }, { mode: 'h264' },
    { port: 39282 }, { port: '65535' }, { port: 65536 }, { port: 55555.1 },
    { nonce: 'a'.repeat(31) }, { nonce: 'x'.repeat(32) },
    { cert: '' }, { cert: 'AA==' + request.cert }, { cert: 'A'.repeat(4097) }, { cert: 'abc\n' }
  ]) {
    app.onNewWant({ parameters: { ...request, ...invalid } })
  }
  assert.equal(requests.length, 0, 'untrusted or malformed launches cannot request capture')
  const start = Date.now()
  app.onCreate({ parameters: request })
  app.onNewWant({ parameters: { ...request, mode: 'audio', port: 49152 } })
  assert.deepEqual(requests.map(r => [r.key, r.value.mode, r.value.port]),
    [['mirrorLink', 'hevc', 65535], ['mirrorLink', 'audio', 49152]])
  assert.ok(requests.every(r => r.value.expires >= start + 120000 && r.value.expires <= Date.now() + 120000))
}

async function checkStream(scenario) {
  const sent = []
  const calls = []
  let onFrame, onState, active, stopped = 0, released = 0
  const peer = Object.assign(new EventEmitter(), {
    async bind(address) { calls.push('bind'); assert.deepEqual(address, { address: '127.0.0.1', port: 0 }) },
    async connect({ address, secureOptions, skipRemoteValidation }) {
      calls.push('connect')
      assert.deepEqual(address, { address: '127.0.0.1', port: request.port })
      assert.deepEqual(secureOptions.ca.split('\n'), ['-----BEGIN CERTIFICATE-----',
        request.cert.slice(0, 64), request.cert.slice(64), '-----END CERTIFICATE-----', ''])
      assert.ok(secureOptions.protocols.includes('TLSv1.2'))
      assert.equal(skipRemoteValidation, false)
      if (scenario === 'tlsFailed') throw new Error('untrusted certificate')
    },
    async getRemoteCertificate() {
      calls.push('verify')
      if (scenario === 'cancelled') this.emit('close')
      return { encodingFormat: 0, data: scenario === 'wrongPeer' ? Buffer.alloc(50) : der }
    },
    async send(data) { sent.push(Buffer.from(data)) },
    async close() { calls.push('close') }
  })
  const screen = { id: 0, width: 3184, height: 2232 }
  const display = Object.assign(new EventEmitter(), { getDefaultDisplaySync: () => screen })
  const tasks = Object.assign(new EventEmitter(), {
    async startBackgroundRunning() { return { continuousTaskId: 7 } },
    async stopBackgroundRunning(context, id) { assert.equal(id, 7); released++ }
  })
  const { VideoSession } = load('VideoSession', {
    '@kit.ArkUI': { display },
    '@kit.NetworkKit': { socket: { constructTLSSocketInstance: () => peer } },
    './Link': links,
    '@kit.BackgroundTasksKit': { backgroundTaskManager: tasks },
    './AudioSession': { recordingRequest: async () => ({}) },
    'libhmcast.so': { default: {
      start(width, height, frame, state) {
        assert.deepEqual([width, height], [3184, 2232])
        onFrame = frame
        onState = state
      },
      stop() { stopped++ }
    } }
  })
  const session = new VideoSession({}, (_, state) => { active = state })
  const link = links.linkFromWant({ parameters: request })
  if (scenario === 'expired') link.expires = Date.now() - 1
  if (scenario === 'wrongMode') link.mode = 'audio'
  await session.start(link)
  if (scenario !== 'stream' && scenario !== 'denied') {
    assert.equal(active, false)
    assert.equal(onFrame, undefined, 'never open the system prompt on authentication failure')
    assert.deepEqual(sent, [])
    if (scenario === 'expired' || scenario === 'wrongMode') assert.deepEqual(calls, ['close'])
    else if (scenario === 'tlsFailed') assert.deepEqual(calls, ['bind', 'connect', 'close'])
    else assert.deepEqual(calls, ['bind', 'connect', 'verify', 'close'])
    return
  }
  assert.deepEqual(calls, ['bind', 'connect', 'verify'])
  assert.deepEqual(sent, [Buffer.from(request.nonce)])
  assert.equal(await links.connectToMac(peer, link, 'hevc', () => false, () => {}), false,
    'a request authorizes a single connection only')
  onFrame(Uint8Array.from([0, 0, 1, 38, 1, 128]).buffer)
  assert.deepEqual(sent, [Buffer.from(request.nonce)], 'no media before permission and background task')
  const allow = scenario === 'stream'
  onState(allow ? 'started' : '未授权屏幕共享')
  await tick()
  if (allow) {
    assert.equal(active, true)
    Object.assign(screen, { width: 2232, height: 3184 })
    display.emit('change', 0)
    await tick()
    assert.deepEqual(sent.slice(1).map(b => b.toString('hex')), [
      '484d563100000c70000008b8', '00000006000001260180', '484d5631000008b800000c70'
    ])
    peer.emit('close')
  } else {
    assert.deepEqual(sent, [Buffer.from(request.nonce)])
  }
  assert.equal(active, false)
  assert.equal(stopped, 1)
  assert.equal(released, allow ? 1 : 0)
  assert.equal(display.listenerCount('change'), 0)
}

checkRequest()
const scenarios = ['expired', 'wrongMode', 'tlsFailed', 'wrongPeer', 'cancelled', 'denied', 'stream']
Promise.all(scenarios.map(checkStream)).then(() => {
  console.log('通过 HDC 来源、一次性 TLS 连接、证书匹配、拒绝授权、画面传输、旋转与断开释放检查')
}).catch(error => { console.error(error); process.exitCode = 1 })
