package com.ryanheise.just_audio;

import androidx.media3.common.MimeTypes;
import androidx.media3.common.PlaybackException;
import androidx.media3.exoplayer.ExoPlaybackException;
import androidx.media3.exoplayer.source.UnrecognizedInputFormatException;
import com.github.dvbeckwitt.videre.proxy.GatewayAuthenticationRequired;
import org.junit.Test;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

public class RenditionUnplayableTest {
    @Test public void genericDecoderFailuresAreClassifiedSeparatelyFromMissingRenditions() {
        assertTrue(BackendRetryability.isDecoderFailure(ExoPlaybackException.TYPE_RENDERER,
                PlaybackException.ERROR_CODE_DECODER_INIT_FAILED));
        assertTrue(BackendRetryability.isDecoderFailure(ExoPlaybackException.TYPE_RENDERER,
                PlaybackException.ERROR_CODE_DECODING_FAILED));
        assertFalse(BackendRetryability.isDecoderFailure(ExoPlaybackException.TYPE_SOURCE,
                PlaybackException.ERROR_CODE_DECODER_INIT_FAILED));
        assertFalse(BackendRetryability.isDecoderFailure(ExoPlaybackException.TYPE_RENDERER,
                PlaybackException.ERROR_CODE_DECODING_RESOURCES_RECLAIMED));
    }

    @Test public void unrecognizedRemoteProgressiveBytesAreNeitherAuthenticationNorAnUnsupportedLocalFile() {
        int source = ExoPlaybackException.TYPE_SOURCE;
        var unrecognized = new UnrecognizedInputFormatException("Fixture", null, java.util.List.of());
        assertTrue(BackendRetryability.isUnexpectedProgressiveMedia(source, "https", null, unrecognized));
        assertFalse(BackendRetryability.isUnexpectedProgressiveMedia(source, "file", null, unrecognized));
        assertFalse(BackendRetryability.isUnexpectedProgressiveMedia(source, "https", MimeTypes.APPLICATION_MPD, unrecognized));
        assertFalse(BackendRetryability.isUnexpectedProgressiveMedia(source, "https", null, new GatewayAuthenticationRequired()));
    }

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
