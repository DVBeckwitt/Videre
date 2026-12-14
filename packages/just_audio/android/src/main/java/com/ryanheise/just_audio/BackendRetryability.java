package com.ryanheise.just_audio;

import androidx.media3.common.MediaItem;
import androidx.media3.common.MimeTypes;
import androidx.media3.common.PlaybackException;
import androidx.media3.datasource.HttpDataSource;
import androidx.media3.exoplayer.ExoPlaybackException;
import androidx.media3.exoplayer.source.UnrecognizedInputFormatException;
import com.github.dvbeckwitt.videre.proxy.GatewayAuthenticationRequired;
import com.github.dvbeckwitt.videre.proxy.GatewaySessionUnavailable;
import com.github.dvbeckwitt.videre.proxy.InvalidMediaRangeResponse;
import com.github.dvbeckwitt.videre.proxy.NerdVpnAccessRequired;
import com.github.dvbeckwitt.videre.proxy.NativeHttpRetryPolicy;
import com.github.dvbeckwitt.videre.proxy.LocalDownloadUnavailable;
import com.github.dvbeckwitt.videre.proxy.SelectedOriginBlocked;
import com.github.dvbeckwitt.videre.proxy.UnexpectedMediaDocument;
import java.io.InterruptedIOException;
import java.net.SocketException;
import java.net.SocketTimeoutException;
import java.net.UnknownHostException;
import java.nio.channels.ClosedChannelException;
import java.security.GeneralSecurityException;
import java.util.Collections;
import java.util.IdentityHashMap;
import java.util.Set;
import java.util.concurrent.CancellationException;
import javax.net.ssl.SSLException;

/** Classifies backend failures without treating every source error as a retry. */
final class BackendRetryability {
    private BackendRetryability() {}

    static String mediaFailure(PlaybackException error, MediaItem item) {
        if (!(error instanceof ExoPlaybackException)) return null;
        final int type = ((ExoPlaybackException) error).type;
        if (isDecoderFailure(type, error.errorCode)) return "decoder";
        final MediaItem.LocalConfiguration source = item == null ? null : item.localConfiguration;
        if (source == null) return null;
        return isUnexpectedProgressiveMedia(type, source.uri.getScheme(), source.mimeType,
                error.getCause()) ? "invalidProgressiveMedia" : null;
    }

    static boolean isDecoderFailure(int type, int code) {
        return type == ExoPlaybackException.TYPE_RENDERER &&
                code >= PlaybackException.ERROR_CODE_DECODER_INIT_FAILED &&
                code <= PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED;
    }

    static boolean isUnexpectedProgressiveMedia(int type, String scheme, String mimeType, Throwable cause) {
        if (type != ExoPlaybackException.TYPE_SOURCE || mimeType != null ||
                !("https".equalsIgnoreCase(scheme) || "http".equalsIgnoreCase(scheme))) return false;
        // Media3, its cache and the scoped transport can each wrap the failure.
        boolean unexpected = false;
        for (int depth = 0; cause != null && depth < 16; depth++, cause = cause.getCause()) {
            if (cause instanceof GatewayAuthenticationRequired ||
                    cause instanceof GatewaySessionUnavailable ||
                    cause instanceof NerdVpnAccessRequired ||
                    cause instanceof SelectedOriginBlocked ||
                    cause instanceof LocalDownloadUnavailable ||
                    cause instanceof HttpDataSource.InvalidResponseCodeException ||
                    cause instanceof SocketException || cause instanceof UnknownHostException ||
                    cause instanceof SSLException || cause instanceof GeneralSecurityException ||
                    cause instanceof CancellationException || cause instanceof InterruptedException ||
                    cause instanceof InterruptedIOException || cause instanceof ClosedChannelException) {
                return false;
            }
            unexpected |= cause instanceof UnexpectedMediaDocument ||
                    cause instanceof HttpDataSource.InvalidContentTypeException ||
                    cause instanceof UnrecognizedInputFormatException;
        }
        return cause == null && unexpected;
    }

    static boolean isRenditionUnplayable(PlaybackException error, MediaItem item) {
        if (!(error instanceof ExoPlaybackException) || item == null || item.localConfiguration == null) return false;
        final ExoPlaybackException failure = (ExoPlaybackException) error;
        final MediaItem.LocalConfiguration source = item.localConfiguration;
        return isRenditionUnplayable(failure.type, failure.errorCode,
                failure.rendererFormat == null || failure.rendererFormat.drmInitData != null
                        ? null : failure.rendererFormat.sampleMimeType,
                source.uri.getScheme(), source.mimeType);
    }

