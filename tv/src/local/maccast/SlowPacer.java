package local.maccast;

/**
 * Decides when to show frames of a stream that is slower than the screen, such as 24 or 30 frames a second.
 * Every frame stays for as many refreshes as it did on the Mac. That keeps a film's own rhythm and needs no fixed frame rate.
 * No Android classes here, so that tools/PacerTest.java can run it on a computer. Times are counted in screen refreshes.
 */
final class SlowPacer {
    static final int WAIT = 0, SHOW = 1, DROP = 2;
    private static final double REFRESH_US = 1_000_000 / 60.0;
    private static final int MOST = 8, MINUTE = 60 * 60;
    private final int least;
    private long refresh, lastLate = -MINUTE, windowStart, firstPts;
    private int margin = Integer.MAX_VALUE, windows, want;
    private boolean started;
    /** Add this to a frame's Mac time, in refreshes, to get the refresh it is due at. */
    private double offset;

    /** @param least how many refreshes before its turn a frame should be ready, at the least */
    SlowPacer(int least) { this.least = want = least; }

    /** Call once per refresh, before next(). */
    void tick() { refresh++; }
    /** The refresh at which a frame that comes out of the decoder now can be shown at the earliest. */
    int soonest() { return (int) refresh + 1; }

    private double exact(long pts) { return offset + (pts - firstPts) / REFRESH_US; }

    /**
     * Call until it returns WAIT or SHOW. DROP means: throw the first frame away and call again.
     * @param pts first waiting frame   @param soonest what soonest() gave when it came out of the decoder
     * @param nextPts the frame after it, or -1   @param still true if it looks like the frame before it
     */
    int next(long pts, int soonest, long nextPts, boolean still) {
        if (!started) { started = true; firstPts = pts; offset = refresh + want; windowStart = refresh; }
        double at = exact(pts);
        long due = Math.round(at);
        if (due - refresh > 60) { offset += refresh + want - at; at = exact(pts); due = Math.round(at); }   // times jumped
        if (refresh < due) return WAIT;
        if (nextPts >= 0 && refresh >= Math.round(exact(nextPts))) return DROP;
        if (soonest > due) {
            // It came too late, so the picture has already paused. Wait one more refresh now, to have a spare one next time.
            offset += refresh - due + 1;
            if (refresh - lastLate < MINUTE) want = Math.min(want + 1, MOST);
            lastLate = refresh;
            window();
            return WAIT;
        }
        // Follow the Mac's refresh slowly. Otherwise the due time drifts to halfway between two refreshes and flips back and forth.
        offset -= (at - due) * 0.05;
        margin = (int) Math.min(margin, due - soonest);
        if (refresh - lastLate > MINUTE && want > least) { want--; lastLate = refresh; }
        // Too early all the time means needless delay. Take it back one refresh at a time, sooner while nothing moves.
        long length = still ? 20 : windows < 4 ? 30 : 60 * 5;
        if (refresh - windowStart >= length) {
            int extra = margin - want;
            if (extra > (windows < 4 ? 6 : 20)) offset -= extra; else if (extra > (still ? 0 : 1)) offset -= 1;
            window();
        }
        return SHOW;
    }

    private void window() { margin = Integer.MAX_VALUE; windowStart = refresh; windows++; }
}
