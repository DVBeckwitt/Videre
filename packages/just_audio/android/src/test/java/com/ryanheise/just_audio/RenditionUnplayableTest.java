package com.ryanheise.just_audio;

import androidx.media3.common.MimeTypes;
import androidx.media3.common.PlaybackException;
import androidx.media3.exoplayer.ExoPlaybackException;
import org.junit.Test;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

public class RenditionUnplayableTest {
    @Test public void onlyExplicitAudioFormatFailuresIdentifyTheRendition() {
        int renderer = ExoPlaybackException.TYPE_RENDERER;
        for (int code : new int[]{PlaybackException.ERROR_CODE_DECODING_FORMAT_EXCEEDS_CAPABILITIES,
                PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED}) {
            assertTrue(BackendRetryability.isRenditionUnplayable(renderer, code, MimeTypes.AUDIO_AAC, "https", null));
            assertFalse(BackendRetryability.isRenditionUnplayable(renderer, code, MimeTypes.VIDEO_H264, "https", null));
        }
        for (int code : new int[]{PlaybackException.ERROR_CODE_DECODER_INIT_FAILED,
                PlaybackException.ERROR_CODE_DECODING_FAILED, PlaybackException.ERROR_CODE_DECODING_RESOURCES_RECLAIMED,
                PlaybackException.ERROR_CODE_AUDIO_TRACK_INIT_FAILED, PlaybackException.ERROR_CODE_DRM_SYSTEM_ERROR}) {
            assertFalse(BackendRetryability.isRenditionUnplayable(renderer, code, MimeTypes.AUDIO_AAC, "file", null));
        }
    }

    @Test public void aParserFailureIdentifiesOnlyADirectlyOpenedLocalContainer() {
        int source = ExoPlaybackException.TYPE_SOURCE;
        for (int code : new int[]{PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED,
                PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED}) {
            for (String scheme : new String[]{"file", "content"}) {
                assertTrue(BackendRetryability.isRenditionUnplayable(source, code, null, scheme, null));
                assertFalse(BackendRetryability.isRenditionUnplayable(source, code, null, scheme, MimeTypes.APPLICATION_MPD));
            }
            assertFalse(BackendRetryability.isRenditionUnplayable(source, code, null, "https", null));
        }
        for (int code : new int[]{PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS,
                PlaybackException.ERROR_CODE_PARSING_MANIFEST_MALFORMED,
                PlaybackException.ERROR_CODE_PARSING_MANIFEST_UNSUPPORTED}) {
            assertFalse(BackendRetryability.isRenditionUnplayable(source, code, null, "https", null));
        }
    }
}
