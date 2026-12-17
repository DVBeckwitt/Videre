package com.ryanheise.just_audio;

import com.github.dvbeckwitt.videre.proxy.NativeHttpRetryPolicy;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.Map;
import org.junit.Test;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

public class MediaAccessRefusalTest {
    private static boolean refusal(Map<String, List<String>> headers, String body) {
        return BackendRetryability.isPlainMediaRefusal(headers, body.getBytes(StandardCharsets.UTF_8));
    }

    @Test public void ordinaryMediaRefusalIsNotABackendRetry() {
        assertTrue(refusal(Map.of(), ""));
        assertTrue(refusal(Map.of("content-type", List.of("text/plain; charset=UTF-8")), "Forbidden\n"));
        assertTrue(refusal(Map.of("Content-Type", List.of("audio/webm")), "403 Forbidden"));
        assertFalse(NativeHttpRetryPolicy.allowsTransientResponse(403, Map.of()));
    }

    @Test public void onlyTheStockForbiddenPageQualifiesAsHtml() {
        var headers = Map.of("Content-Type", List.of("text/html"));
        String nginx = "<html>\r\n<head><title>403 Forbidden</title></head>\r\n<body>\r\n"
                + "<center><h1>403 Forbidden</h1></center>\r\n<hr><center>nginx</center>\r\n"
                + "</body>\r\n</html>\r\n";
        assertTrue(refusal(headers, nginx));
        assertFalse(refusal(headers, nginx.replace("<hr>", "<form>Sign in</form>")));
        assertFalse(refusal(headers, ""));
        assertFalse(refusal(Map.of(), nginx));
    }

    @Test public void authenticationAndCooldownsAreNeverPlainRefusals() {
        for (String header : List.of("Retry-After", "retry-after", "www-authenticate",
                "Proxy-Authenticate", "Set-Cookie", "Location")) {
            assertFalse(refusal(Map.of(header, List.of("")), "Forbidden"));
        }
        assertFalse(refusal(Map.of("Content-Type", List.of("application/json")), ""));
        assertFalse(refusal(Map.of("Content-Type", List.of("text/plain", "text/html")), "Forbidden"));
        assertFalse(refusal(Map.of(), "Endpoint disabled"));
        assertFalse(refusal(Map.of(), "Sign in to continue"));
        assertFalse(refusal(Map.of(), "{\"error\":\"access_denied\"}"));
    }
}
