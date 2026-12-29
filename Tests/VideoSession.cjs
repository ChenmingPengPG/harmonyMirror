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

function checkRequest() {
  const requests = []
  const EntryAbility = load('entryability/EntryAbility', { '@kit.AbilityKit': { UIAbility: class {} } },
    { setOrCreate(key, value) { requests.push({ key, value }) } }).default
  const app = new EntryAbility()
  app.onCreate({})
  app.onNewWant({ parameters: { mode: 'audio' } })
  app.onNewWant({ parameters: { mode: 'h264' } })
  assert.equal(requests.length, 0)
  const video = { parameters: { mode: 'hevc' } }
  app.onNewWant(video)
  app.onCreate(video)
  assert.deepEqual(requests.map(r => r.key), ['screenRequest', 'screenRequest'])
  assert.ok(requests.every(r => r.value > 0))
}

async function checkStream(allow) {
  const sent = []
  let onFrame, onState, active, stopped = 0, released = 0
  const peer = Object.assign(new EventEmitter(), {
    async connect({ address }) { assert.deepEqual(address, { address: '127.0.0.1', port: 39282 }) },
    async send({ data }) { sent.push(Buffer.from(data)) },
    async close() {}
  })
  const screen = { id: 0, width: 3184, height: 2232 }
  const display = Object.assign(new EventEmitter(), { getDefaultDisplaySync: () => screen })
  const tasks = Object.assign(new EventEmitter(), {
    async startBackgroundRunning() { return { continuousTaskId: 7 } },
    async stopBackgroundRunning(context, id) { assert.equal(id, 7); released++ }
  })
  const { VideoSession } = load('VideoSession', {
    '@kit.ArkUI': { display },
    '@kit.NetworkKit': { socket: { constructTCPSocketInstance: () => peer } },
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
  await session.start()
  onFrame(Uint8Array.from([0, 0, 1, 38, 1, 128]).buffer)
  assert.equal(sent.length, 0, 'no data before permission and background task')
  onState(allow ? 'started' : '未授权屏幕共享')
  await tick()
  if (allow) {
    assert.equal(active, true)
    Object.assign(screen, { width: 2232, height: 3184 })
    display.emit('change', 0)
    await tick()
    assert.deepEqual(sent.map(b => b.toString('hex')), [
      '484d563100000c70000008b8', '00000006000001260180', '484d5631000008b800000c70'
    ])
    peer.emit('close')
  } else {
    assert.equal(sent.length, 0)
  }
  assert.equal(active, false)
  assert.equal(stopped, 1)
  assert.equal(released, allow ? 1 : 0)
  assert.equal(display.listenerCount('change'), 0)
}

checkRequest()
Promise.all([checkStream(false), checkStream(true)]).then(() => {
  console.log('通过 Mac 独立请求 H.265、拒绝授权、画面传输、旋转与断开释放检查')
}).catch(error => { console.error(error); process.exitCode = 1 })
