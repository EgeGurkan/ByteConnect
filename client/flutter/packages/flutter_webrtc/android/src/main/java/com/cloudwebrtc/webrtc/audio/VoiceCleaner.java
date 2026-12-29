// Added for Byte Connect: takes the noise out of the microphone (noise/ of the project).
package com.cloudwebrtc.webrtc.audio;

import android.util.Log;

import java.nio.ByteBuffer;

public class VoiceCleaner implements AudioProcessingAdapter.ExternalAudioFrameProcessing {
    private static boolean there = false;

    static {
        try {
            System.loadLibrary("bytenoise");
            there = true;
        } catch (UnsatisfiedLinkError e) {
            Log.e("VoiceCleaner", "no noise suppression: " + e);
        }
    }

    private static native void set(int mode);
    private static native void tune(int limit, int gain);
    private static native int level();
    private static native int works();
    private static native void clean(ByteBuffer sound, int count, int rate);

    public static void use(int mode, int limit, int gain) {
        if (!there) return;
        set(mode);
        tune(limit, gain);
    }

    /** In dB, or -100. */
    public static int loud() {
        return there ? level() : -100;
    }

    /** Which one works in truth: a slow device gets an easier one. */
    public static int now() {
        return there ? works() : 0;
    }

    @Override
    public void initialize(int sampleRateHz, int numChannels) {}

    @Override
    public void reset(int newRate) {}

    /** Ten milliseconds, always. */
    @Override
    public void process(int numBands, int numFrames, ByteBuffer buffer) {
        if (there && buffer.isDirect()) clean(buffer, numFrames, numFrames * 100);
    }
}
