package com.cloudwebrtc.webrtc;

import org.webrtc.SurfaceTextureHelper;
import org.webrtc.CapturerObserver;
import org.webrtc.ThreadUtils;
import org.webrtc.VideoCapturer;
import org.webrtc.VideoFrame;
import org.webrtc.VideoSink;

import android.annotation.TargetApi;
import android.content.Context;
import android.content.Intent;
import android.os.Build;
import android.os.SystemClock;
import android.media.projection.MediaProjection;
import android.view.Surface;
import android.view.WindowManager;
import android.app.Activity;
import android.hardware.display.DisplayManager;
import android.util.DisplayMetrics;
import android.hardware.display.VirtualDisplay;
import android.media.projection.MediaProjectionManager;
import android.view.Display;

/**
 * An copy of ScreenCapturerAndroid to capture the screen content while being aware of device orientation
 */
@TargetApi(21)
public class OrientationAwareScreenCapturer implements VideoCapturer, VideoSink {
    private static final int DISPLAY_FLAGS =
            DisplayManager.VIRTUAL_DISPLAY_FLAG_PUBLIC | DisplayManager.VIRTUAL_DISPLAY_FLAG_PRESENTATION;
    // DPI for VirtualDisplay, does not seem to matter for us.
    private static final int VIRTUAL_DISPLAY_DPI = 400;
    private final Intent mediaProjectionPermissionResultData;
    private final MediaProjection.Callback mediaProjectionCallback;
    private int width;
    private int height;
    private volatile int oldWidth;
    private volatile int oldHeight;
    private VirtualDisplay virtualDisplay;
    private Surface virtualDisplaySurface;
    private SurfaceTextureHelper surfaceTextureHelper;
    private CapturerObserver capturerObserver;
    private long numCapturedFrames = 0;
    private MediaProjection mediaProjection;
    private volatile boolean isDisposed = false;
    private volatile boolean isStopped = false;
    private MediaProjectionManager mediaProjectionManager;
    private WindowManager windowManager;
    private boolean isPortrait;

    /**
     * Constructs a new Screen Capturer.
     *
     * @param mediaProjectionPermissionResultData the result data of MediaProjection permission
     *                                            activity; the calling app must validate that result code is Activity.RESULT_OK before
     *                                            calling this method.
     * @param mediaProjectionCallback             MediaProjection callback to implement application specific
     *                                            logic in events such as when the user revokes a previously granted capture permission.
     **/
    public OrientationAwareScreenCapturer(Intent mediaProjectionPermissionResultData,
                                          MediaProjection.Callback mediaProjectionCallback) {
        this.mediaProjectionPermissionResultData = mediaProjectionPermissionResultData;
        this.mediaProjectionCallback = mediaProjectionCallback;
    }

    public void onFrame(VideoFrame frame) {
        // Silently drop in-flight frames that arrive after stop/dispose.
        // stopCapture() no longer holds the monitor (synchronized removed), so guard explicitly here.
        if (isDisposed || isStopped) return;
        lastFrame = SystemClock.elapsedRealtime();
        this.isPortrait = isDeviceOrientationPortrait();
        final int max = Math.max(this.height, this.width);
        final int min = Math.min(this.height, this.width);
        final int newW = this.isPortrait ? min : max;
        final int newH = this.isPortrait ? max : min;
        // Avoid ANR: only enter changeCaptureFormat() (synchronized) when the dimensions actually change.
        // Previously every frame took the lock, which widened the race window against stopCapture().
        if (newW != this.oldWidth || newH != this.oldHeight) {
            changeCaptureFormat(newW, newH, 15);
        }
        SharedScreen.onFrame(frame);
        capturerObserver.onFrameCaptured(frame);
    }

    // Changed for Byte Connect: a screen on which nothing moves gives no pictures, so whoever comes to watch
    // it later would see nothing. Another surface makes Android draw it once more.
    private static final int STILL = 1000;
    private volatile long lastFrame = 0;
    private final Runnable drawAgain = new Runnable() {
        @Override
        public void run() {
            if (isDisposed || isStopped || virtualDisplay == null) return;
            if (SystemClock.elapsedRealtime() - lastFrame >= STILL - 50) {
                virtualDisplay.setSurface(null);
                virtualDisplay.setSurface(virtualDisplaySurface);
            }
            surfaceTextureHelper.getHandler().postDelayed(this, STILL);
        }
    };

    private boolean isDeviceOrientationPortrait() {
        final Display display = windowManager.getDefaultDisplay();
        final DisplayMetrics metrics = new DisplayMetrics();
        display.getRealMetrics(metrics);
        
        return metrics.heightPixels > metrics.widthPixels;
    }


    private void checkNotDisposed() {
        if (isDisposed) {
            throw new RuntimeException("capturer is disposed.");
        }
    }

    public synchronized void initialize(final SurfaceTextureHelper surfaceTextureHelper,
                                        final Context applicationContext, final CapturerObserver capturerObserver) {
        checkNotDisposed();
        if (capturerObserver == null) {
            throw new RuntimeException("capturerObserver not set.");
        }
        this.capturerObserver = capturerObserver;
        if (surfaceTextureHelper == null) {
            throw new RuntimeException("surfaceTextureHelper not set.");
        }
        this.surfaceTextureHelper = surfaceTextureHelper;

        this.windowManager = (WindowManager) applicationContext.getSystemService(
                Context.WINDOW_SERVICE);
        this.mediaProjectionManager = (MediaProjectionManager) applicationContext.getSystemService(
                Context.MEDIA_PROJECTION_SERVICE);
    }

