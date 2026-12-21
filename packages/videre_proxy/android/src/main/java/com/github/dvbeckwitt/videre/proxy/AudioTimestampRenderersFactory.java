package com.github.dvbeckwitt.videre.proxy;

import android.content.Context;
import android.os.Build;
import android.os.Handler;
import android.util.Log;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.decoder.DecoderInputBuffer;
import androidx.media3.exoplayer.DefaultRenderersFactory;
import androidx.media3.exoplayer.Renderer;
import androidx.media3.exoplayer.audio.AudioRendererEventListener;
import androidx.media3.exoplayer.audio.AudioSink;
import androidx.media3.exoplayer.audio.MediaCodecAudioRenderer;
import androidx.media3.exoplayer.mediacodec.MediaCodecAdapter;
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector;
import java.util.ArrayList;

/** Protects Android 16+ audio codecs from impossible presentation timestamps. */
@UnstableApi
public class AudioTimestampRenderersFactory extends DefaultRenderersFactory {
    private static final String TAG = "VidereAudioTimestamp";
    private static final int FIRST_AFFECTED_SDK = 36;
    // Keep the difference between any two admitted timestamps within a signed long.
    private static final long MAX_TIMESTAMP_US = Long.MAX_VALUE / 2;

    public AudioTimestampRenderersFactory(Context context) {
        super(context);
    }

    @Override
    protected void buildAudioRenderers(
            Context context,
            @ExtensionRendererMode int extensionRendererMode,
            MediaCodecSelector mediaCodecSelector,
            boolean enableDecoderFallback,
            AudioSink audioSink,
            Handler eventHandler,
            AudioRendererEventListener eventListener,
            ArrayList<Renderer> out) {
        if (Build.VERSION.SDK_INT < FIRST_AFFECTED_SDK) {
            super.buildAudioRenderers(context, extensionRendererMode, mediaCodecSelector,
                    enableDecoderFallback, audioSink, eventHandler, eventListener, out);
            return;
        }

        // Replace the stock renderer when Media3 adds it, before any extensions
        // are constructed, preserving extension order and sink listener setup.
        ArrayList<Renderer> audioRenderers = new ArrayList<Renderer>() {
            @Override
            public boolean add(Renderer renderer) {
                if (renderer.getClass() == MediaCodecAudioRenderer.class) {
                    renderer = new TimestampGuardedAudioRenderer(
                            context, getCodecAdapterFactory(), mediaCodecSelector,
                            enableDecoderFallback, eventHandler, eventListener, audioSink);
                }
                return super.add(renderer);
            }
        };
        super.buildAudioRenderers(context, extensionRendererMode, mediaCodecSelector,
                enableDecoderFallback, audioSink, eventHandler, eventListener, audioRenderers);
        out.addAll(audioRenderers);
    }

    static boolean shouldSkipTimestamp(int sdkInt, long timeUs, boolean endOfStream) {
        return sdkInt >= FIRST_AFFECTED_SDK
                && !endOfStream
                && (timeUs < -MAX_TIMESTAMP_US || timeUs > MAX_TIMESTAMP_US);
    }

    private static final class TimestampGuardedAudioRenderer extends MediaCodecAudioRenderer {
        TimestampGuardedAudioRenderer(
                Context context,
                MediaCodecAdapter.Factory codecAdapterFactory,
                MediaCodecSelector mediaCodecSelector,
                boolean enableDecoderFallback,
                Handler eventHandler,
                AudioRendererEventListener eventListener,
                AudioSink audioSink) {
            super(context, codecAdapterFactory, mediaCodecSelector, enableDecoderFallback,
                    eventHandler, eventListener, audioSink);
        }

        @Override
        protected boolean shouldSkipDecoderInputBuffer(DecoderInputBuffer buffer) {
            // Media3 checks this before its timestamp bookkeeping or queuing to
            // MediaCodec. Stagefright mediametrics can overflow when subtracting
            // extreme decoder timestamps even after an otherwise normal release.
            if (shouldSkipTimestamp(Build.VERSION.SDK_INT, buffer.timeUs, buffer.isEndOfStream())) {
                Log.w(TAG, "Skipping invalid audio decoder timestamp (us): " + buffer.timeUs);
                return true;
            }
            return super.shouldSkipDecoderInputBuffer(buffer);
        }
    }
}
