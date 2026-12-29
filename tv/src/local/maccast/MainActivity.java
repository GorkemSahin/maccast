package local.maccast;

import android.app.Activity;
import android.bluetooth.BluetoothAdapter;
import android.graphics.Color;
import android.graphics.drawable.GradientDrawable;
import android.net.wifi.WifiManager;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.os.Build;
import android.os.Bundle;
import android.provider.Settings;
import android.util.Log;
import android.view.Gravity;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.View;
import android.view.WindowManager;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;
import java.io.DataInputStream;
import java.io.InputStream;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.Locale;

/** Listens only while this screen is open. Nothing runs in the background. */
public final class MainActivity extends Activity implements SurfaceHolder.Callback {
    private static final int PORT = 47800;
    private FrameLayout root;
    private SurfaceView view;
    private TextView label, name;
    private View idle;
    private CursorLayer cursor;
    private Pulse pulse;
    private WifiManager.WifiLock wifi;
    private final Object lock = new Object();
    private boolean surfaceReady;
    private volatile ServerSocket server;
    private volatile Session session;
    private byte[] key;
    private NsdManager nsd;
    private NsdManager.RegistrationListener reg;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        root = new FrameLayout(this);
        root.setBackgroundColor(Color.BLACK);
        view = new SurfaceView(this);
        view.getHolder().addCallback(this);
        root.addView(view, new FrameLayout.LayoutParams(-1, -1, Gravity.CENTER));
        cursor = new CursorLayer(this, view);
        root.addView(cursor, new FrameLayout.LayoutParams(1, 1));
        pulse = new Pulse(this);
        root.addView(pulse, new FrameLayout.LayoutParams(2, 2, Gravity.BOTTOM | Gravity.END));
        float dp = getResources().getDisplayMetrics().density;
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setGravity(Gravity.CENTER);
        box.setBackground(new GradientDrawable(GradientDrawable.Orientation.TL_BR, new int[] {0xFF1B1036, 0xFF120B22, 0xFF2A0F2C}));
        ImageView logo = new ImageView(this);
        logo.setImageResource(R.drawable.icon);
        box.addView(logo, new LinearLayout.LayoutParams((int) (132 * dp), (int) (132 * dp)));
        label = new TextView(this);
        label.setTextColor(0xF2FFFFFF);
        label.setTextSize(24);
        label.setGravity(Gravity.CENTER);
        label.setPadding(0, (int) (22 * dp), 0, 0);
        box.addView(label);
        name = new TextView(this);
        name.setTextColor(0x99FFFFFF);
        name.setTextSize(16);
        name.setGravity(Gravity.CENTER);
        name.setPadding(0, (int) (10 * dp), 0, 0);
        box.addView(name);
        idle = box;
        root.addView(idle, new FrameLayout.LayoutParams(-1, -1));
        wifi = ((WifiManager) getApplicationContext().getSystemService(WIFI_SERVICE))
                .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "maccast");
        wifi.setReferenceCounted(false);
        setContentView(root);
        root.setSystemUiVisibility(View.SYSTEM_UI_FLAG_FULLSCREEN | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                | View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY);
        try (InputStream in = getAssets().open("key.bin")) {
            key = new byte[32];
            new DataInputStream(in).readFully(key);
        } catch (Exception e) { throw new RuntimeException(e); }
    }

    @Override protected void onStart() {
        super.onStart();
        idle();
        try {
            ServerSocket s = new ServerSocket();
            s.setReuseAddress(true);
            s.bind(new InetSocketAddress(PORT));
            server = s;
            new Thread(() -> acceptLoop(s), "accept").start();
            NsdServiceInfo i = new NsdServiceInfo();
            i.setServiceName(deviceName());
            i.setServiceType("_maccast._tcp");
            i.setPort(PORT);
            nsd = (NsdManager) getSystemService(NSD_SERVICE);
            reg = new NsdManager.RegistrationListener() {
                public void onRegistrationFailed(NsdServiceInfo x, int e) { Log.w("MacCast", "nsd failed " + e); }
                public void onUnregistrationFailed(NsdServiceInfo x, int e) { }
                public void onServiceRegistered(NsdServiceInfo x) {
                    // May differ from what was asked: a second device with the same name gets a number.
                    runOnUiThread(() -> name.setText(x.getServiceName()));
                }
                public void onServiceUnregistered(NsdServiceInfo x) { }
            };
            nsd.registerService(i, NsdManager.PROTOCOL_DNS_SD, reg);
        } catch (Exception e) {
            Log.e("MacCast", "listen", e);
            label.setText("MacCast could not start: " + e.getMessage());
        }
    }

    @Override protected void onStop() {
        super.onStop();
        if (reg != null) { nsd.unregisterService(reg); reg = null; }
        try { if (server != null) server.close(); } catch (Exception ignored) { }
        server = null;
        Session s = session;
        if (s != null) s.close();
    }

    /** The name the person gave this TV or projector in its settings, or else its model. The Mac shows it. */
    private String deviceName() {
        String n = Settings.Global.getString(getContentResolver(), Settings.Global.DEVICE_NAME);
        if (n == null || n.trim().isEmpty()) n = Build.MODEL;
        n = n.trim();
        // Bonjour allows 63 bytes. Leave room for a number.
        while (n.getBytes(StandardCharsets.UTF_8).length > 55) n = n.substring(0, n.offsetByCodePoints(n.length(), -1));
        return n;
    }

    private void idle() {
        runOnUiThread(() -> {
            getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
            label.setText(Locale.getDefault().getLanguage().equals("tr") ? "Hazır. Mac'inde MacCast'i aç ve Başlat'a bas."
                    : "Ready. Open MacCast on your Mac and press Start.");
            idle.setVisibility(View.VISIBLE);
        });
    }

    private void acceptLoop(ServerSocket s) {
        android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_URGENT_DISPLAY);
        while (server == s) {
            try (Socket c = s.accept()) {
                serve(c);
            } catch (Exception e) {
                if (server == s) Log.i("MacCast", "session ended: " + e);
            }
            session = null;
            if (server == s) idle();
        }
    }

    private void serve(Socket c) throws Exception {
        VideoOut video = null;
        AudioOut audio = null;
        int streamW = 1920, bufferMs = 0;
        Clock clock = new Clock();
        Session s = new Session(c, key);
        session = s;
        wifi.acquire();
        boolean bluetoothPaused = pauseBluetooth();
        try {
            while (true) {
                int n = s.read();
                ByteBuffer m = ByteBuffer.wrap(s.msg, 0, n);
                switch (m.get()) {
                    case Session.CONFIG: {
                        int hevc = m.get(), w = m.getShort(), h = m.getShort(), fps = m.get() & 0xff;
                        boolean trace = m.hasRemaining() && m.get() == 1;
                        bufferMs = m.remaining() >= 2 ? Math.min(m.getShort(), 1000) : 0;
                        cursor.setDelay(bufferMs, clock);
                        if (video != null) { video.close(); video = null; }
                        streamW = w;
                        layout(w, h);
                        pulse.run(fps < 60);
                        synchronized (lock) { while (!surfaceReady) lock.wait(3000); }
                        video = new VideoOut(s, hevc == 1 ? "video/hevc" : "video/avc", w, h, fps, trace, bufferMs, clock, view.getHolder().getSurface());
                        s.send(Session.NEED_KEY, 0, 0);
                        break;
                    }
                    case Session.VIDEO: {
                        int flags = m.get();
                        long ts = m.getLong();
                        s.send(Session.RECEIVED, ts, System.nanoTime() / 1000);
                        if (video != null) video.frame(s.msg, m.position(), m.remaining(), ts, (flags & 1) != 0, (flags & 2) != 0);
                        break;
                    }
                    case Session.AUDIO: {
                        if (audio == null) audio = new AudioOut(clock, bufferMs);
                        long at = m.getLong();
                        audio.play(s.msg, m.position(), m.remaining(), at);
                        break;
                    }
                    case Session.CURSOR: {
                        long ts = m.getLong();
                        int x = m.getShort() & 0xffff, y = m.getShort() & 0xffff;
                        cursor.move(ts, x == 0xffff ? -1 : x / 65534f, y / 65534f);
                        break;
                    }
                    case Session.CURSOR_IMAGE: {
                        float hx = m.getFloat(), hy = m.getFloat(), w = m.getFloat(), h = m.getFloat();
                        cursor.image(s.msg, m.position(), m.remaining(), hx, hy, w, h, streamW);
                        break;
                    }
                    case Session.PING: {
                        long sent = m.getLong();
                        clock.sample(sent);
                        s.send(Session.PONG, sent, System.nanoTime() / 1000);
                        break;
                    }
                    default:
                }
            }
        } finally {
            s.close();
            wifi.release();
            if (bluetoothPaused) BluetoothAdapter.getDefaultAdapter().enable();
            cursor.reset();
            pulse.run(false);
            if (video != null) video.close();
            if (audio != null) audio.close();
        }
    }

    /** Bluetooth shares the 2.4 GHz radio with Wi-Fi. Turned off while casting, but only if nothing is paired. */
    private boolean pauseBluetooth() {
        BluetoothAdapter b = BluetoothAdapter.getDefaultAdapter();
        return b != null && b.isEnabled() && b.getBondedDevices().isEmpty() && b.disable();
    }

    private void layout(int w, int h) {
        runOnUiThread(() -> {
            getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
            float k = Math.min(root.getWidth() / (float) w, root.getHeight() / (float) h);
            view.setLayoutParams(new FrameLayout.LayoutParams(Math.round(w * k), Math.round(h * k), Gravity.CENTER));
            idle.setVisibility(View.GONE);
        });
    }

    @Override public void surfaceCreated(SurfaceHolder h) { synchronized (lock) { surfaceReady = true; lock.notifyAll(); } }
    @Override public void surfaceChanged(SurfaceHolder h, int f, int w, int hh) { }
    @Override public void surfaceDestroyed(SurfaceHolder h) {
        synchronized (lock) { surfaceReady = false; }
        Session s = session;
        if (s != null) s.close();
    }
}
