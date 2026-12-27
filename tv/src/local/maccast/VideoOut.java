package local.maccast;

import android.media.MediaCodec;
import android.media.MediaFormat;
import android.os.Handler;
import android.os.HandlerThread;
import android.util.Log;
import android.view.Surface;
import android.view.Choreographer;
import java.nio.ByteBuffer;
import java.util.ArrayDeque;
import java.util.HashSet;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicInteger;

/** Hardware decoder. Shows one frame per screen refresh, and drops a frame only when a spare one keeps waiting. */
final class VideoOut {
    private final MediaCodec codec;
    private final Session session;
    private final HandlerThread cb = new HandlerThread("rendered");
    private final Thread drain;
    private final HandlerThread present = new HandlerThread("present", android.os.Process.THREAD_PRIORITY_URGENT_DISPLAY);
    private final ArrayDeque<Integer> ready = new ArrayDeque<>();
    private static final int LATE_MS = 11;
    private final Handler presenter;
    private int least = 99, calm, over, limit = 3, hold = 60 * 10;
    private long refresh, lastShown, lastLate, lastDrop = -1_000_000;
    private boolean waitOnce, primed;
    /** Frames given to the decoder and frames taken out. The decoder itself always holds about two. */
    private static final int IN_DECODER = 2;
    private final AtomicInteger queued = new AtomicInteger();
    private int released, shownCount, stillLeast = 99, stillFor;
    /** A frame this small carries no visible change. Scrolling and video are well above it. */
    private static final int STILL_BYTES = 1200;
    private final ConcurrentHashMap<Long, Boolean> tiny = new ConcurrentHashMap<>();
    private final HashSet<Integer> stills = new HashSet<>();
    private volatile boolean running = true;
    private final boolean trace;
    private boolean needKey = true;

