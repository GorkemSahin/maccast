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
import java.util.Arrays;
import java.util.Iterator;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.locks.LockSupport;

/**
 * Hardware decoder. At 60 fps it shows one frame per screen refresh, and drops a frame only when a spare one keeps waiting.
 * SlowPacer times streams of 30 fps.
 */
final class VideoOut {
    private final MediaCodec codec;
    private final Session session;
    private final HandlerThread cb = new HandlerThread("rendered");
    private final Thread drain;
    private final HandlerThread present = new HandlerThread("present", android.os.Process.THREAD_PRIORITY_URGENT_DISPLAY);
    private final ArrayDeque<Out> ready = new ArrayDeque<>();
    /** A decoded frame. `still`: looks like the frame before it. `soonest`: see SlowPacer. */
    private static final class Out {
        final int index, soonest; final long pts; final boolean still;
        Out(int i, long p, boolean s, int so) { index = i; pts = p; still = s; soonest = so; }
    }
    /** When to hand a frame over, in ms after the start of a refresh. The screen takes it at about 17. */
    private final int handOver;
    private final Handler presenter;
    /** Only for streams slower than the screen. */
    private final SlowPacer slow;
    private int least = 99, calm, over, limit = 3, hold = 60 * 10;
    private long refresh, lastShown, lastLate, lastDrop = -1_000_000;
    private boolean waitOnce, primed;
    /** Frames given to the decoder and frames taken out. The decoder itself always holds about two. */
    private static final int IN_DECODER = 2;
    private final AtomicInteger queued = new AtomicInteger();
    private int released, shownCount, stillLeast = 99, stillFor;
    private final ConcurrentHashMap<Long, Boolean> unchanged = new ConcurrentHashMap<>();
    private volatile boolean running = true;
    private final boolean trace;
    private boolean needKey = true;

    /** Film mode: frames wait here, still compressed, so that a network stall of this length stays invisible. */
    private final int bufferMs;
    private final Clock clock;
    private final LinkedBlockingQueue<Waiting> waiting = new LinkedBlockingQueue<>();
    private Thread feeder;
    private static final class Waiting {
        final byte[] data; final long pts; final boolean key, still;
        Waiting(byte[] d, long p, boolean k, boolean s) { data = d; pts = p; key = k; still = s; }
    }

    VideoOut(Session s, String mime, int w, int h, int fps, boolean trace, int bufferMs, Clock clock, Surface surface) throws Exception {
        this.bufferMs = bufferMs;
        this.clock = clock;
        this.trace = trace;
        slow = fps < 60 ? new SlowPacer(bufferMs > 0 ? 2 : 1) : null;
        handOver = bufferMs > 0 || slow != null ? 3 : 11;
        session = s;
        codec = MediaCodec.createDecoderByType(mime);
        MediaFormat f = MediaFormat.createVideoFormat(mime, w, h);
        f.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 2 << 20);
        f.setInteger(MediaFormat.KEY_PRIORITY, 0);
        // The Realtek decoder ignores this and reads the rate from the stream, where the Mac writes it (FrameRate.swift).
        f.setInteger(MediaFormat.KEY_FRAME_RATE, fps);
        f.setInteger(MediaFormat.KEY_OPERATING_RATE, fps * 2);
        f.setInteger("low-latency", 1);
        codec.configure(f, surface, null, 0);
        cb.start();
        codec.setOnFrameRenderedListener((c, pts, nano) -> {
                    if (trace) Log.i("MCSHOW", pts + " " + nano / 1000);
                    clock.shown(pts, nano / 1000);
                    session.send(Session.RENDERED, pts, nano / 1000);
                },
                new Handler(cb.getLooper()));
        codec.start();
        Log.i("MacCast", "decoder " + codec.getName() + " " + mime + " " + w + "x" + h);
        drain = new Thread(this::drainLoop, "drain");
        drain.setPriority(Thread.MAX_PRIORITY);
        drain.start();
        if (bufferMs > 0) {
            feeder = new Thread(this::feedLoop, "feed");
            feeder.setPriority(Thread.MAX_PRIORITY);
            feeder.start();
        }
        present.start();
        presenter = new Handler(present.getLooper());
        presenter.post(() -> Choreographer.getInstance().postFrameCallback(this::onRefresh));
    }

    /** @param still true if the picture is the same as in the frame before */
    void frame(byte[] b, int off, int len, long pts, boolean key, boolean still) {
        if (bufferMs == 0) { decode(b, off, len, pts, key, still); return; }
        waiting.add(new Waiting(Arrays.copyOfRange(b, off, off + len), pts, key, still));
    }

    private void feedLoop() {
        try {
            while (running) {
                Waiting f = waiting.take();
                if (clock.ready()) {
                    long us = clock.toTv(f.pts) + bufferMs * 1000L - Clock.now();
                    if (us > 0) LockSupport.parkNanos(Math.min(us, bufferMs * 1000L) * 1000);
                }
                if (running) decode(f.data, 0, f.data.length, f.pts, f.key, f.still);
            }
        } catch (InterruptedException ignored) {
        } catch (IllegalStateException e) {
            if (running) { Log.w("MacCast", "feed stopped", e); session.close(); }
        }
    }

    private void decode(byte[] b, int off, int len, long pts, boolean key, boolean still) {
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
        if (still) unchanged.put(pts, true);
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
                boolean still = unchanged.remove(info.presentationTimeUs) != null;
                synchronized (ready) { ready.add(new Out(i, info.presentationTimeUs, still, slow == null ? 0 : slow.soonest())); }
            }
        } catch (IllegalStateException e) {
            if (running) { Log.w("MacCast", "decoder stopped", e); session.close(); }
        }
    }

    private volatile long vsync;
    private void onRefresh(long nanos) {
        vsync = nanos;
        if (!running) return;
        Choreographer.getInstance().postFrameCallback(this::onRefresh);
        // Fast mode hands over late, so a frame decoded meanwhile still makes the next refresh. Film mode always has frames
        // ready, so it hands over early and stays safe when the TV is briefly busy.
        presenter.postAtTime(this::showNext, nanos / 1_000_000 + handOver);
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
        boolean still = ready.peek().still;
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
        Out o = ready.poll();
        int i = o.index;
        if (trace) Log.i("MCPACE", o.pts + " " + (show ? 1 : 2) + " " + ready.size() + " 0 " + System.nanoTime() / 1000 + " " + vsync / 1000);
        released++;
        if (show) codec.releaseOutputBuffer(i, System.nanoTime()); else codec.releaseOutputBuffer(i, false);
    }

    private void showSlow() {
        slow.tick();
        while (!ready.isEmpty()) {
            Iterator<Out> i = ready.iterator();
            Out a = i.next();
            int what = slow.next(a.pts, a.soonest, i.hasNext() ? i.next().pts : -1, a.still);
            if (what == SlowPacer.WAIT) return;
            release(what == SlowPacer.SHOW);
            if (what == SlowPacer.SHOW) return;
        }
    }

    private void showNext() {
        if (!running) return;
        try {
            synchronized (ready) {
                if (slow != null) { showSlow(); return; }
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
        if (feeder != null) {
            feeder.interrupt();
            try { feeder.join(500); } catch (InterruptedException ignored) { }
        }
        try { drain.join(500); present.join(500); } catch (InterruptedException ignored) { }
        try { codec.stop(); } catch (IllegalStateException ignored) { }
        codec.release();
        cb.quitSafely();
    }
}
