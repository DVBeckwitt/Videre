package com.ryanheise.just_audio;

import androidx.media3.common.MimeTypes;
import androidx.media3.common.PlaybackException;
import androidx.media3.datasource.HttpDataSource;
import androidx.media3.exoplayer.ExoPlaybackException;
import androidx.media3.exoplayer.source.UnrecognizedInputFormatException;
import com.github.dvbeckwitt.videre.proxy.GatewayAuthenticationRequired;
import com.github.dvbeckwitt.videre.proxy.UnexpectedMediaDocument;
import java.io.IOException;
import java.net.SocketException;
import java.net.SocketTimeoutException;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutionException;
import org.junit.Test;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

public class RenditionUnplayableTest {
    private static PlaybackException sourceError(Throwable cause, int code) {
        return new PlaybackException("fixture", cause, code, null, 0L) {};
    }

    @Test public void gatewayResponsesWithAuthenticationChallengesCannotRetry() {
        for (int status : new int[]{502, 503, 504}) {
            for (String header : List.of("WWW-Authenticate", "proxy-authenticate", "Retry-After", "Content-Type")) {
                PlaybackException error = sourceError(new HttpDataSource.InvalidResponseCodeException(
                        status, "fixture", null, Map.of(header, List.of("")), null, new byte[0]),
                        PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS);
                assertEquals(header, header.equals("Content-Type"), BackendRetryability.isRetryable(error));
            }
        }
    }

    @Test public void networkHandoffEvidenceExcludesHttpResponsesAndAuthentication() {
        assertTrue(BackendRetryability.isNetworkTransportFailure(sourceError(
                new SocketException("Network is unreachable"),
                PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED)));
        assertTrue(BackendRetryability.isNetworkTransportFailure(sourceError(
                new SocketTimeoutException("Read timed out"),
                PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT)));
        assertFalse(BackendRetryability.isNetworkTransportFailure(sourceError(
                new HttpDataSource.InvalidResponseCodeException(503, "fixture", null,
                        Map.of(), null, new byte[0]),
                PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS)));
        assertFalse(BackendRetryability.isNetworkTransportFailure(sourceError(
                new GatewayAuthenticationRequired(),
                PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED)));
    }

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

    @Test public void nativeMediaDocumentFailureSurvivesTransportAndMedia3Wrappers() {
        int source = ExoPlaybackException.TYPE_SOURCE;
        var document = new UnexpectedMediaDocument();
        var wrapped = new ExecutionException(new IOException(document));
        var media3 = new HttpDataSource.HttpDataSourceException(new IOException(wrapped), null,
                PlaybackException.ERROR_CODE_IO_UNSPECIFIED, HttpDataSource.HttpDataSourceException.TYPE_OPEN);
        assertTrue(BackendRetryability.isUnexpectedProgressiveMedia(source, "https", null, media3));
        var authentication = new GatewayAuthenticationRequired();
        authentication.initCause(document);
        assertFalse(BackendRetryability.isUnexpectedProgressiveMedia(source, "https", null,
                new IOException(authentication)));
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
