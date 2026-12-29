#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avcodec_videoencoder.h>
#include <multimedia/player_framework/native_avscreen_capture.h>
#include <napi/native_api.h>
#include <native_window/external_window.h>

namespace {
constexpr int MaxEdge = 1920;
constexpr int FramesPerSecond = 30;
constexpr size_t MaxQueuedFrames = 4;
constexpr size_t MaxPacket = 8 * 1024 * 1024;
using Bytes = std::vector<uint8_t>;

// Keep Annex B intact. If an encoder returns four-byte NAL sizes instead,
// replace them in place so the receiver always sees complete start-coded NALs.
bool ToAnnexB(Bytes &packet)
{
    if (packet.size() < 5) return false;
    if (packet[0] == 0 && packet[1] == 0 &&
        (packet[2] == 1 || (packet[2] == 0 && packet[3] == 1))) return true;
    for (size_t offset = 0; offset < packet.size();) {
        if (packet.size() - offset < 6) return false;
        auto *p = packet.data() + offset;
        const uint32_t size = (uint32_t(p[0]) << 24) | (p[1] << 16) | (p[2] << 8) | p[3];
        if (size < 2 || size > packet.size() - offset - 4) return false;
        p[0] = p[1] = p[2] = 0;
        p[3] = 1;
        offset += 4 + size;
    }
    return true;
}

struct Event {
    std::string state;
    Bytes data;
};

struct Session {
    napi_threadsafe_function events = nullptr;
    napi_ref frameCallback = nullptr;
    std::thread worker;
    std::atomic<size_t> queued{0};
    std::atomic<bool> stopping{false};
    std::mutex lock;
    std::condition_variable changed;
    bool authorized = false;
    std::string result;

    void Finish(std::string message)
    {
        std::lock_guard<std::mutex> guard(lock);
        if (!stopping) {
            result = std::move(message);
            stopping = true;
            changed.notify_one();
        }
    }

    bool Post(Event event)
    {
        auto message = std::make_unique<Event>(std::move(event));
        if (napi_call_threadsafe_function(events, message.get(), napi_tsfn_nonblocking) != napi_ok) {
            Finish("画面回调已关闭");
            return false;
        }
        message.release();
        return true;
    }
};

// Only the ArkTS thread reads or changes this pointer. The TSFN owns its session
// until its last queued event has been delivered and the worker has exited.
thread_local Session *active = nullptr;

void OnState(OH_AVScreenCapture *, OH_AVScreenCaptureStateCode state, void *context)
{
    auto &session = *static_cast<Session *>(context);
    switch (state) {
        case OH_SCREEN_CAPTURE_STATE_STARTED: {
            std::lock_guard<std::mutex> guard(session.lock);
            session.authorized = true;
            session.changed.notify_one();
            break;
        }
        case OH_SCREEN_CAPTURE_STATE_CANCELED:
            session.Finish("未授权屏幕共享");
            break;
        case OH_SCREEN_CAPTURE_STATE_STOPPED_BY_USER:
            session.Finish("stopped");
            break;
        case OH_SCREEN_CAPTURE_STATE_INTERRUPTED_BY_OTHER:
        case OH_SCREEN_CAPTURE_STATE_STOPPED_BY_CALL:
        case OH_SCREEN_CAPTURE_STATE_STOPPED_BY_USER_SWITCHES:
            session.Finish("系统已中断屏幕共享");
            break;
        default:
            // Pauses, resumes and private scenes are handled by the system.
            break;
    }
}

void OnSelection(OH_AVScreenCapture *, OH_AVScreenCapture_UserSelectionInfo *selection, void *context)
{
    // Desktop input is mapped to the whole display. Reject a window or app
    // selection so a click cannot target something outside the shared view.
    int32_t type = -1;
    if (!selection || OH_AVScreenCapture_GetCaptureTypeSelected(selection, &type) != AV_SCREEN_CAPTURE_ERR_OK ||
        type != 0) {
        static_cast<Session *>(context)->Finish("仅支持整屏操作，已停止共享。");
    }
}

void OnError(OH_AVScreenCapture *, int32_t error, void *context)
{
    static_cast<Session *>(context)->Finish("系统录屏错误 " + std::to_string(error));
}

// A single worker drives the encoder in synchronous mode. The system callbacks
// above only signal it, so stopping or releasing capture never re-enters a callback.
struct Pipeline {
    Session &session;
    OH_AVCodec *codec = nullptr;
    OHNativeWindow *surface = nullptr;
    OH_AVScreenCapture *capture = nullptr;
    bool encoding = false;
    bool capturing = false;