    VideoOut(Session s, String mime, int w, int h, int fps, boolean trace, Surface surface) throws Exception {
        this.trace = trace;
        session = s;
        codec = MediaCodec.createDecoderByType(mime);
        MediaFormat f = MediaFormat.createVideoFormat(mime, w, h);
        f.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 2 << 20);
        f.setInteger(MediaFormat.KEY_PRIORITY, 0);
        f.setInteger(MediaFormat.KEY_OPERATING_RATE, fps * 2);
        f.setInteger("low-latency", 1);
        codec.configure(f, surface, null, 0);
        cb.start();
        codec.setOnFrameRenderedListener((c, pts, nano) -> session.send(Session.RENDERED, pts, nano / 1000),
                new Handler(cb.getLooper()));
        codec.start();
        Log.i("MacCast", "decoder " + codec.getName() + " " + mime + " " + w + "x" + h);
        drain = new Thread(this::drainLoop, "drain");
        drain.setPriority(Thread.MAX_PRIORITY);
        drain.start();
        present.start();
        presenter = new Handler(present.getLooper());
        presenter.post(() -> Choreographer.getInstance().postFrameCallback(this::onRefresh));
    }

    void frame(byte[] b, int off, int len, long pts, boolean key) {
        if (needKey && !key) { session.send(Session.NEED_KEY, 0, 0); return; }
        int i = codec.dequeueInputBuffer(50_000);
        if (i < 0) { needKey = true; session.send(Session.NEED_KEY, 0, 0); return; }
        ByteBuffer in = codec.getInputBuffer(i);
        if (in.capacity() < len) {
            codec.queueInputBuffer(i, 0, 0, pts, 0);
            needKey = true;
            return;
        }
        needKey = false;
        in.clear();
        in.put(b, off, len);
        if (!key && len < STILL_BYTES) tiny.put(pts, true);
        queued.incrementAndGet();
        codec.queueInputBuffer(i, 0, len, pts, key ? MediaCodec.BUFFER_FLAG_KEY_FRAME : 0);
    }

    private void drainLoop() {
        MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
        try {
            while (running) {
                int i = codec.dequeueOutputBuffer(info, 100_000);
                if (i < 0) continue;
                if (trace) session.send(Session.DECODED, info.presentationTimeUs, System.nanoTime() / 1000);
                boolean still = tiny.remove(info.presentationTimeUs) != null;
                synchronized (ready) { ready.add(i); if (still) stills.add(i); }
            }
        } catch (IllegalStateException e) {
            if (running) { Log.w("MacCast", "decoder stopped", e); session.close(); }
        }
    }

    private void onRefresh(long nanos) {
        if (!running) return;
        Choreographer.getInstance().postFrameCallback(this::onRefresh);
        // Hand over late in the refresh, so a frame decoded meanwhile still makes the next one.
        presenter.postAtTime(this::showNext, nanos / 1_000_000 + LATE_MS);
    }

    /**
     * Learns how many spare frames this network needs. A stall adds spares by itself, because frames that arrive late
     * queue up. Every drop is a visible jump, so spares are dropped one at a time and only after a calm period.
     */
    private void pace(int n, int depth) {
        refresh++;
        if (n == 0) {
            long gap = refresh - lastShown;
            if (gap <= 12 && lastShown > 0) {   // a stall, not a still screen
                if (gap == 1 && refresh - lastDrop < 60 * 60) hold = Math.min(hold * 2, 60 * 300);
                if (refresh - lastLate < 60 * 3 || gap > 1) limit = Math.min(limit + 1, 9);
                lastLate = refresh;
            }
            calm = 0; least = 99; over = 0;
            return;
        }
        boolean still = stills.contains(ready.peek());
        int want = refresh - lastLate < 60 * 60 ? 3 : 2;
        // While the picture is not changing, nobody can see a repeated or dropped frame. Use that to build the
        // right number of spares before motion starts, and to get rid of extra delay.
        // Decide on the lowest count of the last 20 refreshes, because a single reading jumps up and down.
        stillLeast = still ? Math.min(stillLeast, depth) : 99;
        stillFor = still ? stillFor + 1 : 0;
        boolean decide = stillFor >= 20;
        boolean unseen = decide && n > 1 && stillLeast > want, grow = decide && stillLeast < want;
        if (decide) { stillFor = 0; stillLeast = 99; }
        waitOnce = !primed && (grow || n == 1 && refresh - lastShown > 12);
        primed = waitOnce;
        if (waitOnce) return;
        lastShown = refresh;
        least = Math.min(least, depth);
        over = depth > limit ? over + 1 : 0;
        // Decoder start-up piles up frames. Clear them at once instead of carrying the delay along.
        boolean starting = ++shownCount < 90 && depth > 2 && shownCount % 3 == 0;
        calm++;
        // In motion, many unused spares go quickly (one a second), the last few slowly.
        boolean spare = least >= 4 ? calm >= 60 : least > want && calm >= hold;
        if (over >= 20 || spare || starting || unseen) {
            release(false);
            if (least < 4 && !starting && !unseen) lastDrop = refresh;
            if (limit > 3 && (spare || unseen)) limit--;
            calm = 0; least = 99; over = 0;
        } else if (calm >= hold) { calm = 0; least = 99; }
    }

    private void release(boolean show) {
        Integer i = ready.poll();
        stills.remove(i);
        released++;
        if (show) codec.releaseOutputBuffer(i, System.nanoTime()); else codec.releaseOutputBuffer(i, false);
    }

    private void showNext() {
        if (!running) return;
        try {
            synchronized (ready) {
                pace(ready.size(), queued.get() - released - IN_DECODER);
                if (!ready.isEmpty() && !waitOnce) release(true);
                waitOnce = false;
            }
        } catch (IllegalStateException e) {
            if (running) { Log.w("MacCast", "present stopped", e); session.close(); }
        }
    }

    void close() {
        running = false;
        present.quitSafely();
        try { drain.join(500); present.join(500); } catch (InterruptedException ignored) { }
        try { codec.stop(); } catch (IllegalStateException ignored) { }
        codec.release();
        cb.quitSafely();
    }
}
