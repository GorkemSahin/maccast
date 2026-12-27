package local.maccast;

import android.content.Context;
import android.view.Choreographer;
import android.view.View;

/**
 * Two almost invisible pixels that change on every refresh. With a 24 or 30 fps stream the TV would otherwise compose the
 * screen only now and then. Each time it may just catch the panel's next refresh or just miss it, so frames stay too long or
 * too short. When it composes on every refresh, it stays in step.
 */
final class Pulse extends View implements Choreographer.FrameCallback {
    private volatile boolean on;
    private boolean ticking, odd;

    Pulse(Context c) { super(c); setVisibility(GONE); }

    /** From any thread. */
    void run(boolean yes) {
        on = yes;
        post(() -> {
            setVisibility(on ? VISIBLE : GONE);
            if (on && !ticking) { ticking = true; Choreographer.getInstance().postFrameCallback(this); }
        });
    }

    @Override public void doFrame(long nanos) {
        if (!on) { ticking = false; return; }
        odd = !odd;
        setBackgroundColor(odd ? 0x01000000 : 0x02000000);
        Choreographer.getInstance().postFrameCallback(this);
    }
}
