package com.github.dvbeckwitt.videre.proxy;

import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import androidx.media3.common.C;
import org.junit.Test;

public class AudioTimestampRenderersFactoryTest {
    @Test
    public void skipsOnlyImpossibleTimestampMagnitudes() {
        long maxSafeTimestampUs = Long.MAX_VALUE / 2;
        assertFalse(AudioTimestampRenderersFactory.shouldSkipTimestamp(36, -20_000, false));
        assertFalse(AudioTimestampRenderersFactory.shouldSkipTimestamp(36, 0, false));
        assertFalse(AudioTimestampRenderersFactory.shouldSkipTimestamp(36, 3_600_000_000L, false));
        assertFalse(AudioTimestampRenderersFactory.shouldSkipTimestamp(36, maxSafeTimestampUs, false));
        assertFalse(AudioTimestampRenderersFactory.shouldSkipTimestamp(36, -maxSafeTimestampUs, false));
        assertTrue(AudioTimestampRenderersFactory.shouldSkipTimestamp(36, maxSafeTimestampUs + 1, false));
        assertTrue(AudioTimestampRenderersFactory.shouldSkipTimestamp(36, -maxSafeTimestampUs - 1, false));
        assertTrue(AudioTimestampRenderersFactory.shouldSkipTimestamp(36, Long.MAX_VALUE, false));
        assertTrue(AudioTimestampRenderersFactory.shouldSkipTimestamp(36, Long.MIN_VALUE, false));
        assertTrue(AudioTimestampRenderersFactory.shouldSkipTimestamp(36, C.TIME_UNSET, false));
    }

    @Test
    public void preservesEndOfStreamAndUnaffectedAndroidVersions() {
        assertFalse(AudioTimestampRenderersFactory.shouldSkipTimestamp(36, C.TIME_UNSET, true));
        assertFalse(AudioTimestampRenderersFactory.shouldSkipTimestamp(36, Long.MIN_VALUE, true));
        assertFalse(AudioTimestampRenderersFactory.shouldSkipTimestamp(35, Long.MIN_VALUE, false));
        assertFalse(AudioTimestampRenderersFactory.shouldSkipTimestamp(24, Long.MAX_VALUE, false));
        assertTrue(AudioTimestampRenderersFactory.shouldSkipTimestamp(37, C.TIME_UNSET, false));
    }
}
