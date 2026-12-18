package com.ryanheise.just_audio;

import android.content.Context;
import androidx.annotation.NonNull;
import androidx.media3.common.MimeTypes;
import androidx.media3.exoplayer.mediacodec.MediaCodecUtil;
import androidx.media3.extractor.DefaultExtractorsFactory;
import androidx.media3.extractor.Extractor;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel.MethodCallHandler;
import io.flutter.plugin.common.MethodChannel.Result;
import java.util.HashMap;
import java.util.List;
import java.util.ArrayList;
import java.util.Map;

public class MainMethodCallHandler implements MethodCallHandler {

    private final Context applicationContext;
    private final BinaryMessenger messenger;

    private final Map<String, AudioPlayer> players = new HashMap<>();
    private boolean detached;
    private static boolean musicWarmupStarted;

    // Media3 caches decoder capabilities process-wide. Do the first codec
    // list query off the main thread while Music prepares its empty player.
    // This opens no codec, audio session, stream or network connection.
    private static synchronized void warmMusicDecoders() {
        if (musicWarmupStarted) return;
        musicWarmupStarted = true;
        new Thread(() -> {
            try {
                MediaCodecUtil.warmDecoderInfoCache(MimeTypes.AUDIO_OPUS, false, false);
                MediaCodecUtil.warmDecoderInfoCache(MimeTypes.AUDIO_AAC, false, false);
                // On a cold load Media3 first initializes its extractor classes
                // after opening HTTP, before it can consume even the first byte.
                // Leave actual format detection and seek policy to the source.
                for (Extractor extractor : new DefaultExtractorsFactory().createExtractors()) {
                    extractor.release();
                }
            } catch (RuntimeException | LinkageError unavailable) {
                // Optional platform extensions can be absent on a device.
                // The real source still uses normal Media3 initialization.
            }
        }, "Videre music codec lookup").start();
    }

    public MainMethodCallHandler(Context applicationContext,
            BinaryMessenger messenger) {
        this.applicationContext = applicationContext;
        this.messenger = messenger;
    }

    @Override
    public void onMethodCall(MethodCall call, @NonNull Result result) {
        if (detached) {
            result.error("plugin_detached", "The audio engine was detached.", null);
            return;
        }
        switch (call.method) {
        case "init": {
            String id = call.argument("id");
            if (players.containsKey(id)) {
                result.error("Platform player " + id + " already exists", null, null);
                break;
            }
            List<Object> rawAudioEffects = call.argument("androidAudioEffects");
            Double musicGain = call.argument("androidMusicGain");
            if (musicGain != null && !MusicGainProcessor.isValidGain(musicGain)) {
                result.error("invalid_music_gain", "Expected a music gain from 0 to 16", null);
                break;
            }
            if (Boolean.TRUE.equals(call.argument("warmMusicDecoders"))) {
                warmMusicDecoders();
            }
            try {
                final AudioPlayer player = new AudioPlayer(
                    applicationContext,
                    messenger,
                    id,
                    call.argument("audioLoadConfiguration"),
                    rawAudioEffects,
                    call.argument("androidAudioOffloadPreferences"),
                    call.argument("androidOffloadSchedulingEnabled"),
                    call.argument("useLazyPreparation"),
                    musicGain
                );
                try {
                    final Map<?, ?> musicOptions = call.argument("androidMusicPlayerOptions");
                    if (musicOptions != null) player.initializeMusicPlayer(musicOptions);
                } catch (RuntimeException error) {
                    player.dispose();
                    throw error;
                }
                players.put(id, player);
                result.success(null);
            } catch (RuntimeException error) {
                result.error("initialization_failure", error.getClass().getSimpleName(), null);
            }
            break;
        }
        case "disposePlayer": {
            String id = call.argument("id");
            AudioPlayer player = players.remove(id);
            if (player != null) {
                player.dispose();
            }
            result.success(new HashMap<String, Object>());
            break;
        }
        case "disposeAllPlayers": {
            dispose();
            result.success(new HashMap<String, Object>());
            break;
        }
        default:
            result.notImplemented();
            break;
        }
    }

    void dispose() {
        List<AudioPlayer> active = new ArrayList<>(players.values());
        players.clear();
        RuntimeException failure = null;
        for (AudioPlayer player : active) {
            try {
                player.dispose();
            } catch (RuntimeException e) {
                if (failure == null) failure = e;
            }
        }
        if (failure != null) throw failure;
    }

    void detach() {
        detached = true;
        dispose();
    }
}
