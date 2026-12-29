package com.cloudwebrtc.webrtc;

import android.view.Surface;

import com.cloudwebrtc.webrtc.utils.EglUtils;

import org.webrtc.EglBase;
import org.webrtc.EglRenderer;
import org.webrtc.GlRectDrawer;
import org.webrtc.VideoFrame;

/**
 * Added for Byte Connect: Android captures the screen only once at a time. While a call shares it, the
 * pictures for remote control come from here, without another question to the user.
 */
public final class SharedScreen {
    private static boolean on = false;
    private static volatile EglRenderer renderer = null;
    private static Runnable ended = null;

    private SharedScreen() {}

    public static synchronized boolean isOn() {
        return on;
    }

    /** Draws the whole screen on this surface, from now until {@link #stop}. [onEnd]: the call shares nothing any more. */
    public static synchronized boolean show(Surface surface, Runnable onEnd) {
        stop();
        if (!on) return false;
        final EglRenderer r = new EglRenderer("shared-screen");
        r.init(EglUtils.getRootEglBaseContext(), EglBase.CONFIG_RGBA, new GlRectDrawer());
        r.createEglSurface(surface);
        ended = onEnd;
        renderer = r;
        return true;
    }

    /** The surface is not used any more when this returns. */
    public static synchronized void stop() {
        final EglRenderer r = renderer;
        renderer = null;
        ended = null;
        if (r != null) r.release();
    }

    static synchronized void begin() {
        on = true;
    }

    static void end() {
        final Runnable tell;
        synchronized (SharedScreen.class) {
            on = false;
            tell = ended;
            stop();
        }
        if (tell != null) tell.run();
    }

    static void onFrame(VideoFrame frame) {
        final EglRenderer r = renderer;
        if (r != null) r.onFrame(frame);
    }
}