    public interface OnProjection {
        void onProjection(MediaProjection projection);
    }

    public OnProjection onProjection = null;

    @Override
    public synchronized void startCapture(
            final int width, final int height, final int ignoredFramerate) {
        //checkNotDisposed();

        this.isPortrait = isDeviceOrientationPortrait();
        // Changed for Byte Connect: a tablet or a TV that lies has its long side first already.
        this.width = this.isPortrait ? Math.min(width, height) : Math.max(width, height);
        this.height = this.isPortrait ? Math.max(width, height) : Math.min(width, height);
        this.oldWidth = this.width;
        this.oldHeight = this.height;

        mediaProjection = mediaProjectionManager.getMediaProjection(
                Activity.RESULT_OK, mediaProjectionPermissionResultData);

        // Let MediaProjection callback use the SurfaceTextureHelper thread.
        mediaProjection.registerCallback(mediaProjectionCallback, surfaceTextureHelper.getHandler());

        createVirtualDisplay();
        // Changed for Byte Connect: the sound comes from the same permission.
        if (onProjection != null) {
            onProjection.onProjection(mediaProjection);
        }
        capturerObserver.onCapturerStarted(true);
        surfaceTextureHelper.startListening(this);
        surfaceTextureHelper.getHandler().postDelayed(drawAgain, STILL);
        SharedScreen.begin();
    }

    @Override
    public void stopCapture() {
        // synchronized removed: stopCapture() used to hold the capturer monitor while
        // waiting on the SurfaceTextureHelper thread via invokeAtFrontUninterruptibly, while
        // that same thread's onFrame() -> changeCaptureFormat() (synchronized) tried to
        // re-enter the same monitor, causing a deadlock (ANR).
        if (isDisposed || isStopped) return;
        isStopped = true;
        SharedScreen.end();
        ThreadUtils.invokeAtFrontUninterruptibly(surfaceTextureHelper.getHandler(), new Runnable() {
            @Override
            public void run() {
                surfaceTextureHelper.getHandler().removeCallbacks(drawAgain);
                surfaceTextureHelper.stopListening();
                capturerObserver.onCapturerStopped();
                if (virtualDisplay != null) {
                    virtualDisplay.release();
                    virtualDisplay = null;
                }
                releaseVirtualDisplaySurface();
                if (mediaProjection != null) {
                    // Unregister the callback before stopping, otherwise the callback recursively
                    // calls this method.
                    mediaProjection.unregisterCallback(mediaProjectionCallback);
                    mediaProjection.stop();
                    mediaProjection = null;
                }
            }
        });
    }

    @Override
    public synchronized void dispose() {
        isDisposed = true;
    }

    /**
     * Changes output video format. This method can be used to scale the output
     * video, or to change orientation when the captured screen is rotated for example.
     *
     * @param width            new output video width
     * @param height           new output video height
     * @param ignoredFramerate ignored
     */
    @Override
    public synchronized void changeCaptureFormat(
            final int width, final int height, final int ignoredFramerate) {
        checkNotDisposed();
        if (this.oldWidth != width || this.oldHeight != height) {
            this.width = width;
            this.height = height;
            this.oldWidth = width;
            this.oldHeight = height;

            ThreadUtils.invokeAtFrontUninterruptibly(surfaceTextureHelper.getHandler(), new Runnable() {
                @Override
                public void run() {
                    if (surfaceTextureHelper == null || mediaProjection == null) {
                        return;
                    }

                    // Changed for Byte Connect: Android 11 squeezes the picture after a new size. From
                    // Android 14 on a permission is good for one display only.
                    if (virtualDisplay != null && Build.VERSION.SDK_INT < 34) {
                        virtualDisplay.release();
                        createVirtualDisplay();
                    } else if (virtualDisplay != null) {
                        resizeVirtualDisplay();
                    } else {
                        createVirtualDisplay();
                    }
                }
            });
        }
    }

    private void createVirtualDisplay() {
        updateSurfaceTextureSize();
        releaseVirtualDisplaySurface();
        virtualDisplaySurface = new Surface(surfaceTextureHelper.getSurfaceTexture());
        virtualDisplay = mediaProjection.createVirtualDisplay("WebRTC_ScreenCapture", width, height,
                VIRTUAL_DISPLAY_DPI, DISPLAY_FLAGS, virtualDisplaySurface,
                null /* callback */, null /* callback handler */);
    }

    private void resizeVirtualDisplay() {
        updateSurfaceTextureSize();
        virtualDisplay.resize(width, height, VIRTUAL_DISPLAY_DPI);
        final Surface oldSurface = virtualDisplaySurface;
        virtualDisplaySurface = new Surface(surfaceTextureHelper.getSurfaceTexture());
        virtualDisplay.setSurface(virtualDisplaySurface);
        if (oldSurface != null) {
            oldSurface.release();
        }
    }

    private void updateSurfaceTextureSize() {
        surfaceTextureHelper.setTextureSize(width, height);
        surfaceTextureHelper.getSurfaceTexture().setDefaultBufferSize(width, height);
    }

    private void releaseVirtualDisplaySurface() {
        if (virtualDisplaySurface != null) {
            virtualDisplaySurface.release();
            virtualDisplaySurface = null;
        }
    }

    @Override
    public boolean isScreencast() {
        return true;
    }

    public long getNumCapturedFrames() {
        return numCapturedFrames;
    }
}
