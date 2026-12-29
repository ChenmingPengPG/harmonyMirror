import { common } from '@kit.AbilityKit'
import { AudioSession } from '../AudioSession'

@Entry
@Component
struct Index {
  @State active: boolean = false
  @State message: string = '先在 Mac 上连接手机并开启音频。'
  private session?: AudioSession

  private toggle(): void {
    if (this.session) {
      this.session.stop('已停止共享。')
      return
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext
    this.session = new AudioSession(context, (message: string, active: boolean) => {
      this.message = message
      this.active = active
      if (!active) {
        this.session = undefined
      }
    })
    this.session.start()
  }

  aboutToDisappear(): void {
    this.session?.stop('已停止共享。')
  }

  build() {
    Column({ space: 18 }) {
      Text('投屏音频').fontSize(30).fontWeight(FontWeight.Bold)
      Text('仅将系统播放声音传给已连接的 Mac。不会打开麦克风或保存音频。')
        .fontSize(17).lineHeight(27).textAlign(TextAlign.Center)
      Text(this.message).fontSize(16).lineHeight(25).textAlign(TextAlign.Center)
      Button(this.active ? '停止共享' : '开始共享')
        .backgroundColor(this.active ? '#B33232' : '#1349A7')
        .width('85%').height(52).fontSize(18)
        .onClick(() => this.toggle())
    }
    .padding(28)
    .width('100%')
    .height('100%')
    .constraintSize({ maxWidth: 500 })
    .justifyContent(FlexAlign.Center)
  }
}
