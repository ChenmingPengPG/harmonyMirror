import { UIAbility, Want } from '@kit.AbilityKit'
import { window } from '@kit.ArkUI'
import { linkFromWant } from '../Link'

export default class EntryAbility extends UIAbility {
  onCreate(want: Want): void {
    this.route(want)
  }

  onNewWant(want: Want): void {
    this.route(want)
  }

  private route(want: Want): void {
    const link = linkFromWant(want)
    if (link) {
      AppStorage.setOrCreate('mirrorLink', link)
    }
  }

  onWindowStageCreate(stage: window.WindowStage): void {
    stage.loadContent('pages/Index').catch((error: Error) => {
      console.error('投屏助手页面加载失败', error.message)
    })
  }
}
