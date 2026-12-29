import { common } from '@kit.AbilityKit'
import { preferences } from '@kit.ArkData'
import { AudioSession } from '../AudioSession'
import { VideoSession } from '../VideoSession'
import { Link } from '../Link'
import { policy, revision, Section } from '../Privacy'

@Entry
@Component
struct Index {
  @StorageProp('mirrorLink') @Watch('requested') link: Link = new Link()
  @State page: string = 'welcome'
  @State allowed: boolean = false
  private hasDecided: boolean = false
  @State audioActive: boolean = false
  @State videoActive: boolean = false
  @State audioMessage: string = '在电脑上点「开启声音」，再在这里确认。'
  @State videoMessage: string = '在电脑上选 H.265 并连接，手机会请求系统授权。'
  @State notice: string = ''
  @State audioReady: boolean = false
  private pendingAudio?: Link
  private audio?: AudioSession
  private video?: VideoSession
  private expiry: number = -1
  private settings?: preferences.Preferences

  aboutToAppear(): void {
    try {
      this.settings = preferences.getPreferencesSync(this.getUIContext().getHostContext() as common.UIAbilityContext,
        { name: 'privacy' })
      const decision = this.settings.getSync('decision', '')
      this.allowed = decision === revision
      if (this.allowed || decision === 'declined') {
        this.hasDecided = true
        this.page = 'home'
      }
    } catch (e) {
      this.notice = '无法读取隐私选择，请重新确认。'
    }
  }

  onPageShow(): void {
    this.requested()
  }

  onBackPress(): boolean {
    if (this.page === 'policy' || this.page === 'guide') {
      this.page = this.hasDecided ? 'home' : 'welcome'
      this.requested()
      return true
    }
    return false
  }

  private decide(allow: boolean): void {
    this.hasDecided = true
    this.allowed = allow
    this.page = 'home'
    this.notice = ''
    if (!allow) {
      this.endSharing()
    }
    try {
      if (!this.settings) {
        throw new Error('preferences unavailable')
      }
      this.settings.putSync('decision', allow ? revision : 'declined')
      this.settings.flush().catch(() => {
        this.notice = '隐私选择未保存。可在设置中清除应用数据后重新确认。'
      })
    } catch (e) {
      this.notice = '隐私选择仅本次有效。可在设置中清除应用数据。'
    }
    if (allow) {
      this.requested()
    }
  }

  private clearAudioRequest(): void {
    clearTimeout(this.expiry)
    this.pendingAudio = undefined
    this.audioReady = false
  }

