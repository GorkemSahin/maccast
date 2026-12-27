package local.maccast;

/** Converts Mac times to TV times, using the fastest recent trip over the network. */
final class Clock {
    private long best = Long.MAX_VALUE, next = Long.MAX_VALUE;
    private int count;
    /** How long after capture a frame is on screen, in microseconds. Sound is held back by the same amount. */
    volatile long videoDelay;

    static long now() { return System.nanoTime() / 1000; }

    synchronized void sample(long macUs) {
        long d = now() - macUs;
        next = Math.min(next, d);
        best = Math.min(best, d);
        if (++count % 100 == 0) { best = next; next = Long.MAX_VALUE; }
    }

    synchronized boolean ready() { return best != Long.MAX_VALUE; }
    synchronized long toTv(long macUs) { return macUs + best; }

    void shown(long macUs, long tvUs) {
        if (!ready()) return;
        long d = tvUs - toTv(macUs);
        videoDelay = videoDelay == 0 ? d : videoDelay + (d - videoDelay) / 32;
    }
}