    ~Pipeline()
    {
        if (capturing) OH_AVScreenCapture_StopScreenCapture(capture);
        if (capture) OH_AVScreenCapture_Release(capture);
        if (encoding) OH_VideoEncoder_Stop(codec);
        if (surface) OH_NativeWindow_DestroyNativeWindow(surface);
        if (codec) OH_VideoEncoder_Destroy(codec);
    }

    bool Check(int status, const char *action)
    {
        if (status == 0) return true;
        session.Finish(std::string(action) + "失败，错误码 " + std::to_string(status));
        return false;
    }

    bool PrepareEncoder(int width, int height)
    {
        codec = OH_VideoEncoder_CreateByMime(OH_AVCODEC_MIMETYPE_VIDEO_HEVC);
        OH_AVFormat *format = OH_AVFormat_Create();
        if (!codec || !format) {
            if (format) OH_AVFormat_Destroy(format);
            session.Finish("无法创建 H.265 编码器");
            return false;
        }
        OH_AVFormat_SetIntValue(format, OH_MD_KEY_WIDTH, width);
        OH_AVFormat_SetIntValue(format, OH_MD_KEY_HEIGHT, height);
        OH_AVFormat_SetIntValue(format, OH_MD_KEY_PIXEL_FORMAT, AV_PIXEL_FORMAT_SURFACE_FORMAT);
        OH_AVFormat_SetDoubleValue(format, OH_MD_KEY_FRAME_RATE, FramesPerSecond);
        OH_AVFormat_SetLongValue(format, OH_MD_KEY_BITRATE, 6000000);
        OH_AVFormat_SetIntValue(format, OH_MD_KEY_I_FRAME_INTERVAL, 1000);
        OH_AVFormat_SetIntValue(format, OH_MD_KEY_ENABLE_SYNC_MODE, 1);
        OH_AVFormat_SetIntValue(format, OH_MD_KEY_VIDEO_ENCODER_ENABLE_B_FRAME, 0);
        OH_AVFormat_SetIntValue(format, OH_MD_KEY_VIDEO_ENCODER_MAX_FRAME_DELAY_COUNT, 1);
        OH_AVFormat_SetIntValue(format, OH_MD_KEY_VIDEO_ENCODER_REPEAT_HEADER_BEFORE_SYNC_FRAMES, 1);
        auto status = OH_VideoEncoder_Configure(codec, format);
        OH_AVFormat_Destroy(format);
        if (!Check(status, "配置 H.265") ||
            !Check(OH_VideoEncoder_GetSurface(codec, &surface), "创建编码画布") ||
            !Check(OH_VideoEncoder_Prepare(codec), "准备编码器")) return false;
        encoding = Check(OH_VideoEncoder_Start(codec), "启动 H.265");
        return encoding;
    }

    bool StartCapture(int width, int height)
    {
        capture = OH_AVScreenCapture_Create();
        if (!capture) {
            session.Finish("无法创建系统录屏");
            return false;
        }
        // Zero sample rates AND channel counts disable both internal audio and mic.
        OH_AVScreenCaptureConfig config{};
        config.captureMode = OH_CAPTURE_HOME_SCREEN;
        config.dataType = OH_ORIGINAL_STREAM;
        auto &video = config.videoInfo.videoCapInfo;
        video.videoFrameWidth = width;
        video.videoFrameHeight = height;
        video.videoSource = OH_VIDEO_SOURCE_SURFACE_RGBA;
        if (!Check(OH_AVScreenCapture_SetStateCallback(capture, OnState, &session), "注册录屏状态") ||
            !Check(OH_AVScreenCapture_SetSelectionCallback(capture, OnSelection, &session), "检查共享范围") ||
            !Check(OH_AVScreenCapture_SetErrorCallback(capture, OnError, &session), "注册录屏错误") ||
            !Check(OH_AVScreenCapture_Init(capture, config), "初始化录屏") ||
            !Check(OH_AVScreenCapture_SetMicrophoneEnabled(capture, false), "关闭麦克风") ||
            !Check(OH_AVScreenCapture_SetCanvasRotation(capture, true), "设置画面方向")) return false;

        // The encoder dimensions remain fixed. Letterbox after a display rotation.
        auto *strategy = OH_AVScreenCapture_CreateCaptureStrategy();
        if (!strategy) {
            session.Finish("无法配置屏幕比例");
            return false;
        }
        bool fit = Check(OH_AVScreenCapture_StrategyForFillMode(strategy,
            OH_SCREENCAPTURE_FILLMODE_ASPECT_SCALE_FIT), "设置屏幕比例") &&
            Check(OH_AVScreenCapture_SetCaptureStrategy(capture, strategy), "应用屏幕比例");
        OH_AVScreenCapture_ReleaseCaptureStrategy(strategy);
        if (!fit || session.stopping) return false;

        capturing = Check(OH_AVScreenCapture_StartScreenCaptureWithSurface(capture, surface), "申请屏幕共享");
        if (!capturing) return false;
        {
            std::unique_lock<std::mutex> guard(session.lock);
            session.changed.wait_for(guard, std::chrono::seconds(120), [&] {
                return session.authorized || session.stopping;
            });
            if (!session.authorized || session.stopping) return false;
        }
        return Check(OH_AVScreenCapture_SetMaxVideoFrameRate(capture, FramesPerSecond), "设置录屏帧率");
    }

