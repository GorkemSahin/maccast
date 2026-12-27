package local.maccast;

import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioTrack;

/** 48 kHz stereo 16-bit output that drops sound rather than letting delay build up. */
final class AudioOut {
    private static final int RATE = 48000, FRAME = 4, PREFILL = RATE * 40 / 1000, LIMIT = RATE * 120 / 1000;
    private final AudioTrack track;
    private long written;

    AudioOut() {
        int min = AudioTrack.getMinBufferSize(RATE, AudioFormat.CHANNEL_OUT_STEREO, AudioFormat.ENCODING_PCM_16BIT);
        track = new AudioTrack.Builder()
                .setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE).build())
                .setAudioFormat(new AudioFormat.Builder().setSampleRate(RATE)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO).setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
                .setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
                .setBufferSizeInBytes(Math.max(min, LIMIT * FRAME)).build();
    }

    void play(byte[] b, int off, int len) {
        long queued = written - (track.getPlaybackHeadPosition() & 0xffffffffL);
        if (queued > LIMIT) return;
        int n = track.write(b, off, len, AudioTrack.WRITE_NON_BLOCKING);
        if (n > 0) written += n / FRAME;
        if (track.getPlayState() != AudioTrack.PLAYSTATE_PLAYING && written >= PREFILL) track.play();
    }

    void close() { track.release(); }
}
