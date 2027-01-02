package org.logosworship.audio;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.media.AudioAttributes;
import android.media.AudioDeviceCallback;
import android.media.AudioDeviceInfo;
import android.media.AudioFocusRequest;
import android.media.AudioManager;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;

/** Main-thread lifecycle. The engine handle must remain alive until close returns. */
public final class NativeOutput implements AutoCloseable {
    static { System.loadLibrary("worship_audio_engine"); }

    private final Context context;
    private final AudioManager audio;
    private final AudioFocusRequest focus;
    private long handle;
    private int monitoredDevice;
    private boolean focused;

    private final AudioDeviceCallback devices = new AudioDeviceCallback() {
        @Override public void onAudioDevicesRemoved(AudioDeviceInfo[] removed) {
            for (AudioDeviceInfo device : removed) {
                if (device.isSink() && (monitoredDevice == 0 || device.getId() == monitoredDevice)) {
                    nativeRouteLost(handle);
                    return;
                }
            }
        }
    };

    private final BroadcastReceiver noisy = new BroadcastReceiver() {
        @Override public void onReceive(Context context, Intent intent) {
            if (AudioManager.ACTION_AUDIO_BECOMING_NOISY.equals(intent.getAction())) {
                nativeRouteLost(handle);
            }
        }
    };

    public NativeOutput(Context context, long engineHandle) {
        this.context = context.getApplicationContext();
        audio = (AudioManager) this.context.getSystemService(Context.AUDIO_SERVICE);
        Handler main = new Handler(Looper.getMainLooper());
        focus = new AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(new AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
            .setOnAudioFocusChangeListener(change -> {
                focused = change == AudioManager.AUDIOFOCUS_GAIN;
                if (!focused) nativeRouteLost(handle);
            }, main)
            .setWillPauseWhenDucked(true)
            .build();
        handle = nativeCreate(engineHandle);
        if (handle == 0) throw new IllegalArgumentException("Unable to create output");
        audio.registerAudioDeviceCallback(devices, main);
        IntentFilter filter = new IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY);
        if (Build.VERSION.SDK_INT >= 33) {
            this.context.registerReceiver(noisy, filter, Context.RECEIVER_EXPORTED);
        } else {
            this.context.registerReceiver(noisy, filter);
        }
    }

    public boolean start(int sampleRate, int deviceId) {
        if (handle == 0) return false;
        monitoredDevice = deviceId;
        focused = audio.requestAudioFocus(focus) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED;
        if (focused && nativeStart(handle, sampleRate, deviceId)) return true;
        nativeRouteLost(handle);
        audio.abandonAudioFocusRequest(focus);
        focused = false;
        return false;
    }

    public void stop() {
        if (handle == 0) return;
        nativeRouteLost(handle);
        nativeStop(handle);
        audio.abandonAudioFocusRequest(focus);
        focused = false;
    }

    @Override public void close() {
        if (handle == 0) return;
        stop();
        context.unregisterReceiver(noisy);
        audio.unregisterAudioDeviceCallback(devices);
        nativeDestroy(handle);
        handle = 0;
    }

    private static native long nativeCreate(long engine);
    private static native boolean nativeStart(long handle, int rate, int deviceId);
    private static native void nativeRouteLost(long handle);
    private static native void nativeStop(long handle);
    private static native void nativeDestroy(long handle);
}

