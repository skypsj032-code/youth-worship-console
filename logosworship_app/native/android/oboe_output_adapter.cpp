#include "worship_audio_engine.h"
#include <jni.h>
#include <oboe/Oboe.h>
#include <memory>
#include <new>

namespace {
class Output final : public oboe::AudioStreamDataCallback, public oboe::AudioStreamErrorCallback {
public:
    explicit Output(lw_engine* engine) : engine_(engine) {}
    ~Output() { stop(); }

    bool start(int sample_rate, int device) {
        stop();
        oboe::AudioStreamBuilder builder;
        builder.setDirection(oboe::Direction::Output);
        builder.setPerformanceMode(oboe::PerformanceMode::LowLatency);
        builder.setFormat(oboe::AudioFormat::Float);
        builder.setChannelCount(2);
        builder.setSampleRate(sample_rate);
        if (device > 0) builder.setDeviceId(device);
        builder.setDataCallback(this);
        builder.setErrorCallback(this);
        if (builder.openStream(stream_) != oboe::Result::OK) return false;
        if (stream_->getSampleRate() != sample_rate || stream_->getChannelCount() != 2 ||
            stream_->getFormat() != oboe::AudioFormat::Float ||
            (device > 0 && stream_->getDeviceId() != device) ||
            lw_engine_open(engine_, sample_rate) != LW_OK ||
            stream_->requestStart() != oboe::Result::OK) {
            stop();
            return false;
        }
        return true;
    }

    void stop() {
        if (!stream_) return;
        stream_->requestStop();
        stream_->close();
        stream_.reset();
    }

    void route_lost() { lw_engine_notify_route_lost(engine_); }

    void onErrorBeforeClose(oboe::AudioStream*, oboe::Result) override { route_lost(); }

    oboe::DataCallbackResult onAudioReady(oboe::AudioStream*, void* data, int32_t frames) override {
        lw_engine_render_interleaved(engine_, static_cast<float*>(data), uint32_t(frames));
        return oboe::DataCallbackResult::Continue;
    }
private:
    lw_engine* engine_;
    std::shared_ptr<oboe::AudioStream> stream_;
};

Output* output(jlong handle) { return reinterpret_cast<Output*>(handle); }
}

extern "C" JNIEXPORT jlong JNICALL
Java_org_logosworship_audio_NativeOutput_nativeCreate(JNIEnv*, jclass, jlong engine) {
    if (!engine) return 0;
    return reinterpret_cast<jlong>(new (std::nothrow) Output(reinterpret_cast<lw_engine*>(engine)));
}

extern "C" JNIEXPORT jboolean JNICALL
Java_org_logosworship_audio_NativeOutput_nativeStart(JNIEnv*, jclass, jlong handle, jint rate, jint device) {
    return handle && output(handle)->start(rate, device);
}

extern "C" JNIEXPORT void JNICALL
Java_org_logosworship_audio_NativeOutput_nativeRouteLost(JNIEnv*, jclass, jlong handle) {
    if (handle) output(handle)->route_lost();
}

extern "C" JNIEXPORT void JNICALL
Java_org_logosworship_audio_NativeOutput_nativeStop(JNIEnv*, jclass, jlong handle) {
    if (handle) output(handle)->stop();
}

extern "C" JNIEXPORT void JNICALL
Java_org_logosworship_audio_NativeOutput_nativeDestroy(JNIEnv*, jclass, jlong handle) {
    delete output(handle);
}

