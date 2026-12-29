import { UIAbility, Want } from '@kit.AbilityKit'
import { window } from '@kit.ArkUI'

export default class EntryAbility extends UIAbility {
  onCreate(want: Want): void {
    this.route(want)
  }

  onNewWant(want: Want): void {
    this.route(want)
  }

  private route(want: Want): void {
    // Only the explicit Mac H.265 connection command requests a system dialog.
    // Opening the icon or returning from a notification must never start capture.
    if (want.parameters?.mode === 'hevc') {
      AppStorage.setOrCreate('screenRequest', Date.now())
    }
  }

  onWindowStageCreate(stage: window.WindowStage): void {
    stage.loadContent('pages/Index').catch((error: Error) => {
      console.error('投屏助手页面加载失败', error.message)
    })
  }
}
