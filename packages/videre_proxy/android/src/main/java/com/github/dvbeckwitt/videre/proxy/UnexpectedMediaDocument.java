package com.github.dvbeckwitt.videre.proxy;

import java.io.IOException;

/** A successful scoped media request returned an HTML document. */
public final class UnexpectedMediaDocument extends IOException {
    UnexpectedMediaDocument() {
        super("The media connection returned an HTML document.");
    }
}
