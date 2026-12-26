package ir.r3r.river_player;

import androidx.media3.common.MimeTypes;
import androidx.media3.common.PlaybackException;
import androidx.media3.datasource.HttpDataSource;
import androidx.media3.exoplayer.ExoPlaybackException;
import com.github.dvbeckwitt.videre.proxy.GatewayAuthenticationRequired;
import com.github.dvbeckwitt.videre.proxy.GatewaySessionUnavailable;
import com.github.dvbeckwitt.videre.proxy.InvalidMediaRangeResponse;
import com.github.dvbeckwitt.videre.proxy.NerdVpnAccessRequired;
import com.github.dvbeckwitt.videre.proxy.NativeHttpRetryPolicy;
import com.github.dvbeckwitt.videre.proxy.LocalDownloadUnavailable;
import com.github.dvbeckwitt.videre.proxy.SelectedOriginBlocked;
import java.io.InterruptedIOException;
import java.net.SocketException;
import java.net.SocketTimeoutException;
import java.net.UnknownHostException;
import java.nio.channels.ClosedChannelException;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.util.Collections;
import java.util.IdentityHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.CancellationException;
import javax.net.ssl.SSLException;

/** Classifies backend failures without treating every source error as a retry. */
final class BackendRetryability {
    private BackendRetryability() {}

    static final class Result {
        final boolean backendRetryable;
        final boolean instanceRetryable;
        final boolean instanceRetryDisallowed;
        final boolean networkTransportFailure;

        final Integer refusalStatus;

        Result(boolean backendRetryable, boolean instanceRetryable, boolean instanceRetryDisallowed,
                boolean networkTransportFailure) {
            this(backendRetryable, instanceRetryable, instanceRetryDisallowed, networkTransportFailure, null);
        }

        Result(boolean backendRetryable, boolean instanceRetryable, boolean instanceRetryDisallowed,
                boolean networkTransportFailure, Integer refusalStatus) {
            this.refusalStatus = refusalStatus;
            this.backendRetryable = backendRetryable;
            this.instanceRetryable = instanceRetryable;
            this.instanceRetryDisallowed = instanceRetryDisallowed;
            this.networkTransportFailure = networkTransportFailure;
        }
    }

    private static final Result DISALLOWED = new Result(false, false, true, false);