    static boolean isRenditionUnplayable(int type, int code, String rendererMime, String scheme, String sourceMime) {
        if (type == ExoPlaybackException.TYPE_RENDERER && MimeTypes.isAudio(rendererMime)) {
            return code == PlaybackException.ERROR_CODE_DECODING_FORMAT_EXCEEDS_CAPABILITIES
                    || code == PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED;
        }
        // A remote parse failure may be a login page. Adaptive manifests can
        // also reference remote children, even when the manifest is a local file.
        return type == ExoPlaybackException.TYPE_SOURCE && sourceMime == null
                && ("file".equalsIgnoreCase(scheme) || "content".equalsIgnoreCase(scheme))
                && (code == PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED
                    || code == PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED);
    }

    static boolean isMissingUpload(PlaybackException error, MediaItem item) {
        if (!(error instanceof ExoPlaybackException)
                || ((ExoPlaybackException) error).type != ExoPlaybackException.TYPE_SOURCE
                || error.errorCode != PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS
                || !(error.getCause() instanceof HttpDataSource.InvalidResponseCodeException)) {
            return false;
        }
        final HttpDataSource.InvalidResponseCodeException response =
                (HttpDataSource.InvalidResponseCodeException) error.getCause();
        // Only the opened progressive upload counts. A missing manifest child,
        // a stale source, and an account or gateway refusal cannot identify it.
        final MediaItem.LocalConfiguration source = item == null ? null : item.localConfiguration;
        return source != null && source.mimeType == null
                && NativeHttpRetryPolicy.isMissingProgressiveUpload(source.uri, response);
    }

    static boolean isRetryable(PlaybackException error) {
        if (error instanceof ExoPlaybackException
                && ((ExoPlaybackException) error).type != ExoPlaybackException.TYPE_SOURCE) {
            return false;
        }
        switch (error.errorCode) {
            case PlaybackException.ERROR_CODE_IO_UNSPECIFIED:
            case PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED:
            case PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT:
            case PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS:
                break;
            default:
                return false;
        }

        Integer status = null;
        boolean networkFailure = false;
        boolean localDownloadUnavailable = false;
        Set<Throwable> seen = Collections.newSetFromMap(new IdentityHashMap<>());
        for (Throwable cause = error; cause != null && seen.add(cause); cause = cause.getCause()) {
            // Inspect the full chain before accepting an outer network wrapper.
            if (cause instanceof SelectedOriginBlocked
                    || cause instanceof NerdVpnAccessRequired
                    || cause instanceof SSLException
                    || cause instanceof GeneralSecurityException
                    || cause instanceof CancellationException
                    || cause instanceof InterruptedException
                    || cause instanceof ClosedChannelException
                    || (cause instanceof InterruptedIOException
                        && !(cause instanceof SocketTimeoutException))) {
                return false;
            }
            if (cause instanceof HttpDataSource.InvalidResponseCodeException) {
                HttpDataSource.InvalidResponseCodeException response =
                        (HttpDataSource.InvalidResponseCodeException) cause;
                int code = response.responseCode;
                if (!NativeHttpRetryPolicy.allowsTransientResponse(code, response.headerFields)) return false;
                status = code;
            }
            // OkHttp cancellation may surface as a plain IOException or closed
            // socket rather than CancellationException. Never rotate for these.
            String message = cause.getMessage();
            if ("Canceled".equalsIgnoreCase(message)
                    || "Cancelled".equalsIgnoreCase(message)
                    || "Socket closed".equalsIgnoreCase(message)
                    || "Socket is closed".equalsIgnoreCase(message)) {
                return false;
            }
            if (cause instanceof SocketTimeoutException
                    || cause instanceof SocketException
                    || cause instanceof UnknownHostException) {
                networkFailure = true;
            }
            if (cause instanceof LocalDownloadUnavailable) localDownloadUnavailable = true;
            if (cause instanceof InvalidMediaRangeResponse) {
                if (!((InvalidMediaRangeResponse) cause).allowsBackendRetry) return false;
                networkFailure = true;
            }
        }
        return status != null
                || networkFailure
                || localDownloadUnavailable
                || error.errorCode == PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT;
    }
}
