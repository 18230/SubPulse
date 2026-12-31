package com.subpulse.mobile;

import java.util.ArrayDeque;
import okio.ByteString;
import java.util.function.Predicate;

/** PCM stays in RAM until release. A failed or cancelled recording can never be retried. */
final class HeldRecording {
    private static final int LIMIT = 300 * 32000;
    private static final int CHUNK = 32000;
    private final ArrayDeque<byte[]> chunks = new ArrayDeque<>();
    private int size;
    private boolean closed;

    synchronized boolean append(byte[] pcm, int count) {
        if (closed) return false;
        if (size + count > LIMIT) {
            discard();
            return false;
        }
        int offset = 0;
        while (offset < count) {
            int pos = size % CHUNK;
            if (pos == 0) chunks.addLast(new byte[CHUNK]);
            int n = Math.min(CHUNK - pos, count - offset);
            System.arraycopy(pcm, offset, chunks.getLast(), pos, n);
            offset += n;
            size += n;
        }
        return true;
    }

    synchronized int byteCount() { return size; }

    synchronized boolean release(Predicate<ByteString> send) {
        if (closed) return false;
        try {
            for (byte[] chunk : chunks) {
                int n = Math.min(size, CHUNK);
                if (!send.test(ByteString.of(chunk, 0, n))) return false;
                size -= n;
            }
            return true;
        } finally {
            discard();
        }
    }

    synchronized void discard() {
        closed = true;
        chunks.clear();
        size = 0;
    }
}
