// Exercise the real ArkTS session without device permissions or a live socket.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const { EventEmitter } = require('node:events')
const { setImmediate: tick } = require('node:timers/promises')
const hvigor = path.join(process.env.DEVECO_CLI_CLT_PATH, 'hvigor', 'hvigor')
const ts = require(require.resolve('typescript', { paths: [hvigor] }))

function load(name, modules) {
  const source = fs.readFileSync('AudioCompanion/entry/src/main/ets/' + name + '.ets', 'utf8')
  const js = ts.transpileModule(source, { compilerOptions: {
    module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020
  } }).outputText
  const api = {}
  new Function('exports', 'require', 'canIUse', js)(api, key => modules[key],
    key => key === 'SystemCapability.Multimedia.Audio.PlaybackCapture')
  return api
}

async function check(scenario) {
  const sent = []
  const nonce = '0123456789abcdef'.repeat(2)
  const der = Buffer.from([48, 255, 254, 251])
  let active, authorize, task, released = 0
  const peer = Object.assign(new EventEmitter(), {
    async bind(address) { assert.deepEqual(address, { address: '127.0.0.1', port: 0 }) },
    async connect({ address }) { assert.deepEqual(address, { address: '127.0.0.1', port: 49152 }) },
    async getRemoteCertificate() {
      return { encodingFormat: 0, data: scenario === 'wrongPeer' ? Buffer.alloc(3) : der }
    },
    async send(data) { sent.push(data) },
    async close() {}
  })
  const capture = Object.assign(new EventEmitter(), {
    state: 2,
    requestPlaybackCaptureStart(callback) { authorize = callback },
    async stop() { this.emit('stateChange', 3) },
    async release() { released++ }
  })
  const tasks = Object.assign(new EventEmitter(), {
    BackgroundTaskMode: { MODE_AUDIO_RECORDING: 3 },
    BackgroundTaskSubmode: { SUBMODE_NORMAL_NOTIFICATION: 2, SUBMODE_AUDIO_RECORD_NORMAL_NOTIFICATION: 6 },
    ContinuousTaskRequest: class {},
    async startBackgroundRunning(context, request) {
      // HarmonyOS rejects (3,6) after user consent. No audio may precede a valid task.
      assert.deepEqual(request.backgroundTaskModes, [3])
      assert.deepEqual(request.backgroundTaskSubmodes, [2])
      assert.deepEqual(sent, [nonce])
      if (scenario === 'deniedTask') throw new Error('task rejected')
      task = 42
      return { continuousTaskId: task }
    },
    async stopBackgroundRunning(context, id) { assert.equal(id, task); task = undefined }
  })
  const modules = {
    '@kit.AbilityKit': { wantAgent: { getWantAgent: async () => ({}),
      OperationType: { START_ABILITY: 1 }, WantAgentFlags: { UPDATE_PRESENT_FLAG: 1 } } },
    '@kit.AudioKit': { audio: {
      AudioSamplingRate: { SAMPLE_RATE_48000: 48000 }, AudioChannel: { CHANNEL_2: 2 },
      AudioSampleFormat: { SAMPLE_FORMAT_S16LE: 1 }, AudioEncodingType: { ENCODING_TYPE_RAW: 0 },
      SourceType: { SOURCE_TYPE_MIC: 0 }, AudioPlaybackCaptureMode: { MODE_DEFAULT: 0 },
      AudioState: { STATE_RUNNING: 2, STATE_STOPPED: 3, STATE_RELEASED: 4, STATE_PAUSED: 5 },
      PlaybackCaptureStartState: { STATE_SUCCESS: 0, STATE_NOT_AUTHORIZED: 2 },
      async createAudioCapturer(options) { assert.equal(options.playbackCaptureMode, 0); return capture }
    } },
    '@kit.ArkTS': { util: { Base64Helper: class {
      encodeToStringSync(bytes) { return Buffer.from(bytes).toString('base64') }
    } } },
    '@kit.DeviceCertificateKit': { cert: { EncodingFormat: { FORMAT_DER: 0 } } },
    '@kit.NetworkKit': { socket: { constructTLSSocketInstance: () => peer,
      Protocol: { TLSv12: 'TLSv1.2', TLSv13: 'TLSv1.3' } } },
    '@kit.BackgroundTasksKit': { backgroundTaskManager: tasks }
  }
  const links = load('Link', modules)
  modules['./Link'] = links
  const link = links.linkFromWant({ parameters: {
    'ohos.aafwk.param.callerUid': 2000, mode: 'audio', port: 49152, cert: der.toString('base64'), nonce
  } })
  const { AudioSession } = load('AudioSession', modules)
  const session = new AudioSession({ abilityInfo: {} }, (_, state) => { active = state })
  await session.start(link)
  if (scenario === 'wrongPeer') {
    assert.equal(authorize, undefined)
    assert.deepEqual(sent, [])
    assert.equal(active, false)
    return
  }
  const bytes = new Uint8Array([1, 2, 3, 4])
  capture.emit('readData', bytes.buffer)
  assert.deepEqual(sent, [nonce])
  if (scenario === 'lateConsent') await session.stop('cancel')
  authorize(scenario === 'denied' ? 2 : 0)
  await tick()
  if (scenario === 'stream') {
    assert.equal(active, true)
    assert.equal(task, 42)
    assert.deepEqual(sent, [nonce, 'HMA1'])
    capture.emit('readData', bytes.buffer)
    bytes.fill(0)
    await tick()
    assert.deepEqual([...new Uint8Array(sent[2])], [1, 2, 3, 4])
    peer.emit('close')
    await tick()
  } else {
    assert.deepEqual(sent, [nonce])
  }
  assert.equal(active, false)
  assert.equal(released, 1)
  assert.equal(task, undefined)
}

Promise.all(['wrongPeer', 'denied', 'lateConsent', 'deniedTask', 'stream'].map(check)).then(() => {
  console.log('通过音频连接认证、内录授权、后台任务模式、音频发送和断开释放检查')
}).catch(error => { console.error(error); process.exitCode = 1 })
