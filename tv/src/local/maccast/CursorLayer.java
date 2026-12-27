package local.maccast;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.view.Choreographer;
import android.view.View;
import android.widget.FrameLayout;
import android.widget.ImageView;

/** Draws the Mac pointer above the video, so it skips the video encoder and decoder. */
final class CursorLayer extends ImageView implements Choreographer.FrameCallback {
    private static final int N = 256;
    private static final long SMOOTH_US = 9_000, HIDE_US = 5_000_000;
    private final View video;
    private final long[] ts = new long[N];
    private final float[] xs = new float[N], ys = new float[N];
    private int count;
    private long delta = Long.MAX_VALUE, nextDelta = Long.MAX_VALUE, lastMove;
    private boolean ticking, away;
    private int bufferMs;
    private Clock clock;
    private float hotX, hotY, streamW = 1920;

    CursorLayer(Context c, View video) {
        super(c);
        this.video = video;
        setScaleType(ScaleType.FIT_XY);
        setVisibility(GONE);
    }

    /** In film mode the pointer waits for the picture. */
    synchronized void setDelay(int bufferMs, Clock clock) { this.bufferMs = bufferMs; this.clock = clock; }

    private long hold() {
        if (bufferMs == 0) return SMOOTH_US;
        return clock.videoDelay > 0 ? clock.videoDelay : (bufferMs + 90) * 1000L;
    }

    /** Called from the network thread. Coordinates are 0..1; negative means the pointer is on another display. */
    synchronized void move(long macUs, float x, float y) {
        long now = System.nanoTime() / 1000, d = now - macUs;
        // Smallest recent difference = clock offset plus the fastest network trip.
        nextDelta = Math.min(nextDelta, d);
        delta = Math.min(delta, d);
        if (count % 512 == 511) { delta = nextDelta; nextDelta = Long.MAX_VALUE; }
        away = x < 0;
        int i = count % N;
        ts[i] = macUs; xs[i] = x; ys[i] = y;
        count++;
        lastMove = now;
        if (!ticking) { ticking = true; post(() -> Choreographer.getInstance().postFrameCallback(this)); }
    }

    void image(byte[] b, int off, int len, float hx, float hy, float w, float h, int streamWidth) {
        Bitmap bmp = BitmapFactory.decodeByteArray(b, off, len);
        if (bmp == null) return;
        post(() -> {
            streamW = streamWidth;
            float k = video.getWidth() / streamW;
            hotX = hx * k; hotY = hy * k;
            setImageBitmap(bmp);
            setLayoutParams(new FrameLayout.LayoutParams(Math.max(1, Math.round(w * k)), Math.max(1, Math.round(h * k))));
        });
    }

    void reset() {
        synchronized (this) { count = 0; delta = nextDelta = Long.MAX_VALUE; lastMove = 0; }
        post(() -> setVisibility(GONE));
    }

    @Override public void doFrame(long nanos) {
        float x, y;
        synchronized (this) {
            if (count == 0 || away || nanos / 1000 - lastMove > HIDE_US) { ticking = false; setVisibility(GONE); return; }
            // Show where the pointer was a moment ago and interpolate, which hides uneven network timing.
            long t = nanos / 1000 - delta - hold();
            int i = count - 1, oldest = Math.max(0, count - N + 1);
            while (i > oldest && ts[i % N] > t) i--;
            int a = i % N, b = Math.min(i + 1, count - 1) % N;
            float f = ts[b] > ts[a] ? Math.max(0, Math.min(1, (t - ts[a]) / (float) (ts[b] - ts[a]))) : 0;
            if (xs[a] < 0) f = 1;
            x = xs[a] + (xs[b] - xs[a]) * f;
            y = ys[a] + (ys[b] - ys[a]) * f;
        }
        setTranslationX(video.getLeft() + x * video.getWidth() - hotX);
        setTranslationY(video.getTop() + y * video.getHeight() - hotY);
        setVisibility(VISIBLE);
        Choreographer.getInstance().postFrameCallback(this);
    }
}
