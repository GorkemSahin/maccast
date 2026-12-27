package local.maccast;

import java.util.*;

/**
 * Runs the TV's pacing for slow streams against made-up networks and counts frames that stay too long or too short.
 * javac -d /tmp/pacer tv/src/local/maccast/SlowPacer.java tools/PacerTest.java && java -cp /tmp/pacer local.maccast.PacerTest
 */
public final class PacerTest {
    static int bad;

    /** @param holds the rhythm on the Mac, in refreshes   @param hz the TV's real refresh rate */
    static void run(String name, int[] holds, double hz, double jitterMs, double stallEvery, double stallMs, int most) {
        Random r = new Random(7);
        int n = 60 * 180, i = 0;
        double[] pts = new double[n], ready = new double[n];
        double t = 0, lastReady = 0;
        for (i = 0; i < n; i++) { pts[i] = t; t += holds[i % holds.length] * 1000 / 60.0; }
        for (i = 0; i < n; i++) {
            double stall = stallEvery > 0 && pts[i] % (stallEvery * 1000) < stallMs && pts[i] > 1000 ? stallMs - pts[i] % (stallEvery * 1000) : 0;
            // The decoder gives out a frame when the one after next arrives. Start-up takes 300 ms.
            double in = pts[Math.min(n - 1, i + 2)] + 20 + r.nextDouble() * jitterMs + stall;
            ready[i] = lastReady = Math.max(Math.max(lastReady, in), 300);
            pts[i] += r.nextGaussian() * 0.7;   // capture times wobble
        }
        SlowPacer p = new SlowPacer(2);
        ArrayDeque<int[]> q = new ArrayDeque<>();
        int next = 0, shown = -1, shownAt = 0, wrong = 0, dropped = 0, frames = 0;
        double delay = 0; long samples = 0;
        for (int k = 1; ; k++) {
            double now = 137.3 + k * 1000 / hz;
            while (next < n && ready[next] <= now) q.add(new int[] {next++, p.soonest()});
            if (next >= n) break;
            p.tick();
            while (!q.isEmpty()) {
                Iterator<int[]> it = q.iterator();
                int[] a = it.next();
                long after = it.hasNext() ? (long) (pts[it.next()[0]] * 1000) : -1;
                int d = p.next((long) (pts[a[0]] * 1000), a[1], after, false);
                if (d == SlowPacer.WAIT) break;
                q.poll();
                if (d == SlowPacer.DROP) { if (now > 6000) dropped++; continue; }
                if (shown >= 0 && now > 6000 && (a[0] != shown + 1 || k - shownAt != holds[shown % holds.length])) wrong++;
                shown = a[0]; shownAt = k; frames++;
                if (now > 6000) { delay += now - pts[a[0]]; samples++; }
                break;
            }
        }
        boolean ok = wrong <= most;
        if (!ok) bad++;
        System.out.printf("%s %-44s wrong holds %4d (allowed %d)  dropped %d  of %d frames, delay %.0f ms%n", ok ? "ok  " : "FAIL", name, wrong, most, dropped, frames, delay / samples);
    }

    public static void main(String[] a) {
        int[] film = {2, 3}, thirty = {2}, pal = {2, 3, 2, 3, 2}, odd = {4, 2, 5, 3};
        run("24 fps film, same clocks", film, 60, 8, 0, 0, 0);
        run("30 fps, same clocks", thirty, 60, 8, 0, 0, 0);
        run("25 fps, same clocks", pal, 60, 8, 0, 0, 0);
        run("uneven content", odd, 60, 8, 0, 0, 0);
        run("24 fps film, TV at 59.94", film, 59.94, 8, 0, 0, 30);
        run("30 fps, TV at 59.94", thirty, 59.94, 8, 0, 0, 30);
        run("30 fps, TV at 60.03", thirty, 60.03, 8, 0, 0, 20);
        run("24 fps film, 25 ms jitter", film, 60, 25, 0, 0, 6);
        run("30 fps, 100 ms stall every 20 s", thirty, 60, 8, 20, 100, 40);
        System.exit(bad > 0 ? 1 : 0);
    }
}
