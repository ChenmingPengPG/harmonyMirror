import { common } from '@kit.AbilityKit'
import { AudioSession } from '../AudioSession'
import { VideoSession } from '../VideoSession'

@Entry
@Component
struct Index {
  @StorageProp('screenRequest') @Watch('requested') screenRequest: number = 0
  private lastRequest: number = 0
  @State audioActive: boolean = false
  @State videoActive: boolean = false
  @State audioMessage: string = '先在 Mac 上点「开启声音」。'
  @State videoMessage: string = ''
  private audio?: AudioSession
  private video?: VideoSession

  private toggleAudio(): void {
    if (this.audio) {
      this.audio.stop('已停止共享声音。')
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
    this.audio.start()
  }

  onPageShow(): void {
    this.requested()
  }

  private requested(): void {
    if (this.screenRequest === 0 || this.screenRequest === this.lastRequest) {
      return
    }
    this.lastRequest = this.screenRequest
    AppStorage.set('screenRequest', 0)
    if (this.video) {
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
    this.video.start()
  }

  aboutToDisappear(): void {
    this.audio?.stop('已停止共享声音。')
    this.video?.stop('已停止共享画面。')
  }

  @Builder
  private audioControls() {
    Text(this.audioMessage).fontSize(16).lineHeight(24).textAlign(TextAlign.Center)
    Button(this.audioActive ? '停止共享声音' : '开始共享声音')
      .backgroundColor(this.audioActive ? '#B33232' : '#1349A7')
      .width('90%').height(50).fontSize(17)
      .onClick(() => this.toggleAudio())
  }

  build() {
    Scroll() {
      Column({ space: 18 }) {
        Text('投屏助手').fontSize(30).fontWeight(FontWeight.Bold)
        Text('请在 Mac 上选择投屏编码。仅共享你允许的内容，不会打开麦克风或在手机上保存。')
          .fontSize(16).lineHeight(24).textAlign(TextAlign.Center)
        if (this.videoMessage.length > 0) {
          Text(this.videoMessage).fontSize(16).lineHeight(24).textAlign(TextAlign.Center)
          if (this.videoActive) {
            Button('停止共享画面')
              .backgroundColor('#B33232')
              .width('90%').height(50).fontSize(17)
              .onClick(() => this.video?.stop('已停止共享画面。'))
          }
          Divider().margin({ top: 6, bottom: 6 })
        }
        this.audioControls()
      }
      .padding(28)
      .width('100%')
      .constraintSize({ maxWidth: 500 })
    }
    .width('100%')
    .height('100%')
  }
}
