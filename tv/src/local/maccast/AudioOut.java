package local.maccast;

import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioTimestamp;
import android.media.AudioTrack;
import android.util.Log;

/** 48 kHz stereo 16-bit output that keeps sound in step with the picture. */
final class AudioOut {
    private static final int RATE = 48000, FRAME = 4;
    /** Beyond this, sound jumps to its place. Below it, sound plays up to 0.5% faster or slower until it fits, which nobody hears. */
    private static final long JUMP_US = 120_000, START_US = 12_000, STOP_US = 3_000;
    private static final double MOST = 0.005;
    /** Never let less than this wait in the queue, or sound breaks up. In fast mode this keeps sound slightly behind the picture. */
    private static final long KEEP_US = 25_000;
    private final AudioTrack track;
    private final AudioTimestamp stamp = new AudioTimestamp();
    private final Clock clock;
    private final long firstDelay;
    private final int capacity;
    private final byte[] silence = new byte[RATE / 100 * FRAME];
    private byte[] out = new byte[0];
    private long written, primedAt, error, skip;
    /** Time from the end of the queue to the speaker, beyond what is queued. Learned while playing. */
    private long latency;
    private boolean priming, bending, placed;
    private double kept;
    private int settle, calls;
    /** Place of the next output sample in the current block. -1 is the last sample of the block before. */
    private double pos;
    private short lastL, lastR;

    AudioOut(Clock clock, int bufferMs) {
        this.clock = clock;
        firstDelay = (bufferMs + 100) * 1000L;
        int min = AudioTrack.getMinBufferSize(RATE, AudioFormat.CHANNEL_OUT_STEREO, AudioFormat.ENCODING_PCM_16BIT);
        track = new AudioTrack.Builder()
                .setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE).build())
                .setAudioFormat(new AudioFormat.Builder().setSampleRate(RATE)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO).setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
                .setPerformanceMode(bufferMs > 0 ? AudioTrack.PERFORMANCE_MODE_NONE : AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
                .setBufferSizeInBytes(Math.max(min, (bufferMs + 400) * RATE / 1000 * FRAME)).build();
        capacity = track.getBufferSizeInFrames();
    }

    void play(byte[] b, int at, int len, long macUs) {
        if (!clock.ready()) return;
        long now = Clock.now(), delay = clock.videoDelay > 0 ? clock.videoDelay : firstDelay;
        long wanted = clock.toTv(macUs) + delay, head = track.getPlaybackHeadPosition() & 0xffffffffL;
        boolean playing = track.getPlayState() == AudioTrack.PLAYSTATE_PLAYING;
        if (!playing || !priming && written <= head) {   // the start, or it ran dry
            written = head;
            primedAt = head;
            priming = true;
            bending = placed = false;
            pos = 0;
            quiet(Math.max(KEEP_US, wanted - now - latency));
            write(b, at, len);
            if (!playing) track.play();
            ready();
            return;
        }
        if (priming) {
            track.setBufferSizeInFrames(capacity);
            write(b, at, len);
            if (head > primedAt) { priming = false; settle = 15; kept = KEEP_US * 2; } else ready();
            return;
        }
        long queued = (written - head) * 1_000_000 / RATE, actual = now + queued + latency;
        if (track.getTimestamp(stamp) && stamp.framePosition > primedAt) {
            actual = stamp.nanoTime / 1000 + (written - stamp.framePosition) * 1_000_000 / RATE;
            latency = Math.max(0, Math.min(300_000, actual - now - queued));
        }
        kept += (queued - kept) / 32;
        if (settle > 0) { settle--; error = actual - wanted; } else error += (actual - wanted - error) / 16;
        if (++calls % 50 == 0) Log.d("MacCast", "sound error " + error / 1000 + " delay " + delay / 1000 + " queued " + queued / 1000 + (bending ? " bending" : ""));
        if (skip > 0) { skip -= len / FRAME; return; }
        // Right after the start one jump puts sound in its exact place. Nobody notices it there.
        long room = Math.max(0, (long) kept - KEEP_US);
        if (error > room) error = room;
        if (settle == 0 && Math.abs(error) > (placed ? JUMP_US : START_US)) {
            placed = true;
            Log.i("MacCast", "sound moved by " + -error / 1000 + " ms");
            if (error < 0) quiet(Math.min(-error, 1_000_000)); else skip = error * RATE / 1_000_000;
            settle = 25 + (int) (skip * FRAME / len);
            bending = false;
            pos = 0;
        } else if (settle == 0 && Math.abs(error) > START_US) bending = true;
        if (bending) bend(b, at, len); else write(b, at, len);
    }

    /**
     * Android starts to play only when the buffer is full. Without this, a start with less sound than that stayed silent
     * for the whole session. So make the buffer as small as what is in it, until playing begins.
     */
    private void ready() { track.setBufferSizeInFrames((int) (written - primedAt)); }

    /** Plays a block slightly faster or slower by placing its samples a little closer or wider. */
    private void bend(byte[] b, int at, int len) {
        int n = len / FRAME, k = 0;
        double step = 1 + Math.max(-MOST, Math.min(MOST, error / 4e6));
        if (out.length < len * 2) out = new byte[len * 2];
        boolean stop = false;
        while (pos < n - 1) {
            int i = (int) Math.floor(pos);
            double f = pos - i;
            // Stop only on a whole sample. Halfway between two, plain copying afterwards would click.
            if (Math.abs(error) < STOP_US && (f < MOST || f > 1 - MOST)) { pos = Math.rint(pos); stop = true; break; }
            put(k++, mix(i < 0 ? lastL : sample(b, at, i, 0), sample(b, at, i + 1, 0), f), mix(i < 0 ? lastR : sample(b, at, i, 1), sample(b, at, i + 1, 1), f));
            pos += step;
        }
        if (stop) {
            if (pos < 0) { put(k++, lastL, lastR); pos = 0; }
            write(out, 0, k * FRAME);
            write(b, at + (int) pos * FRAME, len - (int) pos * FRAME);
            bending = false;
            pos = 0;
            return;
        }
        lastL = sample(b, at, n - 1, 0);
        lastR = sample(b, at, n - 1, 1);
        pos -= n;
        write(out, 0, k * FRAME);
    }

    private static short sample(byte[] b, int at, int i, int ch) { int o = at + i * FRAME + ch * 2; return (short) (b[o] & 0xff | b[o + 1] << 8); }
    private static short mix(short a, short b, double f) { return (short) Math.round(a + (b - a) * f); }
    private void put(int k, short l, short r) {
        int o = k * FRAME;
        out[o] = (byte) l; out[o + 1] = (byte) (l >> 8); out[o + 2] = (byte) r; out[o + 3] = (byte) (r >> 8);
    }

    private void quiet(long us) {
        for (long n = us * RATE / 1_000_000; n > 0; n -= silence.length / FRAME) write(silence, 0, (int) Math.min(silence.length, n * FRAME));
    }

    private void write(byte[] b, int at, int len) {
        int n = track.write(b, at, len, AudioTrack.WRITE_NON_BLOCKING);
        if (n > 0) written += n / FRAME;
    }

    void close() { track.release(); }
}
