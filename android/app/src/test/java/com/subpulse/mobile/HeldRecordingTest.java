package com.subpulse.mobile;

import static org.junit.Assert.*;
import org.junit.Test;
import java.io.ByteArrayOutputStream;

public class HeldRecordingTest {
    @Test public void retainsFirstAndLastFramesAndUploadsOnce() {
        HeldRecording hold = new HeldRecording();
        byte[] frame = new byte[1280];
        ByteArrayOutputStream received = new ByteArrayOutputStream();
        for (int i = 0; i < 301; i++) {
            frame[0] = (byte)i;
            assertTrue(hold.append(frame, frame.length));
        }
        assertEquals(301 * 1280, hold.byteCount());
        assertTrue(hold.release(chunk -> {
            received.write(chunk.toByteArray(), 0, chunk.size());
            return true;
        }));
        assertEquals(0, hold.byteCount());
        byte[] data = received.toByteArray();
        assertEquals(301 * 1280, data.length);
        for (int i = 0; i < 301; i++) assertEquals((byte)i, data[i*1280]);
        assertFalse(hold.release(chunk -> { throw new AssertionError(); }));
    }

    @Test public void cancelledOrOversizeNeverSends() {
        HeldRecording hold = new HeldRecording();
        assertTrue(hold.append(new byte[50], 50));
        hold.discard();
        assertFalse(hold.release(chunk -> { throw new AssertionError(); }));
        HeldRecording big = new HeldRecording();
        byte[] block = new byte[32000];
        for (int i=0; i<300; ++i) assertTrue(big.append(block, block.length));
        assertFalse(big.append(block, 2));
        assertFalse(big.release(chunk -> { throw new AssertionError(); }));
    }
}
