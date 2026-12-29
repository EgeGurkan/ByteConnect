// Added for Byte Connect: the sound of the shared screen.
package com.cloudwebrtc.webrtc.audio;

import android.annotation.SuppressLint;
import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioPlaybackCaptureConfiguration;
import android.media.AudioRecord;
import android.media.projection.MediaProjection;
import android.os.Build;
import android.util.Log;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.FloatBuffer;

/**
 * What the other apps play is mixed into the microphone, behind its echo canceller. Android leaves out the
 * voices of a call by itself, so nobody hears themselves.
 */
public class ScreenAudio implements AudioProcessingAdapter.ExternalAudioFrameProcessing {
    private static final String TAG = "ScreenAudio";
    private static final int RATE = 48000;
    /** With more than that waiting, the sound would come later than the picture. */
    private static final int MOST = RATE / 4;

    /** The user muted the microphone. The sound of the screen goes on. */
    public static volatile boolean micMuted = false;
    /** The user shares the screen without its sound. */
    public static volatile boolean screenMuted = false;

    private final AudioRecord record;
    private final float[] ring = new float[RATE];
    private int from = 0;
    private int count = 0;
    private double rest = 0;
    private volatile boolean runs = true;

    private ScreenAudio(AudioRecord record) {
        this.record = record;
    }

    /** Returns null where Android does not allow it. */
    @SuppressLint("MissingPermission")
    public static ScreenAudio start(MediaProjection projection) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null;
        try {
            AudioPlaybackCaptureConfiguration what = new AudioPlaybackCaptureConfiguration.Builder(projection)
                    .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                    .addMatchingUsage(AudioAttributes.USAGE_GAME)
                    .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
                    .build();
            AudioFormat format = new AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(RATE)
                    .setChannelMask(AudioFormat.CHANNEL_IN_MONO)
                    .build();
            AudioRecord record = new AudioRecord.Builder()
                    .setAudioFormat(format)
                    .setBufferSizeInBytes(RATE / 5 * 2)
                    .setAudioPlaybackCaptureConfig(what)
                    .build();
            record.startRecording();
            ScreenAudio audio = new ScreenAudio(record);
            new Thread(audio::read, TAG).start();
            return audio;
        } catch (RuntimeException e) {
            Log.e(TAG, "no sound of the screen: " + e);
            return null;
        }
    }

    public void stop() {
        runs = false;
    }

    private void read() {
        android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_URGENT_AUDIO);
        short[] b = new short[RATE / 100];
        while (runs) {
            int n = record.read(b, 0, b.length);
            if (n < 0) break;
            synchronized (ring) {
                for (int i = 0; i < n; i++) ring[(from + count + i) % ring.length] = b[i];
                count += n;
                if (count > MOST) {
                    from = (from + count - MOST / 2) % ring.length;
                    count = MOST / 2;
                }
            }
        }
        record.stop();
        record.release();
    }

    @Override
    public void initialize(int sampleRateHz, int numChannels) {}

    @Override
    public void reset(int newRate) {}

    /** Ten milliseconds of the microphone, as numbers of the size of 16 bits. */
    @Override
    public void process(int numBands, int numFrames, ByteBuffer buffer) {
        buffer.order(ByteOrder.nativeOrder());
        FloatBuffer mic = buffer.asFloatBuffer();
        int n = Math.min(numFrames, mic.remaining());
        if (n <= 0) return;
        double step = RATE / (n * 100.0);
        synchronized (ring) {
            boolean there = count >= (int) (n * step) + 2;
            for (int i = 0; i < n; i++) {
                float v = micMuted ? 0 : mic.get(i);
                if (there && !screenMuted) {
                    double at = rest + i * step;
                    int k = (int) at;
                    float a = ring[(from + k) % ring.length], z = ring[(from + k + 1) % ring.length];
                    v += a + (z - a) * (float) (at - k);
                }
                mic.put(i, Math.max(-32768f, Math.min(32767f, v)));
            }
            if (there) {
                double used = rest + n * step;
                int whole = (int) used;
                rest = used - whole;
                from = (from + whole) % ring.length;
                count -= whole;
            }
        }
    }
}