  private toggleAudio(): void {
    if (this.audio) {
      this.audio.stop('已停止共享声音。')
      return
    }
    const request = this.pendingAudio
    this.clearAudioRequest()
    if (!this.allowed || !request || request.expires <= Date.now()) {
      this.audioMessage = '请在电脑上重新点「开启声音」。'
      return
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext
    this.audio = new AudioSession(context, (message: string, active: boolean) => {
      this.audioMessage = message
      this.audioActive = active
      if (!active) {
        this.audio = undefined
      }
    })
    this.audio.start(request)
  }

  private requested(): void {
    if (!this.link.mode || this.page === 'welcome' || this.page === 'policy') {
      return
    }
    const request = this.link
    AppStorage.set('mirrorLink', new Link())
    if (!this.allowed || request.expires <= Date.now()) {
      this.notice = this.allowed ? '连接请求已过期，请在电脑上重新连接。' : '未同意隐私政策，共享未启动。'
      return
    }
    this.page = 'home'
    this.notice = ''
    if (request.mode === 'audio') {
      if (!this.audio) {
        this.clearAudioRequest()
        this.pendingAudio = request
        this.audioReady = true
        this.audioMessage = '仅共享系统允许内录的播放声音，不会开启麦克风。'
        this.expiry = setTimeout(() => {
          this.clearAudioRequest()
          this.audioMessage = '请求已过期，请在电脑上重新点「开启声音」。'
        }, request.expires - Date.now())
      }
      return
    }
    if (this.video || request.mode !== 'hevc') {
      return
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext
    this.video = new VideoSession(context, (message: string, active: boolean) => {
      this.videoMessage = message
      this.videoActive = active
      if (!active) {
        this.video = undefined
      }
    })
    this.video.start(request)
  }

  private endSharing(): void {
    AppStorage.set('mirrorLink', new Link())
    this.clearAudioRequest()
    this.audio?.stop('已停止共享声音。')
    this.video?.stop('已停止共享画面。')
  }

  aboutToDisappear(): void {
    this.endSharing()
  }

  @Builder
  private section(title: string, body: string | (() => string), important: boolean = false) {
    Column({ space: 8 }) {
      Text(title).fontSize(19).fontWeight(FontWeight.Bold).fontColor('#102E50')
      Text(typeof body === 'string' ? body : body()).fontSize(16).lineHeight(25)
        .fontColor(important ? '#852E16' : '#354D66')
        .fontWeight(important ? FontWeight.Medium : FontWeight.Regular)
    }
    .alignItems(HorizontalAlign.Start).width('100%').padding(18).backgroundColor('#FFFFFF').borderRadius(18)
  }

  @Builder
  private action(label: string, callback: () => void, color: string = '#1349A7') {
    Button(label).fontSize(16).width('100%').height(48).backgroundColor(color).onClick(callback)
  }

  @Builder
  private decisions() {
    Row({ space: 12 }) {
      Button('不同意').layoutWeight(1).height(48).backgroundColor('#395671').onClick(() => this.decide(false))
      Button('同意').layoutWeight(1).height(48).backgroundColor('#1349A7').onClick(() => this.decide(true))
    }
  }

  @Builder
  private welcome() {
    this.section('共享前请了解',
      '为在配套电脑上显示和播放，助手在你分别授权后处理整屏图像、屏幕尺寸和系统播放音频。后台共享会持续到停止或断开。不会使用麦克风。')
    this.section('只连接信任的电脑',
      '通过本地调试通道加密发送，不上传服务器。电脑可录制敏感画面、通知或声音，调试授权也允许电脑控制手机。请先隐藏隐私内容。', true)
    Text('可随时在隐私政策中撤回同意。不同意仍可查看指南。').fontSize(15).fontColor('#354D66')
    this.action('阅读完整隐私政策', () => { this.page = 'policy' }, '#395671')
    this.decisions()
  }

  @Builder
  private home() {
    if (!this.allowed) {
      this.section('共享已关闭', '可查看连接指南。开启助手共享前，请阅读并同意隐私政策。')
    } else {
      // Read observable state inside Text. Builder arguments passed by value stay at the initial status.
      this.section('屏幕画面', () => this.videoMessage)
      if (this.videoActive) {
        this.action('停止共享画面', () => { this.video?.stop('已停止共享画面。') }, '#A92E34')
      }
      this.section('系统声音', () => this.audioMessage)
      if (this.audioActive) {
        this.action('停止共享声音', () => this.toggleAudio(), '#A92E34')
      } else if (this.audioReady) {
        this.action('开始共享声音', () => this.toggleAudio())
      }
      Text('电脑可以看到并录制共享内容。请在共享前隐藏通知。').fontSize(15).fontColor('#75421F')
    }
    this.action('连接指南', () => { this.page = 'guide' })
    this.action('隐私政策', () => { this.page = 'policy' }, '#395671')
  }

  @Builder
  private guide() {
    this.section('1   准备电脑', '电脑需运行 macOS 13 或更高版本，并安装 HarmonyMirror 1.3.0 或更高版本。手机和电脑端均无需注册。')
    this.section('2   授权连接', '用数据线连接已解锁的手机。仅当你信任这台电脑时，才在手机的开发人员选项中开启 USB 调试并确认授权。调试允许电脑读取设备信息、操作手机和安装应用。', true)
    this.section('3   选择共享内容', '电脑选择 USB 和 H.265 后点「连接」，在手机系统弹窗中选择整个屏幕。需要声音时，在电脑点「开启声音」，在手机点「开始共享声音」并确认。两项可分别拒绝。')
    this.section('4   停止与断开', '回到首页分别停止画面和声音。基础 H.264 和键鼠由电脑端单独控制。完全断开请退出电脑客户端，在开发人员选项中关闭调试并撤销调试授权。')
  }

  build() {
    Column() {
      if (this.page === 'policy' || this.page === 'guide') {
        Row() {
          Button('返回').fontColor('#1349A7').backgroundColor('#E1ECFF').onClick(() => this.onBackPress())
          Text(this.page === 'policy' ? '隐私政策' : '连接指南').fontWeight(FontWeight.Bold).fontSize(21)
            .fontColor('#102E50').margin({ left: 16 })
          Blank()
        }.width('100%').padding({ left: 22, top: 12, bottom: 8 })
      }
      Scroll() {
        Column({ space: 14 }) {
          Row({ space: 14 }) {
            Image($r('app.media.app_icon')).width(54).height(54).borderRadius(14)
            Column({ space: 4 }) {
              Text($r('app.string.app_name')).fontSize(25).fontWeight(FontWeight.Bold).fontColor('#102E50')
              Text('HarmonyMirror   /   1.3.0').fontSize(14).fontColor('#435C78')
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          }.width('100%').margin({ bottom: 8 })
          if (this.notice) {
            Text(this.notice).fontSize(16).fontColor('#972B1C')
          }
          if (this.page === 'policy') {
            if (this.allowed) {
              this.action('撤回同意并停止助手共享', () => this.decide(false), '#A92E34')
            }
            ForEach(policy, (item: Section, index: number) => {
              this.section(item.heading, item.body, index === 1)
            }, (item: Section) => item.heading)
            if (!this.allowed) {
              this.decisions()
            }
          } else if (this.page === 'guide') {
            this.guide()
          } else if (this.page === 'welcome') {
            this.welcome()
          } else {
            this.home()
          }
        }
        .constraintSize({ maxWidth: 560 }).width('100%').padding({ left: 22, right: 22, top: 24, bottom: 36 })
      }
      .id(this.page).width('100%').layoutWeight(1).align(Alignment.Top)
    }
    .width('100%').height('100%').backgroundColor('#F2F6FC')
  }
}
