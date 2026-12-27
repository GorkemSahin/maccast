package local.maccast;

import java.io.DataInputStream;
import java.io.EOFException;
import java.io.IOException;
import java.io.OutputStream;
import java.net.Socket;
import java.nio.ByteBuffer;
import java.security.SecureRandom;
import javax.crypto.Cipher;
import javax.crypto.Mac;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/** One encrypted connection from the Mac. Only a sender that holds the shared key can pass read(). */
final class Session {
    static final int CONFIG = 1, VIDEO = 2, AUDIO = 3, PING = 4, CURSOR = 5, CURSOR_IMAGE = 6;
    static final int PONG = 10, NEED_KEY = 11, RECEIVED = 12, RENDERED = 13, DECODED = 14;
    private static final int MAX = 8 << 20;

    final Socket socket;
    private final DataInputStream in;
    private final OutputStream out;
    private final SecretKeySpec rxKey, txKey;
    private final Cipher rx = Cipher.getInstance("AES/GCM/NoPadding");
    private final Cipher tx = Cipher.getInstance("AES/GCM/NoPadding");
    private long rxCount, txCount;
    private byte[] enc = new byte[1 << 20];
    byte[] msg = new byte[1 << 20];

    Session(Socket s, byte[] psk) throws Exception {
        socket = s;
        s.setTcpNoDelay(true);
        s.setSoTimeout(5000);
        in = new DataInputStream(new java.io.BufferedInputStream(s.getInputStream(), 1 << 16));
        out = s.getOutputStream();
        byte[] hello = new byte[20];
        in.readFully(hello);
        if (hello[0] != 'M' || hello[1] != 'C' || hello[2] != 'S' || hello[3] != '1') throw new IOException("bad hello");
        byte[] nonce = new byte[16];
        new SecureRandom().nextBytes(nonce);
        out.write(nonce);
        out.flush();
        rxKey = derive(psk, nonce, hello, "c2s");
        txKey = derive(psk, nonce, hello, "s2c");
    }

    private static SecretKeySpec derive(byte[] psk, byte[] sn, byte[] hello, String label) throws Exception {
        Mac m = Mac.getInstance("HmacSHA256");
        m.init(new SecretKeySpec(psk, "HmacSHA256"));
        m.update(sn);
        m.update(hello, 4, 16);
        m.update(label.getBytes("US-ASCII"));
        return new SecretKeySpec(m.doFinal(), "AES");
    }

    private static GCMParameterSpec iv(long n) {
        return new GCMParameterSpec(128, ByteBuffer.allocate(12).putInt(0).putLong(n).array());
    }

    /** Reads one message into msg and returns its length. Byte 0 is the type. */
    int read() throws Exception {
        int n = in.readInt();
        if (n < 17 || n > MAX) throw new EOFException("bad length");
        if (enc.length < n) { enc = new byte[n * 2]; msg = new byte[n * 2]; }
        in.readFully(enc, 0, n);
        rx.init(Cipher.DECRYPT_MODE, rxKey, iv(rxCount++));
        return rx.doFinal(enc, 0, n, msg, 0);
    }

    synchronized void send(int type, long a, long b) {
        try {
            byte[] p = ByteBuffer.allocate(17).put((byte) type).putLong(a).putLong(b).array();
            tx.init(Cipher.ENCRYPT_MODE, txKey, iv(txCount++));
            byte[] c = tx.doFinal(p);
            out.write(ByteBuffer.allocate(4 + c.length).putInt(c.length).put(c).array());
            out.flush();
        } catch (Exception e) {
            close();
        }
    }

    void close() {
        try { socket.close(); } catch (IOException ignored) { }
    }
}
