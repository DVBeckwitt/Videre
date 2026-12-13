package com.ryanheise.just_audio;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.EventChannel;
import io.flutter.plugin.common.EventChannel.EventSink;

public class BetterEventChannel implements EventSink {
    private final EventChannel channel;
    private EventSink eventSink;
    private boolean disposed;

    public BetterEventChannel(final BinaryMessenger messenger, final String id) {
        channel = new EventChannel(messenger, id);
        channel.setStreamHandler(new EventChannel.StreamHandler() {
            @Override
            public void onListen(final Object arguments, final EventSink eventSink) {
                if (disposed) throw new IllegalStateException("The audio player was disposed.");
                BetterEventChannel.this.eventSink = eventSink;
            }

            @Override
            public void onCancel(final Object arguments) {
                eventSink = null;
            }
        });
    }

    void dispose() {
        if (disposed) return;
        disposed = true;
        try {
            endOfStream();
        } finally {
            eventSink = null;
            channel.setStreamHandler(null);
        }
    }

    @Override
    public void success(Object event) {
        if (eventSink != null) eventSink.success(event);
    }

    @Override
    public void error(String errorCode, String errorMessage, Object errorDetails) {
        if (eventSink != null) eventSink.error(errorCode, errorMessage, errorDetails);
    }

    @Override
    public void endOfStream() {
        if (eventSink != null) eventSink.endOfStream();
    }
}