    void RequestKeyframe()
    {
        if (auto *format = OH_AVFormat_Create()) {
            OH_AVFormat_SetIntValue(format, OH_MD_KEY_REQUEST_I_FRAME, 1);
            OH_VideoEncoder_SetParameter(codec, format);
            OH_AVFormat_Destroy(format);
        }
    }

    bool CopyBuffer(uint32_t index, Bytes &packet, OH_AVCodecBufferAttr &attr)
    {
        OH_AVBuffer *buffer = OH_VideoEncoder_GetOutputBuffer(codec, index);
        if (!buffer || OH_AVBuffer_GetBufferAttr(buffer, &attr) != AV_ERR_OK ||
            attr.offset < 0 || attr.size < 0 || packet.size() + attr.size > MaxPacket ||
            int64_t(attr.offset) + attr.size > OH_AVBuffer_GetCapacity(buffer)) return false;
        if (attr.size > 0) {
            auto *data = OH_AVBuffer_GetAddr(buffer);
            if (!data) return false;
            packet.insert(packet.end(), data + attr.offset, data + attr.offset + attr.size);
        }
        return true;
    }

    void Pump()
    {
        Bytes packet;
        bool recovering = false;
        while (!session.stopping) {
            uint32_t index = 0;
            auto status = OH_VideoEncoder_QueryOutputBuffer(codec, &index, 30000);
            if (status == AV_ERR_TRY_AGAIN_LATER || status == AV_ERR_STREAM_CHANGED) continue;
            if (!Check(status, "读取 H.265 画面")) return;
            OH_AVCodecBufferAttr attr{};
            bool copied = CopyBuffer(index, packet, attr);
            if (!Check(OH_VideoEncoder_FreeOutputBuffer(codec, index), "释放编码缓冲区")) return;
            if (!copied || (attr.flags & AVCODEC_BUFFER_FLAGS_EOS)) {
                session.Finish("H.265 编码器已中断");
                return;
            }
            if (packet.empty() || (attr.flags & AVCODEC_BUFFER_FLAGS_INCOMPLETE_FRAME)) continue;
            if (session.queued >= MaxQueuedFrames) {
                // Dropping a reference frame invalidates dependent frames. Resume
                // only on a fresh sync frame with the repeated VPS/SPS/PPS.
                if (!recovering) RequestKeyframe();
                recovering = true;
                packet.clear();
                continue;
            }
            if (attr.flags & AVCODEC_BUFFER_FLAGS_SYNC_FRAME) recovering = false;
            if (!recovering || (attr.flags & AVCODEC_BUFFER_FLAGS_CODEC_DATA)) {
                if (!ToAnnexB(packet)) {
                    session.Finish("无法识别 H.265 数据格式");
                    return;
                }
                ++session.queued;
                if (!session.Post({"", std::move(packet)})) return;
            }
            packet.clear();
        }
    }
};

void Run(Session *session, int width, int height)
{
    try {
        Pipeline pipeline{*session};
        if (!session->stopping && pipeline.PrepareEncoder(width, height) &&
            pipeline.StartCapture(width, height) && !session->stopping &&
            session->Post({"started", {}})) {
            pipeline.Pump();
        }
        session->Finish("等待屏幕共享授权超时");
    } catch (const std::exception &) {
        session->Finish("录屏资源不足");
    }
    session->Post({session->result, {}});
    napi_release_threadsafe_function(session->events, napi_tsfn_release);
}

void Deliver(napi_env env, napi_value stateCallback, void *context, void *data)
{
    auto &session = *static_cast<Session *>(context);
    std::unique_ptr<Event> event(static_cast<Event *>(data));
    if (!env) return;
    napi_value callback = stateCallback;
    napi_value receiver = nullptr;
    napi_value arg = nullptr;
    napi_get_undefined(env, &receiver);
    if (event->state.empty()) {
        --session.queued;
        if (session.stopping) return;
        void *bytes = nullptr;
        if (napi_get_reference_value(env, session.frameCallback, &callback) != napi_ok ||
            napi_create_arraybuffer(env, event->data.size(), &bytes, &arg) != napi_ok) {
            session.Finish("无法传递编码画面");
            return;
        }
        std::memcpy(bytes, event->data.data(), event->data.size());
    } else {
        if (event->state == "started") {
            if (session.stopping) return;
        } else if (active == &session) {
            active = nullptr;
        }
        napi_create_string_utf8(env, event->state.c_str(), NAPI_AUTO_LENGTH, &arg);
    }
    if (napi_call_function(env, receiver, callback, 1, &arg, nullptr) != napi_ok) {
        session.Finish("画面回调失败");
    }
}

void Cleanup(void *)
{
    if (active) active->Finish("stopped");
}

void Finalize(napi_env env, void *data, void *)
{
    std::unique_ptr<Session> session(static_cast<Session *>(data));
    if (active == session.get()) active = nullptr;
    session->Finish("stopped");
    if (session->worker.joinable()) session->worker.join();
    if (env) napi_delete_reference(env, session->frameCallback);
}

napi_value Start(napi_env env, napi_callback_info info)
{
    napi_value args[4]{};
    size_t count = 4;
    int32_t width = 0;
    int32_t height = 0;
    napi_valuetype frameType{}, stateType{};
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    if (active || count != 4 || napi_get_value_int32(env, args[0], &width) != napi_ok ||
        napi_get_value_int32(env, args[1], &height) != napi_ok || width < 2 || height < 2 ||
        napi_typeof(env, args[2], &frameType) != napi_ok || frameType != napi_function ||
        napi_typeof(env, args[3], &stateType) != napi_ok || stateType != napi_function) {
        napi_throw_error(env, nullptr, active ? "屏幕共享尚未结束" : "无效的录屏参数");
        return nullptr;
    }
    const int edge = std::max({MaxEdge, width, height});
    width = std::max(2, int(int64_t(width) * MaxEdge / edge) & ~1);
    height = std::max(2, int(int64_t(height) * MaxEdge / edge) & ~1);

    auto session = std::make_unique<Session>();
    napi_value name = nullptr;
    napi_create_string_utf8(env, "hmcast", NAPI_AUTO_LENGTH, &name);
    if (napi_create_reference(env, args[2], 1, &session->frameCallback) != napi_ok ||
        napi_create_threadsafe_function(env, args[3], nullptr, name, 0, 1, session.get(),
            Finalize, session.get(), Deliver, &session->events) != napi_ok) {
        if (session->frameCallback) napi_delete_reference(env, session->frameCallback);
        napi_throw_error(env, nullptr, "无法创建录屏回调");
        return nullptr;
    }
    active = session.release();
    try {
        active->worker = std::thread(Run, active, width, height);
    } catch (const std::exception &) {
        napi_release_threadsafe_function(active->events, napi_tsfn_abort);
        active = nullptr;
        napi_throw_error(env, nullptr, "无法创建录屏线程");
    }
    return nullptr;
}

napi_value Stop(napi_env, napi_callback_info)
{
    Cleanup(nullptr);
    return nullptr;
}

napi_value Init(napi_env env, napi_value exports)
{
    napi_property_descriptor methods[] = {
        {"start", nullptr, Start, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"stop", nullptr, Stop, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    if (napi_add_env_cleanup_hook(env, Cleanup, &active) != napi_ok) {
        napi_throw_error(env, nullptr, "无法注册录屏退出清理");
        return nullptr;
    }
    napi_define_properties(env, exports, 2, methods);
    return exports;
}

napi_module module = {1, 0, nullptr, Init, "hmcast", nullptr, {}};
} // namespace

extern "C" __attribute__((constructor)) void RegisterHmcast()
{
    napi_module_register(&module);
}
