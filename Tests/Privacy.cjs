// Run the real page logic without ArkUI rendering, preferences, or device permissions.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const hvigor = path.join(process.env.DEVECO_CLI_CLT_PATH, 'hvigor', 'hvigor')
const ts = require(require.resolve('typescript', { paths: [hvigor] }))
const source = name => fs.readFileSync('AudioCompanion/entry/src/main/ets/' + name + '.ets', 'utf8')
const compile = code => ts.transpileModule(code, { compilerOptions: {
  module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020
} }).outputText
const privacy = {}
new Function('exports', compile(source('Privacy')))(privacy)
const logic = source('pages/Index').split('  @Builder')[0]
  .replace(/@Entry\s+@Component\s+struct Index/, 'export class Index')
  .replace(/@(State|StorageProp\('mirrorLink'\)|Watch\('requested'\))\s+/g, '') + '}'
const events = []
function session(mode) {
  return class {
    constructor(_, report) { this.report = report }
    start(link) { assert.equal(link.mode, mode); events.push(mode); this.report('', true) }
    stop() { events.push('stop ' + mode); this.report('', false) }
  }
}

let page, decision, timer
const modules = {
  '../Privacy': privacy,
  '../Link': { Link: class { mode = ''; expires = 0 } },
  '../AudioSession': { AudioSession: session('audio') },
  '../VideoSession': { VideoSession: session('hevc') },
  '@kit.ArkData': { preferences: { getPreferencesSync: () => ({
    getSync: () => decision,
    putSync: (_, value) => { decision = value },
    async flush() {}
  }) } }
}
// Simulate the StorageProp watch both for new requests and when the page consumes one.
const storage = { set(key, link) {
  assert.equal(key, 'mirrorLink')
  page.link = link
  page.requested()
} }
const api = {}
new Function('exports', 'require', 'AppStorage', 'setTimeout', 'clearTimeout', compile(logic))(
  api, name => modules[name], storage, fn => { timer = fn; return 1 }, () => { timer = undefined })
function open() {
  page = new api.Index()
  page.getUIContext = () => ({ getHostContext: () => ({}) })
  page.aboutToAppear()
  page.onPageShow()
}
function request(mode, remaining = 120000) {
  storage.set('mirrorLink', { mode, expires: Date.now() + remaining })
}

open()
assert.equal(page.page, 'welcome')
request('hevc')
page.page = 'policy'
page.onPageShow()
assert.equal(page.page, 'policy', 'a new request must not interrupt reading')
page.onBackPress()
assert.equal(page.page, 'welcome')
assert.deepEqual(events, [], 'the privacy choice precedes any connection')
page.decide(false)
assert.equal(decision, 'declined')
assert.equal(page.page, 'home')
page.page = 'policy'
page.onBackPress()
assert.equal(page.page, 'home', 'refusal is a decision, so do not ask again')
page.decide(true)
page.toggleAudio()
assert.deepEqual(events, [], 'subsequent agreement cannot revive a rejected request')
assert.equal(decision, privacy.revision)

open()
assert.equal(page.allowed, true)
request('hevc', -1)
request('audio')
assert.equal(page.audioReady, true)
timer()
page.toggleAudio()
assert.deepEqual(events, [], 'an expired request must be retried from the Mac')
request('hevc')
request('audio')
assert.deepEqual(events, ['hevc'], 'audio requires its own confirmation')
page.toggleAudio()
page.decide(false)
assert.deepEqual(events.slice(0, 2), ['hevc', 'audio'])
assert.deepEqual(events.slice(2).sort(), ['stop audio', 'stop hevc'])
assert.equal(decision, 'declined')

open()
assert.equal(page.allowed, false)
assert.equal(page.page, 'home')
request('hevc')
request('audio')
page.toggleAudio()
assert.equal(events.length, 4, 'a saved refusal blocks both channels')

decision = 'previous policy'
open()
assert.equal(page.page, 'welcome')
request('hevc')
assert.equal(events.length, 4, 'a policy change requires fresh consent')
page.decide(true)
assert.equal(events[4], 'hevc', 'a pending Mac request starts after consent')
page.video.stop()
page.onPageShow()
assert.equal(events.length, 6, 'returning to the app must not replay a consumed request')
request('audio')
page.decide(false)
page.decide(true)
page.toggleAudio()
assert.equal(events.length, 6, 'withdrawing cancels unconfirmed audio too')
assert.equal(timer, undefined)
console.log('通过隐私选择、过期请求、单次启动、独立内录确认与撤回检查')
