package com.github.dvbeckwitt.videre.proxy;

import java.net.ProtocolException;

/** A player response could not supply its requested media byte range. */
public final class InvalidMediaRangeResponse extends ProtocolException {
    public final boolean allowsBackendRetry;

    InvalidMediaRangeResponse(boolean allowsBackendRetry) {
        super("The server returned an incorrect media byte range.");
        this.allowsBackendRetry = allowsBackendRetry;
    }
}