    static Result classify(PlaybackException error) {
        boolean source = !(error instanceof ExoPlaybackException)
                || ((ExoPlaybackException) error).type == ExoPlaybackException.TYPE_SOURCE;
        int code = error.errorCode;
        boolean transport = source && (code == PlaybackException.ERROR_CODE_IO_UNSPECIFIED
                || code == PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED
                || code == PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT
                || code == PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS);
        boolean networkFailure = code == PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT;
        boolean networkTransportFailure = networkFailure
                || code == PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED;
        boolean invalidMediaRange = false;
        boolean localDownloadUnavailable = false;
        boolean sawHttpError = false;
        boolean backendHttpRetry = true;
        boolean instanceHttpRetry = true;
        boolean invalidContentType = false;
        Set<Throwable> seen = Collections.newSetFromMap(new IdentityHashMap<>());
        for (Throwable cause = error; cause != null && seen.add(cause); cause = cause.getCause()) {
            // Inspect the full chain before accepting an outer network wrapper.
            if (cause instanceof SelectedOriginBlocked
                    || cause instanceof GatewayAuthenticationRequired
                    || cause instanceof GatewaySessionUnavailable
                    || cause instanceof NerdVpnAccessRequired
                    || cause instanceof SSLException
                    || cause instanceof GeneralSecurityException
                    || cause instanceof CancellationException
                    || cause instanceof InterruptedException
                    || cause instanceof ClosedChannelException
                    || (cause instanceof InterruptedIOException
                        && !(cause instanceof SocketTimeoutException))) {
                return DISALLOWED;
            }
            if (cause instanceof HttpDataSource.InvalidResponseCodeException) {
                HttpDataSource.InvalidResponseCodeException response =
                        (HttpDataSource.InvalidResponseCodeException) cause;
                int status = response.responseCode;
                if (status == 401 || status == 403 || status == 407 || status == 429 || status == 451) {
                    return new Result(false, false, true, false, status);
                }
                if (NativeHttpRetryPolicy.hasCooldown(status, response.headerFields)
                        || hasAuthenticationChallenge(response.headerFields)) {
                    return DISALLOWED;
                }
                sawHttpError = true;
                boolean transientHttp = NativeHttpRetryPolicy.allowsTransientResponse(status, response.headerFields);
                backendHttpRetry &= transientHttp;
                instanceHttpRetry &= transientHttp || canTryAnotherHttpOrigin(response);
            }
            if (cause instanceof HttpDataSource.InvalidContentTypeException) invalidContentType = true;
            // OkHttp cancellation may surface as a plain IOException or closed
            // socket rather than CancellationException. Never rotate for these.
            String message = cause.getMessage();
            if ("Canceled".equalsIgnoreCase(message)
                    || "Cancelled".equalsIgnoreCase(message)
                    || "Socket closed".equalsIgnoreCase(message)
                    || "Socket is closed".equalsIgnoreCase(message)) {
                return DISALLOWED;
            }
            if (cause instanceof SocketTimeoutException
                    || cause instanceof SocketException
                    || cause instanceof UnknownHostException) {
                networkFailure = true;
                networkTransportFailure = true;
            }
            if (cause instanceof LocalDownloadUnavailable) localDownloadUnavailable = true;
            if (cause instanceof InvalidMediaRangeResponse) {
                invalidMediaRange = true;
                if (!((InvalidMediaRangeResponse) cause).allowsBackendRetry) return DISALLOWED;
                networkFailure = true;
            }
        }
        boolean backendRetryable = transport && !invalidContentType
                && (sawHttpError ? backendHttpRetry : networkFailure || localDownloadUnavailable);
        boolean instanceRetryable = !invalidContentType
                && (sawHttpError ? transport && instanceHttpRetry
                    : (transport && networkFailure) || canTryAnotherRendition(error));
        return new Result(backendRetryable, instanceRetryable, false,
                transport && networkTransportFailure && !sawHttpError
                && code != PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS
                && !invalidContentType && !invalidMediaRange && !localDownloadUnavailable);
    }

    private static boolean hasAuthenticationChallenge(Map<String, List<String>> headers) {
        for (String key : headers.keySet()) {
            if ("WWW-Authenticate".equalsIgnoreCase(key) || "Proxy-Authenticate".equalsIgnoreCase(key)) {
                return true;
            }
        }
        return false;
    }

    private static boolean canTryAnotherHttpOrigin(HttpDataSource.InvalidResponseCodeException response) {
        if (response.responseCode != 408 && response.responseCode != 500) return false;
        for (Map.Entry<String, List<String>> header : response.headerFields.entrySet()) {
            if ("Content-Type".equalsIgnoreCase(header.getKey())) {
                for (String value : header.getValue()) {
                    String type = value.split(";", 2)[0].trim();
                    if ("text/html".equalsIgnoreCase(type) || "application/xhtml+xml".equalsIgnoreCase(type)) {
                        return false;
                    }
                }
            }
        }
        String prefix = new String(response.responseBody, 0, Math.min(response.responseBody.length, 256),
                StandardCharsets.UTF_8).trim();
        return !prefix.startsWith("<");
    }

    private static boolean canTryAnotherRendition(PlaybackException error) {
        if (!(error instanceof ExoPlaybackException)) return false;
        ExoPlaybackException failure = (ExoPlaybackException) error;
        // Malformed remote data can be a sign-in page. An explicitly unsupported
        // representation or decoder format can be retried on a saved instance.
        if (failure.type == ExoPlaybackException.TYPE_SOURCE) {
            return error.errorCode == PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED
                    || error.errorCode == PlaybackException.ERROR_CODE_PARSING_MANIFEST_UNSUPPORTED;
        }
        if (failure.type != ExoPlaybackException.TYPE_RENDERER
                || failure.rendererFormat == null
                || failure.rendererFormat.drmInitData != null
                || (error.errorCode != PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED
                    && error.errorCode != PlaybackException.ERROR_CODE_DECODING_FORMAT_EXCEEDS_CAPABILITIES)) {
            return false;
        }
        String mime = failure.rendererFormat.sampleMimeType;
        return MimeTypes.isVideo(mime) || MimeTypes.isAudio(mime);
    }
}
