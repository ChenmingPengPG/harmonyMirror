import { common } from '@kit.AbilityKit'
import { display } from '@kit.ArkUI'
import { backgroundTaskManager } from '@kit.BackgroundTasksKit'
import { socket } from '@kit.NetworkKit'
import hmcast from 'libhmcast.so'
import { recordingRequest } from './AudioSession'

export class VideoSession {
  private context: common.UIAbilityContext
  private report: (message: string, active: boolean) => void
  private peer: socket.TCPSocket = socket.constructTCPSocketInstance()
  private taskId?: number
  private stopped: boolean = false
  private streaming: boolean = false
  private sending: boolean = false
  private queue: ArrayBuffer[] = []
  private width: number = 0
  private height: number = 0

  constructor(context: common.UIAbilityContext, report: (message: string, active: boolean) => void) {
    this.context = context
    this.report = report
  }

  async start(): Promise<void> {
    this.report('正在连接 Mac…', true)
    try {
      this.peer.on('close', () => this.stop('Mac 已断开连接。'))
      this.peer.on('error', () => this.stop('请先在 Mac 上选择 H.265 并重新连接。'))
      await this.peer.connect({ address: { address: '127.0.0.1', port: 39282 }, timeout: 3000 })
      if (this.stopped) {
        return
      }
      const screen = display.getDefaultDisplaySync()
      this.width = screen.width
      this.height = screen.height
      this.report('请在系统弹窗中确认共享整个屏幕。', true)
      hmcast.start(this.width, this.height, (frame: ArrayBuffer) => {
        if (this.stopped || frame.byteLength === 0) {
          return
        }
        const packet = new ArrayBuffer(frame.byteLength + 4)
        new DataView(packet).setUint32(0, frame.byteLength)
        new Uint8Array(packet, 4).set(new Uint8Array(frame))
        this.enqueue(packet)
      }, (state: string) => {
        if (this.stopped) {
          return
        }
        if (state === 'started') {
          this.beginStream()
        } else {
          this.stop(state === 'stopped' ? '系统已停止共享画面。' : state)
        }
      })
    } catch (e) {
      this.stop('未能启动 H.265，请先在 Mac 上选择 H.265 并重新连接。')
    }
  }

  private dimensions(): ArrayBuffer {
    const data = new ArrayBuffer(12)
    const view = new DataView(data)
    view.setUint32(0, 0x484D5631) // HMV1
    view.setUint32(4, this.width)
    view.setUint32(8, this.height)
    return data
  }

  private onDisplay = (id: number): void => {
    if (this.stopped) {
      return
    }
    const screen = display.getDefaultDisplaySync()
    if (screen.id === id && (this.width !== screen.width || this.height !== screen.height)) {
      this.width = screen.width
      this.height = screen.height
      this.enqueue(this.dimensions())
    }
  }

  private onCancel = (event: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
    if (event.id === this.taskId) {
      this.stop('后台任务已取消，共享已停止。')
    }
  }

  private async beginStream(): Promise<void> {
    try {
      const request = await recordingRequest(this.context)
      if (this.stopped) {
        return
      }
      backgroundTaskManager.on('continuousTaskCancel', this.onCancel)
      const task = await backgroundTaskManager.startBackgroundRunning(this.context, request)
      if (task.continuousTaskId === undefined) {
        throw new Error('未获得录屏任务编号')
      }
      if (this.stopped) {
        await backgroundTaskManager.stopBackgroundRunning(this.context, task.continuousTaskId)
        return
      }
      this.taskId = task.continuousTaskId
      display.on('change', this.onDisplay)
      this.queue.unshift(this.dimensions())
      this.streaming = true
      this.report('正在通过 H.265 投屏。可切换到其他应用。', true)
      this.flush()
    } catch (e) {
      this.stop('无法启动录屏后台任务。请重新连接或使用 H.264。')
    }
  }

  private enqueue(data: ArrayBuffer): void {
    // Inter-frame prediction depends on previous packets. Never skip a partial GOP.
    if (this.queue.length >= 30) {
      this.stop('画面传输拥堵，请检查连接后重试。')
      return
    }
    this.queue.push(data)
    if (this.streaming) {
      this.flush()
    }
  }

  private async flush(): Promise<void> {
    if (this.sending) {
      return
    }
    this.sending = true
    try {
      while (!this.stopped && this.queue.length > 0) {
        const data = this.queue.shift()
        if (data) {
          await this.peer.send({ data })
        }
      }
    } catch (e) {
      this.stop('Mac 已断开连接。')
    } finally {
      this.sending = false
    }
  }

  stop(message: string): void {
    if (this.stopped) {
      return
    }
    this.stopped = true
    this.queue = []
    hmcast.stop()
    try {
      display.off('change', this.onDisplay)
    } catch (e) {}
    try {
      backgroundTaskManager.off('continuousTaskCancel', this.onCancel)
    } catch (e) {}
    if (this.taskId !== undefined) {
      backgroundTaskManager.stopBackgroundRunning(this.context, this.taskId).catch(() => {})
    }
    try {
      this.peer.close().catch(() => {})
    } catch (e) {}
    this.report(message, false)
  }
}
