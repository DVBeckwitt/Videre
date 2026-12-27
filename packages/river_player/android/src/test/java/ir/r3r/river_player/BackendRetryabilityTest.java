package ir.r3r.river_player;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;

import androidx.media3.common.PlaybackException;
import androidx.media3.datasource.HttpDataSource.InvalidResponseCodeException;
import com.github.dvbeckwitt.videre.proxy.GatewayAuthenticationRequired;
import java.io.IOException;
import java.net.SocketException;
import java.net.SocketTimeoutException;
import java.net.UnknownHostException;
import java.nio.charset.StandardCharsets;
import java.util.Collections;
import java.util.List;
import java.util.Map;
import javax.net.ssl.SSLException;
import org.junit.Test;

public class BackendRetryabilityTest {
    private static PlaybackException sourceError(Throwable cause, int code) {
        // Supply a timestamp directly so the test doesn't need the Android clock.
        return new PlaybackException("fixture", cause, code, null, 0L) {};
    }

    private static BackendRetryability.Result classifyHttp(
            int status, Map<String, List<String>> headers, String body) {
        IOException response = new InvalidResponseCodeException(status, "fixture", null, headers,
                null, body.getBytes(StandardCharsets.UTF_8));
        return BackendRetryability.classify(
                sourceError(response, PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS));
    }

    @Test public void transientResponseHonorsTheDifferenceBetweenBackendAndInstance() {
        for (int status : new int[] {408, 500, 502, 503, 504}) {
            BackendRetryability.Result result = classifyHttp(status, Collections.emptyMap(), "");
            assertEquals(status >= 502, result.backendRetryable);
            assertEquals(Integer.valueOf(status), result.httpStatus);
            assertNull(result.refusalStatus);
            assertFalse(result.networkTransportFailure);
            assertTrue(result.instanceRetryable);
            assertFalse(result.instanceRetryDisallowed);
        }
    }

    @Test public void accessAndCooldownAlwaysPreventFailover() {
        for (int status : new int[] {401, 403, 407, 429, 451}) {
            BackendRetryability.Result result = classifyHttp(status, Collections.emptyMap(), "");
            assertFalse(result.backendRetryable);
            assertFalse(result.instanceRetryable);
            assertTrue(result.instanceRetryDisallowed);
            assertEquals(Integer.valueOf(status), result.refusalStatus);
            assertFalse(result.networkTransportFailure);
        }
        for (String name : new String[] {"Retry-After", "WWW-Authenticate"}) {
            BackendRetryability.Result result = classifyHttp(500,
                    Collections.singletonMap(name, Collections.singletonList("fixture")), "");
            assertFalse(result.backendRetryable);
            assertFalse(result.instanceRetryable);
            assertTrue(result.instanceRetryDisallowed);
            assertFalse(result.networkTransportFailure);
        }
        for (Throwable error : new Throwable[] {
                new GatewayAuthenticationRequired(), new SSLException("fixture"), new IOException("Canceled")}) {
            BackendRetryability.Result result = BackendRetryability.classify(
                    sourceError(error, PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED));
            assertFalse(result.backendRetryable);
            assertFalse(result.instanceRetryable);
            assertTrue(result.instanceRetryDisallowed);
            assertFalse(result.networkTransportFailure);
        }
    }

    @Test public void strictTransportClassificationExcludesHttpAndCancellation() {
        for (Throwable error : new Throwable[] {
                new SocketException("Connection reset"), new SocketTimeoutException(),
                new UnknownHostException("fixture")}) {
            BackendRetryability.Result result = BackendRetryability.classify(sourceError(
                    error, PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED));
            assertTrue(result.networkTransportFailure);
            assertNull(result.httpStatus);
        }
        BackendRetryability.Result refused = BackendRetryability.classify(sourceError(
                new SSLException("fixture"), PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED));
        assertFalse(refused.networkTransportFailure);
        BackendRetryability.Result canceled = BackendRetryability.classify(sourceError(
                new SocketException("Socket closed"), PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED));
        assertFalse(canceled.networkTransportFailure);
    }

    @Test public void uncertainFailuresDoNotProhibitTryingAnotherRepresentation() {
        BackendRetryability.Result missing = classifyHttp(404, Collections.emptyMap(), "");
        assertFalse(missing.instanceRetryable);
        assertFalse(missing.instanceRetryDisallowed);
        BackendRetryability.Result html = classifyHttp(500, Collections.emptyMap(), "<html>Sign in</html>");
        assertFalse(html.instanceRetryable);
        assertFalse(html.instanceRetryDisallowed);
        BackendRetryability.Result malformed = BackendRetryability.classify(sourceError(
                new IOException("fixture"), PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED));
        assertFalse(malformed.instanceRetryable);
        assertFalse(malformed.instanceRetryDisallowed);
    }
}
