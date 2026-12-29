import { common, wantAgent } from '@kit.AbilityKit'
import { audio } from '@kit.AudioKit'
import { backgroundTaskManager } from '@kit.BackgroundTasksKit'
import { socket } from '@kit.NetworkKit'

export async function recordingRequest(context: common.UIAbilityContext):
  Promise<backgroundTaskManager.ContinuousTaskRequest> {
  const request = new backgroundTaskManager.ContinuousTaskRequest()
  request.backgroundTaskModes = [backgroundTaskManager.BackgroundTaskMode.MODE_AUDIO_RECORDING]
  // audioRecording requires the generic notification. Audio-specific submodes
  // belong to MODE_AV_PLAYBACK_AND_RECORD and are rejected with this mode.
  request.backgroundTaskSubmodes = [backgroundTaskManager.BackgroundTaskSubmode.SUBMODE_NORMAL_NOTIFICATION]
  request.wantAgent = await wantAgent.getWantAgent({
    wants: [{ bundleName: context.abilityInfo.bundleName, abilityName: context.abilityInfo.name }],
    operationType: wantAgent.OperationType.START_ABILITY,
    requestCode: 1,
    wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
  })
  return request
}

export class AudioSession {
  private context: common.UIAbilityContext
  private report: (message: string, active: boolean) => void
  private peer: socket.TCPSocket = socket.constructTCPSocketInstance()
  private capturer?: audio.AudioCapturer
  private taskId?: number
  private stopped: boolean = false
  private streaming: boolean = false
  private sending: boolean = false
  private queue: ArrayBuffer[] = []

  constructor(context: common.UIAbilityContext, report: (message: string, active: boolean) => void) {
    this.context = context
    this.report = report
  }

  async start(): Promise<void> {
    this.report('正在连接 Mac…', true)
    let connected = false
    try {
      if (!canIUse('SystemCapability.Multimedia.Audio.PlaybackCapture')) {
        this.stop('这台设备不支持系统音频内录。')
        return
      }
      this.peer.on('close', () => this.stop('Mac 已断开连接。'))
      this.peer.on('error', () => this.stop('请先在 Mac 上重新点「开启声音」，再开始共享。'))
      await this.peer.connect({ address: { address: '127.0.0.1', port: 39281 }, timeout: 3000 })
      connected = true
      if (this.stopped) {
        return
      }
      const capture = await audio.createAudioCapturer({
        streamInfo: {
          samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_48000,
          channels: audio.AudioChannel.CHANNEL_2,
          sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
          encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
        },
        // API 26 requires this placeholder even for internal playback. Use
        // requestPlaybackCaptureStart() exclusively, never microphone start().
        capturerInfo: { source: audio.SourceType.SOURCE_TYPE_MIC, capturerFlags: 0 },
        playbackCaptureMode: audio.AudioPlaybackCaptureMode.MODE_DEFAULT
      })
      if (this.stopped) {
        await capture.release()
        return
      }
      this.capturer = capture
      capture.on('stateChange', (state: audio.AudioState) => {
        if (state === audio.AudioState.STATE_STOPPED || state === audio.AudioState.STATE_RELEASED ||
          state === audio.AudioState.STATE_PAUSED) {
          this.stop('系统已停止音频共享。')
        }
      })
      capture.on('readData', (chunk: ArrayBuffer) => {
        if (!this.streaming || this.stopped) {
          return
        }
        // The callback owns this buffer. Keep only recent audio if the link stalls.
        if (this.queue.length >= 5) {
          this.queue.shift()
        }
        this.queue.push(chunk.slice(0))
        this.flush()
      })
      this.report('请在手机系统弹窗中确认是否允许共享。', true)
      capture.requestPlaybackCaptureStart((state: audio.PlaybackCaptureStartState) => {
        if (this.stopped) {
          return
        }
        if (state === audio.PlaybackCaptureStartState.STATE_SUCCESS) {
          this.beginStream()
        } else {
          this.stop(state === audio.PlaybackCaptureStartState.STATE_NOT_AUTHORIZED ?
            '未授权，未发送音频。' : '系统无法启动内录。')
        }
      })
    } catch (e) {
      this.stop(connected ? '系统无法启动内录，请检查设备支持和共享授权。' :
        '连接失败。请先在 Mac 上重新点「开启声音」，再开始共享。')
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
        throw new Error('未获得后台任务编号')
      }
      if (this.stopped) {
        await backgroundTaskManager.stopBackgroundRunning(this.context, task.continuousTaskId)
        return
      }
      this.taskId = task.continuousTaskId
      await this.peer.send({ data: 'HMA1' })
      if (!this.stopped) {
        this.streaming = true
        this.report('正在共享。可切换到其他应用，点系统通知返回。', true)
      }
    } catch (e) {
      this.stop('未能建立后台音频连接，共享已停止。')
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
      this.stop('连接已中断。')
    } finally {
      this.sending = false
    }
  }

  async stop(message: string): Promise<void> {
    if (this.stopped) {
      return
    }
    this.stopped = true
    this.queue = []
    try {
      this.peer.close().catch(() => {})
    } catch (e) {
      // The transport may already be closed.
    }
    try {
      backgroundTaskManager.off('continuousTaskCancel', this.onCancel)
    } catch (e) {
      // The connection may have failed before the task was registered.
    }
    if (this.taskId !== undefined) {
      try {
        backgroundTaskManager.stopBackgroundRunning(this.context, this.taskId).catch(() => {})
      } catch (e) {
        // A cancelled task may no longer exist. Still release the capturer.
      }
    }
    const capture = this.capturer
    if (capture) {
      try {
        if (capture.state === audio.AudioState.STATE_RUNNING) {
          await capture.stop()
        }
      } catch (e) {
        // The system may already have interrupted playback capture.
      }
      try {
        await capture.release()
      } catch (e) {
        message = '无法释放内录资源，请退出应用。'
      }
    }
    this.report(message, false)
  }
}
