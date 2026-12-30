package com.ryanheise.just_audio;

import android.content.Context;
import android.media.audiofx.AudioEffect;
import android.media.audiofx.Equalizer;
import android.media.audiofx.LoudnessEnhancer;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import androidx.media3.common.C;
import androidx.media3.common.audio.AudioProcessor;
import androidx.media3.container.Mp4TimestampData;
import androidx.media3.exoplayer.DefaultLivePlaybackSpeedControl;
import androidx.media3.exoplayer.DefaultLoadControl;
import androidx.media3.exoplayer.ExoPlaybackException;
import androidx.media3.exoplayer.LivePlaybackSpeedControl;
import androidx.media3.exoplayer.LoadControl;
import androidx.media3.common.MediaItem;
import androidx.media3.common.PlaybackException;
import androidx.media3.common.PlaybackParameters;
import androidx.media3.common.Player;
import androidx.media3.common.Player.PositionInfo;
import androidx.media3.exoplayer.ExoPlayer;
import androidx.media3.common.Timeline;
import androidx.media3.common.Tracks;
import androidx.media3.common.TrackSelectionParameters;
import androidx.media3.common.TrackSelectionParameters.AudioOffloadPreferences;
import androidx.media3.common.AudioAttributes;
import androidx.media3.exoplayer.NoSampleRenderer;
import androidx.media3.exoplayer.Renderer;
import androidx.media3.exoplayer.RenderersFactory;
import androidx.media3.exoplayer.audio.AudioCapabilities;
import androidx.media3.exoplayer.audio.AudioSink;
import androidx.media3.exoplayer.audio.DefaultAudioOffloadSupportProvider;
import androidx.media3.exoplayer.audio.DefaultAudioSink;
import androidx.media3.extractor.DefaultExtractorsFactory;
import androidx.media3.common.Metadata;
import androidx.media3.exoplayer.metadata.MetadataOutput;
import androidx.media3.extractor.metadata.id3.CommentFrame;
import androidx.media3.extractor.metadata.icy.IcyHeaders;
import androidx.media3.extractor.metadata.icy.IcyInfo;
import androidx.media3.exoplayer.source.ClippingMediaSource; // Deprecated
// For some reason, this import triggers the [deprecation] warning, despite the
// warnings being suppressed at each use.
// import androidx.media3.exoplayer.source.ConcatenatingMediaSource; // Deprecated
import androidx.media3.exoplayer.source.MediaSource; // Deprecated
import androidx.media3.exoplayer.source.ProgressiveMediaSource; // Deprecated
import androidx.media3.exoplayer.source.ShuffleOrder;
import androidx.media3.exoplayer.source.ShuffleOrder.DefaultShuffleOrder;
import androidx.media3.exoplayer.source.SilenceMediaSource; // Deprecated
import androidx.media3.common.TrackGroup;
import androidx.media3.exoplayer.dash.DashMediaSource; // Deprecated
import androidx.media3.exoplayer.dash.DefaultDashChunkSource;
import androidx.media3.exoplayer.dash.manifest.DashManifest;
import androidx.media3.exoplayer.dash.manifest.DashManifestParser;
import androidx.media3.exoplayer.hls.HlsMediaSource; // Deprecated
import androidx.media3.exoplayer.hls.HlsDataSourceFactory;
import androidx.media3.exoplayer.trackselection.TrackSelectionArray;
import androidx.media3.exoplayer.upstream.LoadErrorHandlingPolicy.LoadErrorInfo;
import androidx.media3.datasource.DataSource;
import androidx.media3.datasource.DataSpec;
import androidx.media3.datasource.HttpDataSource.InvalidResponseCodeException;
import androidx.media3.datasource.TransferListener;
import com.github.dvbeckwitt.videre.proxy.AudioTimestampRenderersFactory;
import com.github.dvbeckwitt.videre.proxy.MediaOriginFailure;
import com.github.dvbeckwitt.videre.proxy.NadekoMediaRefusal;
import com.github.dvbeckwitt.videre.proxy.NativeHttpRetryPolicy;
import com.github.dvbeckwitt.videre.proxy.NerdVpnMediaLoadErrorPolicy;
import com.github.dvbeckwitt.videre.proxy.ProxyDataSource;
import com.github.dvbeckwitt.videre.proxy.PlaybackMediaCache;
import com.github.dvbeckwitt.videre.proxy.PlaybackCacheRequest;
import androidx.media3.common.MimeTypes;
import androidx.media3.common.util.Util;
import io.flutter.Log;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.EventChannel;
import io.flutter.plugin.common.EventChannel.EventSink;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.MethodChannel.MethodCallHandler;
import io.flutter.plugin.common.MethodChannel.Result;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.Iterator;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.SynchronousQueue;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;

public class AudioPlayer implements MethodCallHandler, Player.Listener, MetadataOutput {
    public static final int ERROR_ABORT = 10000000;

    static final String TAG = "AudioPlayer";

    private static Random random = new Random();

    private final Context context;
    private final MethodChannel methodChannel;
    private final BetterEventChannel eventChannel;
    private final BetterEventChannel dataEventChannel;

    private ProcessingState processingState;
    private long updatePosition;
    private long updateTime;
    private long bufferedPosition;
    private volatile long sourceRevision;
    private Long videreLoadRevision;
    private int automaticTransitionIndex = -1;
    private static final ThreadPoolExecutor albumSnapshotWorker = new ThreadPoolExecutor(
            0, 1, 15, TimeUnit.SECONDS, new SynchronousQueue<>(),
            work -> new Thread(work, "Videre album cache read"));
    private AlbumSnapshot preparedAlbumSnapshot;

    private static final class AlbumSnapshot {
        final String uri;
        final Object cache;
        final DataSource.Factory factory;

        AlbumSnapshot(String uri, Object cache, DataSource.Factory factory) {
            this.uri = uri;
            this.cache = cache;
            this.factory = factory;
        }
    }
    private NetworkOpening opening;
    private Long seekPos;
    private Result prepareResult;
    private Result playResult;
    private Result seekResult;
    private Map<String, MediaSource> mediaSources = new HashMap<String, MediaSource>();
    private final Map<String, ProgressiveSource> progressiveSources = new HashMap<>();
    private IcyInfo icyInfo;
    private IcyHeaders icyHeaders;
    private AudioAttributes pendingAudioAttributes;
    private LoadControl loadControl;
    private boolean offloadSchedulingEnabled;
    private AudioOffloadPreferences audioOffloadPreferences;
    private final MusicGainProcessor musicGainProcessor;
    private boolean musicOffloadPreferred;
    private static final AudioOffloadPreferences MUSIC_OFFLOAD_PREFERENCES =
            new AudioOffloadPreferences.Builder()
                    .setAudioOffloadMode(AudioOffloadPreferences.AUDIO_OFFLOAD_MODE_ENABLED)
                    .setIsGaplessSupportRequired(true)
                    .setIsSpeedChangeSupportRequired(true)
                    .build();
    private boolean useLazyPreparation;
    private LivePlaybackSpeedControl livePlaybackSpeedControl;
    private List<Object> rawAudioEffects;
    private List<AudioEffect> audioEffects = new ArrayList<AudioEffect>();
    private Map<String, AudioEffect> audioEffectsMap = new HashMap<String, AudioEffect>();
    private int lastPlaylistLength = 0;
    private Map<String, Object> pendingPlaybackEvent;

    private ExoPlayer player;
    private boolean disposed;
    private Integer audioSessionId;
    private Integer errorCode;
    private String errorMessage;
    private Integer currentIndex;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private final Runnable bufferWatcher = new Runnable() {
        @Override
        public void run() {
            if (player == null) {
                return;
            }

            long newBufferedPosition = player.getBufferedPosition();
            if (newBufferedPosition != bufferedPosition) {
                // This method updates bufferedPosition.
                broadcastImmediatePlaybackEvent();
            }
            switch (player.getPlaybackState()) {
            case Player.STATE_BUFFERING:
                handler.postDelayed(this, 200);
                break;
            case Player.STATE_READY:
                if (player.getPlayWhenReady()) {
                    handler.postDelayed(this, 500);
                } else {
                    handler.postDelayed(this, 1000);
                }
                break;
            default:
                // Stop watching buffer
            }
        }
    };

    public AudioPlayer(
        final Context applicationContext,
        final BinaryMessenger messenger,
        final String id,
        Map<?, ?> audioLoadConfiguration,
        List<Object> rawAudioEffects,
        Map<?, ?> audioOffloadPreferences,
        Boolean offloadSchedulingEnabled,
        boolean useLazyPreparation,
        Double musicGain
    ) {
        this.context = applicationContext;
        this.rawAudioEffects = rawAudioEffects;
        this.offloadSchedulingEnabled = offloadSchedulingEnabled != null ? offloadSchedulingEnabled : false;
        this.useLazyPreparation = useLazyPreparation;
        this.musicGainProcessor = musicGain == null ? null : new MusicGainProcessor(musicGain);

        if (musicGainProcessor != null) {
            this.audioOffloadPreferences = new AudioOffloadPreferences.Builder()
                .setAudioOffloadMode(AudioOffloadPreferences.AUDIO_OFFLOAD_MODE_DISABLED)
                .build();
        } else if (audioOffloadPreferences != null) {
            this.audioOffloadPreferences = new AudioOffloadPreferences.Builder()
                .setIsGaplessSupportRequired((Boolean)audioOffloadPreferences.get("isGaplessSupportRequired"))
                .setIsSpeedChangeSupportRequired((Boolean)audioOffloadPreferences.get("isSpeedChangeSupportRequired"))
                .setAudioOffloadMode((Integer)audioOffloadPreferences.get("audioOffloadMode"))
                .build();
        } else {
            final int offloadMode = this.offloadSchedulingEnabled
                ? AudioOffloadPreferences.AUDIO_OFFLOAD_MODE_ENABLED
                : AudioOffloadPreferences.AUDIO_OFFLOAD_MODE_DISABLED;
            this.audioOffloadPreferences = new AudioOffloadPreferences.Builder()
                .setIsGaplessSupportRequired(!this.offloadSchedulingEnabled)
                .setIsSpeedChangeSupportRequired(!this.offloadSchedulingEnabled)
                .setAudioOffloadMode(offloadMode)
                .build();
        }

        processingState = ProcessingState.idle;
        if (audioLoadConfiguration != null) {
            Map<?, ?> loadControlMap = (Map<?, ?>)audioLoadConfiguration.get("androidLoadControl");
            if (loadControlMap != null) {
                DefaultLoadControl.Builder builder = new DefaultLoadControl.Builder()
                    .setBufferDurationsMs(
                        (int)((getLong(loadControlMap.get("minBufferDuration")))/1000),
                        (int)((getLong(loadControlMap.get("maxBufferDuration")))/1000),
                        (int)((getLong(loadControlMap.get("bufferForPlaybackDuration")))/1000),
                        (int)((getLong(loadControlMap.get("bufferForPlaybackAfterRebufferDuration")))/1000)
                    )
                    .setPrioritizeTimeOverSizeThresholds((Boolean)loadControlMap.get("prioritizeTimeOverSizeThresholds"))
                    .setBackBuffer((int)((getLong(loadControlMap.get("backBufferDuration")))/1000), false);
                if (loadControlMap.get("targetBufferBytes") != null) {
                    builder.setTargetBufferBytes((Integer)loadControlMap.get("targetBufferBytes"));
                }
                loadControl = builder.build();
            }
            Map<?, ?> livePlaybackSpeedControlMap = (Map<?, ?>)audioLoadConfiguration.get("androidLivePlaybackSpeedControl");
            if (livePlaybackSpeedControlMap != null) {
                DefaultLivePlaybackSpeedControl.Builder builder = new DefaultLivePlaybackSpeedControl.Builder()
                    .setFallbackMinPlaybackSpeed((float)((double)((Double)livePlaybackSpeedControlMap.get("fallbackMinPlaybackSpeed"))))
                    .setFallbackMaxPlaybackSpeed((float)((double)((Double)livePlaybackSpeedControlMap.get("fallbackMaxPlaybackSpeed"))))
                    .setMinUpdateIntervalMs(((getLong(livePlaybackSpeedControlMap.get("minUpdateInterval")))/1000))
                    .setProportionalControlFactor((float)((double)((Double)livePlaybackSpeedControlMap.get("proportionalControlFactor"))))
                    .setMaxLiveOffsetErrorMsForUnitSpeed(((getLong(livePlaybackSpeedControlMap.get("maxLiveOffsetErrorForUnitSpeed")))/1000))
                    .setTargetLiveOffsetIncrementOnRebufferMs(((getLong(livePlaybackSpeedControlMap.get("targetLiveOffsetIncrementOnRebuffer")))/1000))
                    .setMinPossibleLiveOffsetSmoothingFactor((float)((double)((Double)livePlaybackSpeedControlMap.get("minPossibleLiveOffsetSmoothingFactor"))));
                livePlaybackSpeedControl = builder.build();
            }
        }
        // Configuration can fail. Publish the player only after it is usable.
        methodChannel = new MethodChannel(messenger, "com.ryanheise.just_audio.methods." + id);
        eventChannel = new BetterEventChannel(messenger, "com.ryanheise.just_audio.events." + id);
        dataEventChannel = new BetterEventChannel(messenger, "com.ryanheise.just_audio.data." + id);
        methodChannel.setMethodCallHandler(this);
    }

    private void startWatchingBuffer() {
        handler.removeCallbacks(bufferWatcher);
        handler.post(bufferWatcher);
    }

    private void setAudioSessionId(int audioSessionId) {
        if (audioSessionId == C.AUDIO_SESSION_ID_UNSET) {
            this.audioSessionId = null;
        } else {
            this.audioSessionId = audioSessionId;
        }
        clearAudioEffects();
        if (this.audioSessionId != null) {
            for (Object rawAudioEffect : rawAudioEffects) {
                Map<?, ?> json = (Map<?, ?>)rawAudioEffect;
                AudioEffect audioEffect = decodeAudioEffect(rawAudioEffect, this.audioSessionId);
                if ((Boolean)json.get("enabled")) {
                    audioEffect.setEnabled(true);
                }
                audioEffects.add(audioEffect);
                audioEffectsMap.put((String)json.get("type"), audioEffect);
            }
        }
        enqueuePlaybackEvent();
    }

    @Override
    public void onAudioSessionIdChanged(int audioSessionId) {
        setAudioSessionId(audioSessionId);
        broadcastPendingPlaybackEvent();
    }

    @Override
    public void onMetadata(Metadata metadata) {
        for (int i = 0; i < metadata.length(); i++) {
            final Metadata.Entry entry = metadata.get(i);
            if (entry instanceof IcyInfo) {
                icyInfo = (IcyInfo) entry;
                broadcastImmediatePlaybackEvent();
            }
        }
    }

    @Override
    public void onTracksChanged(Tracks tracks) {
        for (int i = 0; i < tracks.getGroups().size(); i++) {
            TrackGroup trackGroup = tracks.getGroups().get(i).getMediaTrackGroup();

            for (int j = 0; j < trackGroup.length; j++) {
                Metadata metadata = trackGroup.getFormat(j).metadata;

                if (metadata != null) {
                    for (int k = 0; k < metadata.length(); k++) {
                        final Metadata.Entry entry = metadata.get(k);
                        if (entry instanceof IcyHeaders) {
                            icyHeaders = (IcyHeaders) entry;
                            broadcastImmediatePlaybackEvent();
                        }
                    }
                }
            }
        }
    }

    private static final class MusicCacheTag {
        final String sourceId;
        final Runnable confirmation;
        final boolean pausedPreload;

        MusicCacheTag(String sourceId, Runnable confirmation, boolean pausedPreload) {
            this.sourceId = sourceId;
            this.confirmation = confirmation;
            this.pausedPreload = pausedPreload;
        }
    }

    @Override
    public void onEvents(Player player, Player.Events events) {
        if (!(events.contains(Player.EVENT_PLAYBACK_STATE_CHANGED)
                || events.contains(Player.EVENT_TRACKS_CHANGED)
                || events.contains(Player.EVENT_PLAY_WHEN_READY_CHANGED))
                || player.getPlaybackState() != Player.STATE_READY) return;
        final MediaItem item = player.getCurrentMediaItem();
        final MediaItem.LocalConfiguration local = item == null ? null : item.localConfiguration;
        if (local == null || !(local.tag instanceof MusicCacheTag)) return;
        final MusicCacheTag music = (MusicCacheTag) local.tag;
        if (music.pausedPreload && !player.getPlayWhenReady()) return;
        final Tracks tracks = player.getCurrentTracks();
        if (tracks.isTypeSelected(C.TRACK_TYPE_AUDIO) && !tracks.isTypeSelected(C.TRACK_TYPE_VIDEO)) {
            music.confirmation.run();
        }
    }

    private boolean updatePositionIfChanged() {
        if (player == null) return false;
        if (!player.getPlayWhenReady() || processingState != ProcessingState.ready) {
            if (getCurrentPosition() == updatePosition) return false;
        }
        updatePosition = getCurrentPosition();
        updateTime = System.currentTimeMillis();
        return true;
    }

    private void updatePosition() {
        updatePosition = getCurrentPosition();
        updateTime = System.currentTimeMillis();
    }

    @Override
    public void onPositionDiscontinuity(PositionInfo oldPosition, PositionInfo newPosition, int reason) {
        updatePosition();
        switch (reason) {
        case Player.DISCONTINUITY_REASON_AUTO_TRANSITION:
            automaticTransitionIndex = newPosition.mediaItemIndex;
            updateCurrentIndex();
            break;
        case Player.DISCONTINUITY_REASON_SEEK:
            automaticTransitionIndex = -1;
            updateCurrentIndex();
            break;
        }
        broadcastImmediatePlaybackEvent();
    }

    @Override
    public void onTimelineChanged(Timeline timeline, int reason) {
        if (updateCurrentIndex()) {
            broadcastImmediatePlaybackEvent();
        }
        if (player.getPlaybackState() == Player.STATE_ENDED) {
            try {
                if (player.getPlayWhenReady()) {
                    if (lastPlaylistLength == 0 && player.getMediaItemCount() > 0) {
                        player.seekTo(0, 0L);
                    } else if (player.hasNextMediaItem()) {
                        player.seekToNextMediaItem();
                    }
                } else {
                    if (player.getCurrentMediaItemIndex() < player.getMediaItemCount()) {
                        player.seekTo(player.getCurrentMediaItemIndex(), 0L);
                    }
                }
            } catch (Exception e) {
                Log.e(TAG, "Timeline seek failed: " + e.getClass().getSimpleName());
            }
        }
        lastPlaylistLength = player.getMediaItemCount();
    }

    private boolean updateCurrentIndex() {
        Integer newIndex = player.getCurrentMediaItemIndex();
        // newIndex is never null.
        // currentIndex is sometimes null.
        if (!newIndex.equals(currentIndex)) {
            currentIndex = newIndex;
            return true;
        }
        return false;
    }

    @Override
    public void onPlaybackStateChanged(int playbackState) {
        switch (playbackState) {
        case Player.STATE_READY:
            // Media3 may have adjusted the seek. Publish the settled position
            // even while paused, before completing the pending seek reply.
            if (seekPos != null || player.getPlayWhenReady()) {
                seekPos = null;
                updatePosition();
            }
            processingState = ProcessingState.ready;
            errorCode = null;
            errorMessage = null;
            broadcastImmediatePlaybackEvent();
            if (prepareResult != null) {
                Map<String, Object> response = new HashMap<>();
                response.put("duration", getDuration() == C.TIME_UNSET ? null : (1000 * getDuration()));
                prepareResult.success(response);
                prepareResult = null;
                if (pendingAudioAttributes != null) {
                    player.setAudioAttributes(pendingAudioAttributes, false);
                    pendingAudioAttributes = null;
                }
            }
            completeSeek();
            break;
        case Player.STATE_BUFFERING:
            updatePositionIfChanged();
            if (processingState != ProcessingState.buffering && processingState != ProcessingState.loading) {
                processingState = ProcessingState.buffering;
                errorCode = null;
                errorMessage = null;
                broadcastImmediatePlaybackEvent();
            }
            startWatchingBuffer();
            break;
        case Player.STATE_ENDED:
            // The decoder can clamp a seek beyond the end of the item.
            seekPos = null;
            if (processingState != ProcessingState.completed) {
                updatePosition();
                processingState = ProcessingState.completed;
                errorCode = null;
                errorMessage = null;
                broadcastImmediatePlaybackEvent();
            }
            if (prepareResult != null) {
                Map<String, Object> response = new HashMap<>();
                response.put("duration", getDuration() == C.TIME_UNSET ? null : (1000 * getDuration()));
                prepareResult.success(response);
                prepareResult = null;
                if (pendingAudioAttributes != null) {
                    player.setAudioAttributes(pendingAudioAttributes, false);
                    pendingAudioAttributes = null;
                }
            }
            if (playResult != null) {
                playResult.success(new HashMap<String, Object>());
                playResult = null;
            }
            completeSeek();
            break;
        }
    }

    @Override
    public void onPlayerError(PlaybackException error) {
        // Dart deactivates the failed decoder on the idle event. Capture its
        // final playhead now so recovery resumes where playback stopped.
        final Result failedSeek = takeSeekResult();
        updatePosition();
        // The typed callback below feeds the opt-in diagnostics in Dart.
        // Native exception messages can contain the entire signed media URI.
        final int code = error instanceof ExoPlaybackException
                ? ((ExoPlaybackException) error).type : error.errorCode;
        final Long retryAfterMillis = NativeHttpRetryPolicy.retryAfterMillis(error);
        final MediaItem item = player.getCurrentMediaItem();
        final Map<String, Object> details = mapOf(
                "index", currentIndex,
                "mediaOriginBlocked", MediaOriginFailure.isBlocked(error),
                "nadekoMediaRefused", NadekoMediaRefusal.isPresent(error),
                "mediaAccessRefused", BackendRetryability.isMediaAccessRefused(error, item),
                "manifestHttpStatus", BackendRetryability.manifestHttpStatus(error, item),
                "retryAfterMillis", retryAfterMillis,
                "hasInstanceCooldown", retryAfterMillis != null,
                "androidMediaFailure", BackendRetryability.mediaFailure(error, item),
                "renditionUnplayable", BackendRetryability.isRenditionUnplayable(error, item),
                "uploadUnavailable", BackendRetryability.isMissingUpload(error, item),
                "backendRetryable", BackendRetryability.isRetryable(error),
                "networkTransportFailure", BackendRetryability.isNetworkTransportFailure(error));
        sendError(code, error.getMessage(), details);
        if (failedSeek != null) failedSeek.error(String.valueOf(code), error.getMessage(), details);
    }

    private Result takeSeekResult() {
        final Result result = seekResult;
        seekPos = null;
        seekResult = null;
        return result;
    }

    private void completeSeek() {
        final Result result = takeSeekResult();
        if (result != null) result.success(Collections.emptyMap());
    }

    @Override
    public void onMethodCall(final MethodCall call, final Result result) {
        // The messenger can queue a call with the old handler before removal.
        if (disposed) {
            result.error("player_disposed", "The audio player was disposed.", null);
            return;
        }
        // Optional sound controls must never initialise a decoder, and failures
        // must stay on their own method result rather than the playback stream.
        if (Boolean.TRUE.equals(call.argument("lazyAndroidEqualizer"))) {
            handleLazyEqualizerCall(call, result);
            return;
        }
        // A diagnostic probe must not create or reactivate a decoder.
        if ("getPlaybackProgress".equals(call.method)) {
            result.success(player == null ? null : getPlaybackProgress());
            return;
        }
        if ("getSelectedAudioAdaptationSetId".equals(call.method)) {
            String selected = null;
            if (player != null) {
                for (Tracks.Group group : player.getCurrentTracks().getGroups()) {
                    if (group.getType() == C.TRACK_TYPE_AUDIO && group.isSelected()) {
                        if (selected != null) {
                            selected = null;
                            break;
                        }
                        selected = group.getMediaTrackGroup().id;
                    }
                }
            }
            result.success(selected);
            return;
        }
        if ("getPlaylistItem".equals(call.method)) {
            result.success(player == null ? null : getPlaylistItem());
            return;
        }
        if ("prepareCachedAlbumSuccessor".equals(call.method)) {
            final Long revision = getLong(call.argument("nativeRevision"));
            final Map<?, ?> source = call.argument("source");
            if (!canAppendAlbumItem(revision) || source == null
                    || !"progressive".equals(source.get("type"))) {
                result.success(false);
                return;
            }
            final String uri = (String) source.get("uri");
            final Map<?, ?> cache = mapGet(source, "playbackCache");
            final Object selection = cache == null ? null : cache.get("cachedMusic");
            if (uri == null || !"videre-cache".equals(Uri.parse(uri).getScheme())
                    || selection == null) {
                result.success(false);
                return;
            }
            try {
                albumSnapshotWorker.execute(() -> {
                    DataSource.Factory factory = null;
                    try {
                        factory = PlaybackMediaCache.cachedAlbumSnapshotFactory(context, uri, selection);
                    } catch (Exception ignored) {
                        // Expired admission or an evicted span is a missed preparation.
                    }
                    final AlbumSnapshot snapshot = factory == null ? null : new AlbumSnapshot(uri, selection, factory);
                    handler.post(() -> {
                        if (disposed || snapshot == null || !canAppendAlbumItem(revision)) {
                            result.success(false);
                            return;
                        }
                        preparedAlbumSnapshot = snapshot;
                        handler.postDelayed(() -> {
                            if (preparedAlbumSnapshot == snapshot) preparedAlbumSnapshot = null;
                        }, 2000);
                        result.success(true);
                    });
                });
            } catch (RejectedExecutionException busy) {
                result.success(false);
            }
            return;
        }
        if ("appendLocalSuccessor".equals(call.method)) {
            final Long revision = getLong(call.argument("nativeRevision"));
            final Map<?, ?> source = call.argument("source");
            final Object url = source == null ? null : source.get("uri");
            final String scheme = url instanceof String ? Uri.parse((String) url).getScheme() : null;
            if (!canAppendAlbumItem(revision) || source == null
                    || !"progressive".equals(source.get("type"))) {
                result.success(false);
                return;
            }
            try {
                final MediaSource successor;
                if ("file".equals(scheme) || "content".equals(scheme)) {
                    successor = getAudioSource(source);
                } else {
                    final AlbumSnapshot snapshot = preparedAlbumSnapshot;
                    final Map<?, ?> cache = mapGet(source, "playbackCache");
                    if (snapshot == null || !snapshot.uri.equals(url) || cache == null
                            || !snapshot.cache.equals(cache.get("cachedMusic"))) {
                        result.success(false);
                        return;
                    }
                    preparedAlbumSnapshot = null;
                    successor = new ProgressiveSource(source, (String) source.get("id"), snapshot.factory).create(null);
                }
                automaticTransitionIndex = -1;
                player.addMediaSource(successor);
                result.success(true);
            } catch (RuntimeException e) {
                result.error("local_successor_error", "Could not append local audio", null);
            }
            return;
        }
        if ("trimLocalSuccessor".equals(call.method)) {
            final Long revision = getLong(call.argument("nativeRevision"));
            final Integer index = call.argument("index");
            if (player == null || revision == null || revision != sourceRevision
                    || index == null || (index != 0 && index != 1)
                    || player.getMediaItemCount() != 2
                    || player.getCurrentMediaItemIndex() == index
                    || player.getPlaybackState() == Player.STATE_ENDED) {
                result.success(false);
                return;
            }
            player.removeMediaItem(index);
            result.success(true);
            return;
        }
        if ("getNetworkOpeningProgress".equals(call.method)
                || "getNetworkOpeningIdleMillis".equals(call.method)) {
            final Map<String, Object> progress = networkOpeningProgress(call.argument("audioSourceId"));
            result.success(progress != null && "getNetworkOpeningIdleMillis".equals(call.method)
                    ? progress.get("idleMillis") : progress);
            return;
        }
        if ("getCurrentFileAdvisory".equals(call.method)) {
            final Object sourceId = call.argument("audioSourceId");
            result.success(sourceId instanceof String
                    ? getCurrentFileAdvisory((String)sourceId)
                    : null);
            return;
        }
        if ("setAndroidMusicGain".equals(call.method)) {
            Double gain = call.argument("gain");
            if (musicGainProcessor == null || gain == null || !MusicGainProcessor.isValidGain(gain)) {
                result.error("invalid_music_gain", "No music stage or invalid gain", null);
            } else {
                if (gain != 1.0) requireMusicPcm();
                musicGainProcessor.setGain(gain);
                result.success(null);
            }
            return;
        }
        ensurePlayerInitialized();

        try {
            switch (call.method) {
            case "load":
                Long initialPosition = getLong(call.argument("initialPosition"));
                Integer initialIndex = call.argument("initialIndex");
                Map<?, ?> audioSourceMap = call.argument("audioSource");
                List<?> sourceMaps = mapGet(audioSourceMap, "children");
                NetworkOpening pendingOpening = networkOpeningFor(sourceMaps);
                List<MediaSource> children = pendingOpening == null
                        ? getAudioSources(sourceMaps)
                        : Collections.singletonList(progressiveSource((Map<?, ?>)sourceMaps.get(0))
                                .create(pendingOpening));
                ShuffleOrder shuffleOrder = decodeShuffleOrder(mapGet(audioSourceMap, "shuffleOrder"));
                videreLoadRevision = getLong(call.argument("videreLoadRevision"));
                load(children, shuffleOrder, pendingOpening,
                        initialPosition == null ? C.TIME_UNSET : initialPosition / 1000,
                        initialIndex, result);
                break;
            case "play":
                play(result);
                break;
            case "playReady":
                final Long requestedRevision = getLong(call.argument("videreLoadRevision"));
                final boolean canPlay = requestedRevision != null
                        && requestedRevision.equals(videreLoadRevision)
                        && (processingState == ProcessingState.ready
                            || processingState == ProcessingState.buffering)
                        && player.getPlayerError() == null && seekResult == null;
                if (canPlay) {
                    if (Boolean.TRUE.equals(call.argument("preferMusicOffload"))) {
                        try {
                            preferMusicOffload();
                        } catch (RuntimeException ignored) {
                            // Unsupported offload preferences leave normal playback available.
                        }
                    }
                    player.setPlayWhenReady(true);
                    updatePosition();
                }
                result.success(canPlay);
                break;
            case "pause":
                pause();
                result.success(new HashMap<String, Object>());
                break;
            case "setVolume":
                setVolume((float) ((double) ((Double) call.argument("volume"))));
                result.success(new HashMap<String, Object>());
                break;
            case "setSpeed":
                setSpeed((float) ((double) ((Double) call.argument("speed"))));
                result.success(new HashMap<String, Object>());
                break;
            case "setPitch":
                setPitch((float) ((double) ((Double) call.argument("pitch"))));
                result.success(new HashMap<String, Object>());
                break;
            case "setSkipSilence":
                setSkipSilenceEnabled((Boolean) call.argument("enabled"));
                result.success(new HashMap<String, Object>());
                break;
            case "preferMusicOffload":
                preferMusicOffload();
                result.success(null);
                break;
            case "setLoopMode":
                setLoopMode((Integer) call.argument("loopMode"));
                result.success(new HashMap<String, Object>());
                break;
            case "setShuffleMode":
                setShuffleModeEnabled((Integer) call.argument("shuffleMode") == 1);
                result.success(new HashMap<String, Object>());
                break;
            case "setShuffleOrder":
                setShuffleOrder(call.argument("audioSource"));
                result.success(new HashMap<String, Object>());
                break;
            case "setAutomaticallyWaitsToMinimizeStalling":
                result.success(new HashMap<String, Object>());
                break;
            case "setCanUseNetworkResourcesForLiveStreamingWhilePaused":
                result.success(new HashMap<String, Object>());
                break;
            case "setPreferredPeakBitRate":
                result.success(new HashMap<String, Object>());
                break;
            case "seek":
                Long position = getLong(call.argument("position"));
                Integer index = call.argument("index");
                seek(position == null ? C.TIME_UNSET : position / 1000, index, result);
                break;
            case "concatenatingInsertAll":
                if (((String)call.argument("id")).length() == 0) {
                    player.addMediaSources(call.argument("index"), getAudioSources(call.argument("children"))); 
                    player.setShuffleOrder(decodeShuffleOrder(call.argument("shuffleOrder")));
                    result.success(new HashMap<String, Object>());
                } else {
                    concatenating(call.argument("id"))
                        .addMediaSources(call.argument("index"), getAudioSources(call.argument("children")), handler, () -> result.success(new HashMap<String, Object>()));
                    concatenating(call.argument("id"))
                        .setShuffleOrder(decodeShuffleOrder(call.argument("shuffleOrder")));
                }
                break;
            case "concatenatingRemoveRange":
                if (((String)call.argument("id")).length() == 0) {
                    player.removeMediaItems(call.argument("startIndex"), call.argument("endIndex"));
                    player.setShuffleOrder(decodeShuffleOrder(call.argument("shuffleOrder")));
                    result.success(new HashMap<String, Object>());
                } else {
                    concatenating(call.argument("id"))
                        .removeMediaSourceRange(call.argument("startIndex"), call.argument("endIndex"), handler, () -> result.success(new HashMap<String, Object>()));
                    concatenating(call.argument("id"))
                        .setShuffleOrder(decodeShuffleOrder(call.argument("shuffleOrder")));
                }
                break;
            case "concatenatingMove":
                if (((String)call.argument("id")).length() == 0) {
                    player.moveMediaItem(call.argument("currentIndex"), call.argument("newIndex"));
                    player.setShuffleOrder(decodeShuffleOrder(call.argument("shuffleOrder")));
                    result.success(new HashMap<String, Object>());
                } else {
                    concatenating(call.argument("id"))
                        .moveMediaSource(call.argument("currentIndex"), call.argument("newIndex"), handler, () -> result.success(new HashMap<String, Object>()));
                    concatenating(call.argument("id"))
                        .setShuffleOrder(decodeShuffleOrder(call.argument("shuffleOrder")));
                }
                break;
            case "setAndroidAudioAttributes":
                setAudioAttributes(call.argument("contentType"), call.argument("flags"), call.argument("usage"));
                result.success(new HashMap<String, Object>());
                break;
            case "audioEffectSetEnabled":
                audioEffectSetEnabled(call.argument("type"), call.argument("enabled"));
                result.success(new HashMap<String, Object>());
                break;
            case "androidLoudnessEnhancerSetTargetGain":
                loudnessEnhancerSetTargetGain(call.argument("targetGain"));
                result.success(new HashMap<String, Object>());
                break;
            case "androidEqualizerGetParameters":
                result.success(equalizerAudioEffectGetParameters());
                break;
            case "androidEqualizerBandSetGain":
                equalizerBandSetGain(call.argument("bandIndex"), call.argument("gain"));
                result.success(new HashMap<String, Object>());
                break;
            default:
                result.notImplemented();
                break;
            }
        } catch (IllegalStateException e) {
            failCommand(result, "Illegal state: " + e.getMessage(), e);
        } catch (Exception e) {
            failCommand(result, "Error: " + e, e);
        } finally {
            broadcastPendingPlaybackEvent();
        }
    }

    private void failCommand(Result result, String code, Exception error) {
        // A synchronous Media3 rejection may follow registration of the asynchronous reply.
        if (prepareResult == result) {
            prepareResult = null;
            processingState = ProcessingState.idle;
            enqueuePlaybackEvent();
        }
        if (playResult == result) playResult = null;
        if (seekResult == result) takeSeekResult();
        result.error(code, error.toString(), null);
    }

    private ShuffleOrder decodeShuffleOrder(List<Integer> indexList) {
        int[] shuffleIndices = new int[indexList.size()];
        for (int i = 0; i < shuffleIndices.length; i++) {
            shuffleIndices[i] = indexList.get(i);
        }
        return new DefaultShuffleOrder(shuffleIndices, random.nextLong());
    }

    @SuppressWarnings("deprecation")
    private androidx.media3.exoplayer.source.ConcatenatingMediaSource concatenating(final Object index) {
        return (androidx.media3.exoplayer.source.ConcatenatingMediaSource)mediaSources.get((String)index);
    }

    @SuppressWarnings("deprecation")
    private void setShuffleOrder(final Object json) {
        Map<?, ?> map = (Map<?, ?>)json;
        String id = mapGet(map, "id");
        MediaSource mediaSource = mediaSources.get(id);
        if (mediaSource == null) return;
        switch ((String)mapGet(map, "type")) {
        case "concatenating":
            androidx.media3.exoplayer.source.ConcatenatingMediaSource concatenatingMediaSource = (androidx.media3.exoplayer.source.ConcatenatingMediaSource)mediaSource;
            concatenatingMediaSource.setShuffleOrder(decodeShuffleOrder(mapGet(map, "shuffleOrder")));
            List<Object> children = mapGet(map, "children");
            for (Object child : children) {
                setShuffleOrder(child);
            }
            break;
        case "looping":
            setShuffleOrder(mapGet(map, "child"));
            break;
        }
    }

    private MediaSource getAudioSource(final Object json) {
        Map<?, ?> map = (Map<?, ?>)json;
        String id = (String)map.get("id");
        MediaSource mediaSource = mediaSources.get(id);
        if (mediaSource == null) {
            mediaSource = decodeAudioSource(map);
            mediaSources.put(id, mediaSource);
        }
        return mediaSource;
    }

    private DefaultExtractorsFactory buildExtractorsFactory(Map<?, ?> options) {
        DefaultExtractorsFactory extractorsFactory = new DefaultExtractorsFactory();
        boolean constantBitrateSeekingEnabled = true;
        boolean constantBitrateSeekingAlwaysEnabled = false;
        int mp3Flags = 0;
        if (options != null) {
            Map<?, ?> androidExtractorOptions = (Map<?, ?>)options.get("androidExtractorOptions");
            if (androidExtractorOptions != null) {
                constantBitrateSeekingEnabled = (Boolean)androidExtractorOptions.get("constantBitrateSeekingEnabled");
                constantBitrateSeekingAlwaysEnabled = (Boolean)androidExtractorOptions.get("constantBitrateSeekingAlwaysEnabled");
                mp3Flags = (Integer)androidExtractorOptions.get("mp3Flags");
            }
        }
        extractorsFactory.setConstantBitrateSeekingEnabled(constantBitrateSeekingEnabled);
        extractorsFactory.setConstantBitrateSeekingAlwaysEnabled(constantBitrateSeekingAlwaysEnabled);
        extractorsFactory.setMp3ExtractorFlags(mp3Flags);
        return extractorsFactory;
    }

    @SuppressWarnings("deprecation")
    private MediaSource decodeAudioSource(final Object json) {
        Map<?, ?> map = (Map<?, ?>)json;
        String id = (String)map.get("id");
        switch ((String)map.get("type")) {
        case "progressive":
            return progressiveSource(map).create(null);
        case "dash": {
            final Uri uri = Uri.parse((String)map.get("uri"));
            final MediaItem item = new MediaItem.Builder()
                    .setUri(uri)
                    .setMimeType(MimeTypes.APPLICATION_MPD)
                    .setTag(new WatchAudioTrackSelector.Preference(map))
                    .build();
            final DashMediaSource.Factory factory = new DashMediaSource.Factory(
                    new DefaultDashChunkSource.Factory(buildDataSourceFactory(map, PlaybackCacheRequest.ADAPTIVE_MEDIA)),
                    buildDataSourceFactory(map, PlaybackCacheRequest.BYPASS))
                    .setLoadErrorHandlingPolicy(new NerdVpnMediaLoadErrorPolicy());
            final String inline = (String)map.get("inlineDashManifest");
            if (inline == null) return factory.createMediaSource(item);
            if (!"https".equalsIgnoreCase(uri.getScheme()) && !"http".equalsIgnoreCase(uri.getScheme())) {
                throw new IllegalArgumentException("An inline DASH manifest requires a network origin.");
            }
            try (ByteArrayInputStream stream = new ByteArrayInputStream(inline.getBytes(StandardCharsets.UTF_8))) {
                final DashManifest manifest = new DashManifestParser().parse(uri, stream);
                if (manifest.dynamic) throw new IllegalArgumentException("An inline DASH manifest must be static.");
                return factory.createMediaSource(manifest, item);
            } catch (IOException | RuntimeException error) {
                // Parser failures may contain signed child URLs.
                throw new IllegalArgumentException("Invalid inline DASH manifest.");
            }
        }
        case "hls":
            return new HlsMediaSource.Factory(buildHlsDataSourceFactory(map))
                    .setLoadErrorHandlingPolicy(new NerdVpnMediaLoadErrorPolicy())
                    .createMediaSource(new MediaItem.Builder()
                            .setUri(Uri.parse((String)map.get("uri")))
                            .setMimeType(MimeTypes.APPLICATION_M3U8)
                            .setTag(new WatchAudioTrackSelector.Preference(map))
                            .build());
        case "silence":
            return new SilenceMediaSource.Factory()
                    .setDurationUs(getLong(map.get("duration")))
                    .setTag(id)
                    .createMediaSource();
        case "concatenating":
            return new androidx.media3.exoplayer.source.ConcatenatingMediaSource(
                    false, // isAtomic
                    (Boolean)map.get("useLazyPreparation"),
                    decodeShuffleOrder(mapGet(map, "shuffleOrder")),
                    getAudioSourcesArray(map.get("children")));
        case "clipping":
            Long start = getLong(map.get("start"));
            Long end = getLong(map.get("end"));
            return new ClippingMediaSource(getAudioSource(map.get("child")),
                    start != null ? start : 0,
                    end != null ? end : C.TIME_END_OF_SOURCE);
        case "looping":
            Integer count = (Integer)map.get("count");
            MediaSource looperChild = getAudioSource(map.get("child"));
            MediaSource[] looperChildren = new MediaSource[count];
            for (int i = 0; i < looperChildren.length; i++) {
                looperChildren[i] = looperChild;
            }
            return new androidx.media3.exoplayer.source.ConcatenatingMediaSource(looperChildren);
        default:
            throw new IllegalArgumentException("Unknown AudioSource type: " + map.get("type"));
        }
    }

    private MediaSource[] getAudioSourcesArray(final Object json) {
        List<MediaSource> mediaSources = getAudioSources(json);
        MediaSource[] mediaSourcesArray = new MediaSource[mediaSources.size()];
        mediaSources.toArray(mediaSourcesArray);
        return mediaSourcesArray;
    }

    private List<MediaSource> getAudioSources(final Object json) {
        if (!(json instanceof List)) throw new RuntimeException("List expected: " + json);
        List<?> audioSources = (List<?>)json;
        List<MediaSource> mediaSources = new ArrayList<MediaSource>();
        for (int i = 0 ; i < audioSources.size(); i++) {
            mediaSources.add(getAudioSource(audioSources.get(i)));
        }
        return mediaSources;
    }

    private AudioEffect decodeAudioEffect(final Object json, int audioSessionId) {
        Map<?, ?> map = (Map<?, ?>)json;
        String type = (String)map.get("type");
        switch (type) {
        case "AndroidLoudnessEnhancer":
            if (Build.VERSION.SDK_INT < 19)
                throw new RuntimeException("AndroidLoudnessEnhancer requires minSdkVersion >= 19");
            int targetGain = (int)Math.round((((Double)map.get("targetGain")) * 100.0)); // target gain needs to be provided in milliBel, the user provides the value in deciBel
            LoudnessEnhancer loudnessEnhancer = new LoudnessEnhancer(audioSessionId);
            loudnessEnhancer.setTargetGain(targetGain);
            return loudnessEnhancer;
        case "AndroidEqualizer":
            Equalizer equalizer = new Equalizer(0, audioSessionId);
            return equalizer;
        default:
            throw new IllegalArgumentException("Unknown AudioEffect type: " + map.get("type"));
        }
    }

    private void clearAudioEffects() {
        for (Iterator<AudioEffect> it = audioEffects.iterator(); it.hasNext();) {
            AudioEffect audioEffect = it.next();
            audioEffect.release();
            it.remove();
        }
        audioEffectsMap.clear();
    }

    private HlsDataSourceFactory buildHlsDataSourceFactory(Map<?, ?> source) {
        // Capture both admission epochs at source creation. Creating factories
        // lazily for each chunk could admit an obsolete source after a switch.
        final DataSource.Factory media = buildDataSourceFactory(source, PlaybackCacheRequest.ADAPTIVE_MEDIA);
        final DataSource.Factory other = buildDataSourceFactory(source, PlaybackCacheRequest.BYPASS);
        return dataType -> (PlaybackMediaCache.requestForMedia3DataType(dataType) == PlaybackCacheRequest.ADAPTIVE_MEDIA
                ? media : other).createDataSource();
    }

    private DataSource.Factory buildDataSourceFactory(Map<?, ?> source, PlaybackCacheRequest request) {
        final String sourceUri = (String) source.get("uri");
        final Map<?, ?> playbackCache = mapGet(source, "playbackCache");
        final Object cachedMusic = playbackCache == null ? null : playbackCache.get("cachedMusic");
        if (cachedMusic != null || "videre-cache".equalsIgnoreCase(Uri.parse(sourceUri).getScheme())) {
            if (request != PlaybackCacheRequest.PROGRESSIVE) {
                throw new IllegalArgumentException("Cached Music requires a progressive audio source.");
            }
            return PlaybackMediaCache.cachedMusicFactory(context, sourceUri, cachedMusic);
        }
        if (request == PlaybackCacheRequest.PROGRESSIVE && Boolean.TRUE.equals(source.get("podcast"))) {
            // Podcast mode is a source DTO property, never an HTTP header or
            // a mutable player flag. Instance credentials cannot opt into it.
            return ProxyDataSource.withLocalSources(context,
                    ProxyDataSource.podcastFactory(Util.getUserAgent(context, "Videre-Podcasts"), sourceUri));
        }
        final Map<String, String> stringHeaders = castToStringMap(mapGet(source, "headers"));
        String userAgent = null;
        if (stringHeaders != null) {
            userAgent = stringHeaders.remove("User-Agent");
            if (userAgent == null) {
                userAgent = stringHeaders.remove("user-agent");
            }
        }
        if (userAgent == null) {
            userAgent = Util.getUserAgent(context, "just_audio");
        }
        final Map<?, ?> companions = mapGet(source, "mediaCompanions");
        final String pausedToken = playbackCache == null ? null : (String) playbackCache.get("pausedPlaybackToken");
        final String scheme = Uri.parse(sourceUri).getScheme();
        final boolean remoteAdaptive = request != PlaybackCacheRequest.PROGRESSIVE
                && ("https".equalsIgnoreCase(scheme) || "http".equalsIgnoreCase(scheme));
        // Every child of a remote manifest belongs to its guarded media route.
        // Local sources remain available for intentionally local audio files.
        final DataSource.Factory upstream = remoteAdaptive
                ? ProxyDataSource.playbackFactory(userAgent, stringHeaders, sourceUri, companions, pausedToken)
                : ProxyDataSource.playbackFactory(context, userAgent, stringHeaders, sourceUri, companions, pausedToken);
        return PlaybackMediaCache.factory(context, upstream,
                sourceUri, playbackCache, request, companions);
    }

    private ProgressiveSource progressiveSource(Map<?, ?> source) {
        final String id = (String)source.get("id");
        // Preserve the admitted data source and its cache/proxy epochs when
        // a caller loads the same Music source again.
        ProgressiveSource existing = progressiveSources.get(id);
        if (existing == null) {
            existing = new ProgressiveSource(source, id);
            progressiveSources.put(id, existing);
        }
        return existing;
    }

    private final class ProgressiveSource {
        final DataSource.Factory dataSource;
        final Map<?, ?> options;
        final MediaItem item;
        final boolean hasChartBackup;

        ProgressiveSource(Map<?, ?> source, String id) {
            this(source, id, buildDataSourceFactory(source, PlaybackCacheRequest.PROGRESSIVE));
        }

        ProgressiveSource(Map<?, ?> source, String id, DataSource.Factory factory) {
            dataSource = factory;
            options = mapGet(source, "options");
            final Runnable confirmation = PlaybackMediaCache.musicConfirmation(dataSource);
            final Map<?, ?> cache = mapGet(source, "playbackCache");
            hasChartBackup = cache != null && Boolean.TRUE.equals(cache.get("hasChartBackup"));
            final boolean pausedPreload = cache != null && cache.get("pausedPlaybackToken") instanceof String;
            item = new MediaItem.Builder()
                    .setUri(Uri.parse((String)source.get("uri")))
                    .setTag(confirmation == null ? id : new MusicCacheTag(id, confirmation, pausedPreload))
                    .build();
        }

        MediaSource create(NetworkOpening opening) {
            // The listener belongs to this load's MediaSource, even when an
            // older load of the same source still has callbacks in flight.
            final DataSource.Factory observed = opening == null ? dataSource : () -> {
                final DataSource reader = dataSource.createDataSource();
                reader.addTransferListener(opening);
                return reader;
            };
            final NerdVpnMediaLoadErrorPolicy errors = opening == null
                    ? new NerdVpnMediaLoadErrorPolicy()
                    : new NerdVpnMediaLoadErrorPolicy() {
                        @Override public long getRetryDelayMsFor(LoadErrorInfo info) {
                            final boolean beforeFirstByte = opening.onLoadError();
                            if (beforeFirstByte && hasChartBackup && item.localConfiguration != null
                                    && info.exception instanceof InvalidResponseCodeException) {
                                final InvalidResponseCodeException response = (InvalidResponseCodeException) info.exception;
                                if (response.dataSpec.httpMethod == DataSpec.HTTP_METHOD_GET
                                        && response.dataSpec.position == 0
                                        && NativeHttpRetryPolicy.isMissingProgressiveUpload(
                                                item.localConfiguration.uri, response)) {
                                    return C.TIME_UNSET;
                                }
                            }
                            return super.getRetryDelayMsFor(info);
                        }
                    };
            return new ProgressiveMediaSource.Factory(observed, buildExtractorsFactory(options))
                    .setLoadErrorHandlingPolicy(errors)
                    .createMediaSource(item);
        }
    }

    private static NetworkOpening networkOpeningFor(List<?> sources) {
        if (sources.size() != 1) return null;
        final Map<?, ?> source = (Map<?, ?>)sources.get(0);
        if (!"progressive".equals(source.get("type")) || Boolean.TRUE.equals(source.get("podcast"))) return null;
        final String scheme = Uri.parse((String)source.get("uri")).getScheme();
        if (!"https".equalsIgnoreCase(scheme) && !"http".equalsIgnoreCase(scheme)) return null;
        final Map<?, ?> cache = (Map<?, ?>)source.get("playbackCache");
        if (cache != null && (cache.get("download") != null || cache.get("cachedMusic") != null)) return null;
        return new NetworkOpening((String)source.get("id"));
    }

    /** Transfer callbacks run on loader threads. Snapshot both clocks and
     * sticky byte evidence together for a pending Android load. */
    private static final class NetworkOpening implements TransferListener {
        final String id;
        private DataSource activeTransfer;
        private long startedAt;
        private long lastActivity;
        private boolean receivedBytes;
        private int requestRevision;
        private long networkBytes;
        private boolean requestFailed;

        NetworkOpening(String id) {
            this.id = id;
        }

        @Override public synchronized void onTransferInitializing(DataSource source, DataSpec spec, boolean network) {
            if (!network) return;
            activeTransfer = source;
            startedAt = lastActivity = SystemClock.uptimeMillis();
            requestRevision++;
            networkBytes = 0;
            requestFailed = false;
        }

        @Override public synchronized void onTransferStart(DataSource source, DataSpec spec, boolean network) {
            if (network && activeTransfer == source) lastActivity = SystemClock.uptimeMillis();
        }

        @Override public synchronized void onBytesTransferred(DataSource source, DataSpec spec, boolean network, int bytes) {
            if (bytes <= 0) return;
            receivedBytes = true;
            if (network && activeTransfer == source) {
                networkBytes += bytes;
                lastActivity = SystemClock.uptimeMillis();
            }
        }

        @Override public synchronized void onTransferEnd(DataSource source, DataSpec spec, boolean network) {
            if (network && activeTransfer == source) activeTransfer = null;
        }

        synchronized boolean onLoadError() {
            // An HTTP open that throws before headers may never call transferEnd.
            requestFailed = true;
            return !receivedBytes;
        }

        synchronized Map<String, Object> progress() {
            if (activeTransfer == null) return null;
            final long now = SystemClock.uptimeMillis();
            final Map<String, Object> result = new HashMap<>();
            result.put("idleMillis", now - lastActivity);
            if (!requestFailed) {
                result.put("requestRevision", requestRevision);
                result.put("networkBytes", networkBytes);
            }
            if (!receivedBytes && !requestFailed) result.put("zeroByteMillis", now - startedAt);
            return result;
        }
    }

    private Map<String, Object> networkOpeningProgress(Object sourceId) {
        final NetworkOpening current = opening;
        if (current == null || sourceId == null || !sourceId.equals(current.id)
                || player == null || !player.isLoading()
                || player.getPlayerError() != null || prepareResult == null
                || processingState != ProcessingState.loading) return null;
        return current.progress();
    }

    private void load(final List<MediaSource> mediaSources, ShuffleOrder shuffleOrder,
                      NetworkOpening pendingOpening, final long initialPosition, final Integer initialIndex, final Result result) {
        completeSeek();
        sourceRevision++;
        automaticTransitionIndex = -1;
        preparedAlbumSnapshot = null;
        opening = pendingOpening;
        currentIndex = initialIndex != null ? initialIndex : 0;
        switch (processingState) {
        case idle:
            break;
        case loading:
            abortExistingConnection(false);
            player.stop();
            break;
        default:
            player.stop();
            break;
        }
        requireMusicPcm();
        prepareResult = result;
        updatePosition();
        processingState = ProcessingState.loading;
        errorCode = null;
        errorMessage = null;
        enqueuePlaybackEvent();
        int windowIndex = initialIndex != null ? initialIndex : 0;
        player.setMediaSources(mediaSources, windowIndex, initialPosition);
        player.setShuffleOrder(shuffleOrder);
        player.prepare();
    }

    // This only creates and configures the empty player. The source and system
    // audio focus still belong to the actual playback request.
    void initializeMusicPlayer(Map<?, ?> options) {
        AudioAttributes attributes = null;
        if (options.get("usage") != null) {
            attributes = new AudioAttributes.Builder()
                    .setContentType((Integer)options.get("contentType"))
                    .setFlags((Integer)options.get("flags"))
                    .setUsage((Integer)options.get("usage"))
                    .build();
        }
        ensurePlayerInitialized(attributes);
        setVolume(((Number)options.get("volume")).floatValue());
        final float speed = ((Number)options.get("speed")).floatValue();
        final float pitch = ((Number)options.get("pitch")).floatValue();
        if (speed != 1 || pitch != 1) {
            player.setPlaybackParameters(new PlaybackParameters(speed, pitch));
        }
        if (Boolean.TRUE.equals(options.get("skipSilence"))) {
            player.setSkipSilenceEnabled(true);
        }
        final int loopMode = (Integer)options.get("loopMode");
        if (loopMode != Player.REPEAT_MODE_OFF) player.setRepeatMode(loopMode);
        if (Boolean.TRUE.equals(options.get("shuffleModeEnabled"))) {
            player.setShuffleModeEnabled(true);
        }
    }

    private void ensurePlayerInitialized() {
        ensurePlayerInitialized(null);
    }

    private void ensurePlayerInitialized(AudioAttributes initialAttributes) {
        if (player == null) {
            AudioTimestampRenderersFactory baseRenderersFactory = musicGainProcessor == null
                ? new AudioTimestampRenderersFactory(context)
                : new AudioTimestampRenderersFactory(context) {
                    @Override
                    protected AudioSink buildAudioSink(Context context, boolean enableFloatOutput,
                                                        boolean enableAudioTrackPlaybackParams) {
                        return new DefaultAudioSink.Builder()
                            .setAudioCapabilities(AudioCapabilities.DEFAULT_AUDIO_CAPABILITIES)
                            // Keep the PCM sink's passthrough policy while allowing
                            // offload capability checks on the actual Android output.
                            .setAudioOffloadSupportProvider(new DefaultAudioOffloadSupportProvider(context))
                            .setEnableAudioTrackPlaybackParams(enableAudioTrackPlaybackParams)
                            .setAudioProcessors(new AudioProcessor[] {musicGainProcessor})
                            .build();
                    }
                };
            RenderersFactory renderersFactory = (eventHandler, videoListener, audioListener, textOutput, metadataOutput) -> {
                Renderer[] defaultRenderers = baseRenderersFactory
                    .createRenderers(eventHandler, videoListener, audioListener, textOutput, metadataOutput);
                Renderer[] allRenderers = Arrays.copyOf(defaultRenderers, defaultRenderers.length + 1);
                allRenderers[defaultRenderers.length] = new ObserverRenderer();
                return allRenderers;
            };
            ExoPlayer.Builder builder = new ExoPlayer.Builder(context, renderersFactory);
            builder.setTrackSelector(new WatchAudioTrackSelector(context));
            builder.setUseLazyPreparation(useLazyPreparation);
            if (initialAttributes != null) builder.setAudioAttributes(initialAttributes, false);
            if (loadControl != null) {
                builder.setLoadControl(loadControl);
            }
            if (livePlaybackSpeedControl != null) {
                builder.setLivePlaybackSpeedControl(livePlaybackSpeedControl);
            }
            player = builder.build();
            setOffloadPreferences(audioOffloadPreferences);
            setAudioSessionId(player.getAudioSessionId());
            player.addListener(this);
        }
    }

    private void preferMusicOffload() {
        if (musicOffloadPreferred || player.getSkipSilenceEnabled() ||
                player.getPlaybackParameters().pitch != 1 || player.getVolume() != 1 ||
                (musicGainProcessor != null && musicGainProcessor.requiresPcm())) {
            return;
        }
        for (final AudioEffect effect : audioEffects) {
            if (effect.getEnabled()) return;
        }
        setOffloadPreferences(MUSIC_OFFLOAD_PREFERENCES);
        musicOffloadPreferred = true;
    }

    // Software effects and mixing must stay available for the rest of this source.
    private void requireMusicPcm() {
        if (musicOffloadPreferred) {
            setOffloadPreferences(audioOffloadPreferences);
            musicOffloadPreferred = false;
        }
    }

    private void setOffloadPreferences(AudioOffloadPreferences preferences) {
        player.setTrackSelectionParameters(player.getTrackSelectionParameters()
                .buildUpon().setAudioOffloadPreferences(preferences).build());
    }

    private void setAudioAttributes(int contentType, int flags, int usage) {
        AudioAttributes.Builder builder = new AudioAttributes.Builder();
        builder.setContentType(contentType);
        builder.setFlags(flags);
        builder.setUsage(usage);
        //builder.setAllowedCapturePolicy((Integer)json.get("allowedCapturePolicy"));
        AudioAttributes audioAttributes = builder.build();
        if (processingState == ProcessingState.loading) {
            // audio attributes should be set either before or after loading to
            // avoid an ExoPlayer glitch.
            pendingAudioAttributes = audioAttributes;
        } else {
            player.setAudioAttributes(audioAttributes, false);
        }
    }

    private void audioEffectSetEnabled(String type, boolean enabled) {
        if (enabled) requireMusicPcm();
        audioEffectsMap.get(type).setEnabled(enabled);
    }

    private void handleLazyEqualizerCall(MethodCall call, Result result) {
        try {
            Number expected = call.argument("expectedSessionId");
            if (player == null || audioSessionId == null || audioSessionId <= 0 ||
                    expected == null || expected.doubleValue() != expected.intValue() ||
                    expected.intValue() != audioSessionId ||
                    player.getAudioSessionId() != audioSessionId) {
                throw new IllegalStateException("The Android audio session changed.");
            }
            switch (call.method) {
            case "androidEqualizerGetParameters":
                getLazyEqualizer();
                result.success(equalizerAudioEffectGetParameters());
                return;
            case "audioEffectSetEnabled":
                if (!"AndroidEqualizer".equals(call.argument("type"))) {
                    throw new IllegalArgumentException("Unsupported lazy audio effect.");
                }
                Boolean enabled = call.argument("enabled");
                if (enabled == null) throw new IllegalArgumentException("Enabled is required.");
                if (enabled) requireMusicPcm();
                Equalizer existing = (Equalizer)audioEffectsMap.get("AndroidEqualizer");
                if (enabled || existing != null) {
                    Equalizer equalizer = getLazyEqualizer();
                    requireEffectSuccess(equalizer.setEnabled(enabled));
                    if (equalizer.getEnabled() != enabled) {
                        throw new IllegalStateException("Equalizer state was not applied.");
                    }
                }
                result.success(new HashMap<String, Object>());
                return;
            case "androidEqualizerBandSetGain":
                Number index = call.argument("bandIndex");
                Number requestedGain = call.argument("gain");
                if (index == null || requestedGain == null ||
                        index.doubleValue() != index.intValue() ||
                        !Double.isFinite(requestedGain.doubleValue())) {
                    throw new IllegalArgumentException("A band and finite gain are required.");
                }
                Equalizer equalizer = getLazyEqualizer();
                int band = index.intValue();
                double gain = requestedGain.doubleValue();
                short[] range = equalizer.getBandLevelRange();
                if (band < 0 || band >= equalizer.getNumberOfBands() ||
                        gain < range[0] / 100.0 || gain > range[1] / 100.0) {
                    throw new IllegalArgumentException("Equalizer gain is outside the device range.");
                }
                short millibels = (short)Math.round(gain * 100.0);
                equalizer.setBandLevel((short)band, millibels);
                if (equalizer.getBandLevel((short)band) != millibels) {
                    throw new IllegalStateException("Equalizer gain was not applied.");
                }
                result.success(new HashMap<String, Object>());
                return;
            default:
                result.notImplemented();
            }
        } catch (Exception error) {
            result.error("audio_effect_unavailable", error.getMessage(), null);
        }
    }

    private Equalizer getLazyEqualizer() {
        Equalizer existing = (Equalizer)audioEffectsMap.get("AndroidEqualizer");
        if (existing != null) {
            if (!existing.hasControl()) {
                throw new IllegalStateException("Equalizer control is unavailable.");
            }
            return existing;
        }
        Equalizer equalizer = new Equalizer(0, audioSessionId);
        try {
            if (!equalizer.hasControl()) {
                throw new IllegalStateException("Equalizer control is unavailable.");
            }
            requireEffectSuccess(equalizer.setEnabled(false));
            if (equalizer.getNumberOfBands() <= 0) {
                throw new IllegalStateException("Equalizer bands are unavailable.");
            }
            audioEffects.add(equalizer);
            audioEffectsMap.put("AndroidEqualizer", equalizer);
            return equalizer;
        } catch (RuntimeException error) {
            equalizer.release();
            throw error;
        }
    }

    private static void requireEffectSuccess(int status) {
        if (status != AudioEffect.SUCCESS) {
            throw new IllegalStateException("The device rejected the equalizer change.");
        }
    }

    private void loudnessEnhancerSetTargetGain(double targetGain) {
        int targetGainMillibels = (int)Math.round(targetGain * 100.0); // target gain needs to be provided in milliBel, the user provides the value in deciBel
        ((LoudnessEnhancer)audioEffectsMap.get("AndroidLoudnessEnhancer")).setTargetGain(targetGainMillibels);
    }

    private Map<String, Object> equalizerAudioEffectGetParameters() {
        Equalizer equalizer = (Equalizer)audioEffectsMap.get("AndroidEqualizer");
        ArrayList<Object> rawBands = new ArrayList<>();
        for (short i = 0; i < equalizer.getNumberOfBands(); i++) {
            rawBands.add(mapOf(
                "index", i,
                "lowerFrequency", (double)equalizer.getBandFreqRange(i)[0] / 1000.0, // returns a value in milliHertz, we want Hertz
                "upperFrequency", (double)equalizer.getBandFreqRange(i)[1] / 1000.0, // returns a value in milliHertz, we want Hertz
                "centerFrequency", (double)equalizer.getCenterFreq(i) / 1000.0, // returns a value in milliHertz, we want Hertz
                "gain", equalizer.getBandLevel(i) / 100.0 // returns a value in milliBel, we want deciBel
            ));
        }
        return mapOf(
            "parameters", mapOf(
                "minDecibels", equalizer.getBandLevelRange()[0] / 100.0, // returns a value in milliBel, we want deciBel
                "maxDecibels", equalizer.getBandLevelRange()[1] / 100.0, // returns a value in milliBel, we want deciBel
                "bands", rawBands
            )
        );
    }

    private void equalizerBandSetGain(int bandIndex, double gain) {
        ((Equalizer)audioEffectsMap.get("AndroidEqualizer")).setBandLevel((short)bandIndex, (short)(Math.round(gain * 100.0))); // target gain needs to be provided in milliBel, the user provides the value in deciBel
    }

    /** A fresh, read-only observation from the native player thread. */
    private Map<String, Object> getPlaybackProgress() {
        final Map<String, Object> progress = new HashMap<>();
        // Do not use getCurrentPosition(), which can substitute a pending seek.
        progress.put("positionMillis", player.getCurrentPosition());
        progress.put("bufferedPositionMillis", player.getBufferedPosition());
        final long duration = player.getDuration();
        progress.put("durationMillis", duration == C.TIME_UNSET ? null : duration);
        progress.put("sampledAtMillis", SystemClock.elapsedRealtime());
        progress.put("sourceRevision", sourceRevision);
        progress.put("playWhenReady", player.getPlayWhenReady());
        progress.put("isPlaying", player.isPlaying());
        progress.put("processingState", processingState.ordinal());
        progress.put("suppressionReason", player.getPlaybackSuppressionReason());
        progress.put("seekPending", seekResult != null || seekPos != null);
        progress.put("hasError", player.getPlayerError() != null || errorCode != null);
        return progress;
    }

    private Map<String, Object> getPlaylistItem() {
        final Map<String, Object> item = new HashMap<>();
        item.put("nativeRevision", sourceRevision);
        item.put("index", player.getCurrentMediaItemIndex());
        item.put("automaticIndex", automaticTransitionIndex);
        item.put("seekable", player.isCurrentMediaItemSeekable());
        final androidx.media3.common.Format format = player.getAudioFormat();
        if (format != null) {
            item.put("mime", format.sampleMimeType);
            item.put("sampleRate", format.sampleRate);
            item.put("channels", format.channelCount);
            item.put("pcmEncoding", format.pcmEncoding);
            item.put("encoderDelay", format.encoderDelay);
            item.put("encoderPadding", format.encoderPadding);
        }
        return item;
    }

    private boolean canAppendAlbumItem(Long revision) {
        return player != null && revision != null && revision == sourceRevision
                && player.getPlaybackState() == Player.STATE_READY
                && player.getPlayerError() == null && player.isPlaying()
                && player.getMediaItemCount() == 1 && player.getCurrentMediaItemIndex() == 0
                && player.getDuration() - player.getCurrentPosition() >= 500;
    }

    private Integer getCurrentFileAdvisory(String sourceId) {
        if (player == null || player.getPlaybackState() != Player.STATE_READY
                || player.getPlayerError() != null) return null;
        final MediaItem item = player.getCurrentMediaItem();
        final MediaItem.LocalConfiguration local = item == null ? null : item.localConfiguration;
        if (local == null) return null;
        final Object tag = local.tag;
        final Object taggedId = tag instanceof MusicCacheTag ? ((MusicCacheTag) tag).sourceId
                : tag instanceof WatchAudioTrackSelector.Preference ? ((WatchAudioTrackSelector.Preference) tag).sourceId
                : tag;
        if (!sourceId.equals(taggedId)) return null;
        final String scheme = local.uri.getScheme();
        if (!"file".equals(scheme) && !"content".equals(scheme)) return null;

        Integer advisory = null;
        for (Tracks.Group group : player.getCurrentTracks().getGroups()) {
            if (group.getType() != C.TRACK_TYPE_AUDIO || !group.isSelected()) continue;
            for (int i = 0; i < group.length; i++) {
                if (!group.isTrackSelected(i)) continue;
                final Integer rating = mp4FileAdvisory(group.getTrackFormat(i).metadata);
                if (rating == null || (advisory != null && !advisory.equals(rating))) return null;
                advisory = rating;
            }
        }
        return advisory;
    }

    private static Integer mp4FileAdvisory(Metadata metadata) {
        if (metadata == null) return null;
        boolean hasMp4Header = false;
        Integer advisory = null;
        for (int i = 0; i < metadata.length(); i++) {
            final Metadata.Entry entry = metadata.get(i);
            if (entry instanceof Mp4TimestampData) {
                hasMp4Header = true;
            } else if (entry instanceof CommentFrame) {
                // Media3 1.4 translates the iTunes rtng atom into this comment.
                // Its MP4 header marker excludes ordinary ID3 comments.
                final CommentFrame frame = (CommentFrame)entry;
                if (!"ITUNESADVISORY".equals(frame.description)
                        || !C.LANGUAGE_UNDETERMINED.equals(frame.language)) continue;
                final int rating;
                switch (frame.text) {
                case "1":
                case "4": // Also written by AtomicParsley's iTunes tagging mode.
                    rating = 1;
                    break;
                case "2":
                    rating = 2;
                    break;
                default:
                    return null;
                }
                if (advisory != null && advisory != rating) return null;
                advisory = rating;
            }
        }
        return hasMp4Header ? advisory : null;
    }

    /// Creates an event based on the current state.
    private Map<String, Object> createPlaybackEvent() {
        final Map<String, Object> event = new HashMap<String, Object>();
        Long duration = getDuration() == C.TIME_UNSET ? null : (1000 * getDuration());
        bufferedPosition = player != null ? player.getBufferedPosition() : 0L;
        event.put("processingState", processingState.ordinal());
        event.put("updatePosition", 1000 * updatePosition);
        event.put("updateTime", updateTime);
        event.put("bufferedPosition", 1000 * Math.max(updatePosition, bufferedPosition));
        event.put("icyMetadata", collectIcyMetadata());
        event.put("duration", duration);
        event.put("currentIndex", currentIndex);
        event.put("androidAudioSessionId", audioSessionId);
        event.put("errorCode", errorCode);
        event.put("errorMessage", errorMessage);
        return event;
    }

    // Broadcast the pending playback event if it was set.
    private void broadcastPendingPlaybackEvent() {
        if (pendingPlaybackEvent != null) {
            eventChannel.success(pendingPlaybackEvent);
            pendingPlaybackEvent = null;
        }
    }

    // Set a pending playback event that should be broadcast at
    // a later time. If we're in a Flutter method call, it will
    // be broadcast just before that method call returns. If
    // we're in an asynchronous callback, it is up to the caller
    // to eventually broadcast that event via
    // broadcastPendingPlaybackEvent.
    //
    // If this is called multiple times before
    // broadcastPendingPlaybackEvent, only the last event is
    // broadcast.
    private void enqueuePlaybackEvent() {
        pendingPlaybackEvent = createPlaybackEvent();
    }

    // Broadcasts a new event immediately.
    private void broadcastImmediatePlaybackEvent() {
        enqueuePlaybackEvent();
        broadcastPendingPlaybackEvent();
    }

    private Map<String, Object> collectIcyMetadata() {
        final Map<String, Object> icyData = new HashMap<>();
        if (icyInfo != null) {
            final Map<String, String> info = new HashMap<>();
            info.put("title", icyInfo.title);
            info.put("url", icyInfo.url);
            icyData.put("info", info);
        }
        if (icyHeaders != null) {
            final Map<String, Object> headers = new HashMap<>();
            headers.put("bitrate", icyHeaders.bitrate);
            headers.put("genre", icyHeaders.genre);
            headers.put("name", icyHeaders.name);
            headers.put("metadataInterval", icyHeaders.metadataInterval);
            headers.put("url", icyHeaders.url);
            headers.put("isPublic", icyHeaders.isPublic);
            icyData.put("headers", headers);
        }
        return icyData;
    }

    private long getCurrentPosition() {
        if (processingState == ProcessingState.idle || processingState == ProcessingState.loading) {
            long pos = player.getCurrentPosition();
            if (pos < 0) pos = 0;
            return pos;
        } else if (seekPos != null && seekPos != C.TIME_UNSET) {
            return seekPos;
        } else {
            return player.getCurrentPosition();
        }
    }

    private long getDuration() {
        if (processingState == ProcessingState.idle || processingState == ProcessingState.loading || player == null) {
            return C.TIME_UNSET;
        } else {
            return player.getDuration();
        }
    }

    private void sendError(int errorCode, String errorMsg, Object details) {
        sendError(errorCode, errorMsg, details, true);
    }

    private void sendError(int errorCode, String errorMsg, Object details, boolean switchToIdle) {
        final Result pending = prepareResult;
        prepareResult = null;
        try {
            eventChannel.error(String.valueOf(errorCode), errorMsg, details);
            this.errorCode = errorCode;
            this.errorMessage = errorMsg;
            if (switchToIdle) {
                processingState = ProcessingState.idle;
            }
            broadcastImmediatePlaybackEvent();
        } finally {
            if (pending != null) pending.error(String.valueOf(errorCode), errorMsg, details);
        }
    }

    private String getLowerCaseExtension(Uri uri) {
        // Until ExoPlayer provides automatic detection of media source types, we
        // rely on the file extension. When this is absent, as a temporary
        // workaround we allow the app to supply a fake extension in the URL
        // fragment. e.g.  https://somewhere.com/somestream?x=etc#.m3u8
        String fragment = uri.getFragment();
        String filename = fragment != null && fragment.contains(".") ? fragment : uri.getPath();
        return filename.replaceAll("^.*\\.", "").toLowerCase();
    }

    public void play(Result result) {
        if (player.getPlayWhenReady()) {
            result.success(new HashMap<String, Object>());
            return;
        }
        if (playResult != null) {
            playResult.success(new HashMap<String, Object>());
        }
        playResult = result;
        player.setPlayWhenReady(true);
        updatePosition();
        if (processingState == ProcessingState.completed && playResult != null) {
            playResult.success(new HashMap<String, Object>());
            playResult = null;
        }
    }

    public void pause() {
        if (!player.getPlayWhenReady()) return;
        player.setPlayWhenReady(false);
        updatePosition();
        enqueuePlaybackEvent();
        if (playResult != null) {
            playResult.success(new HashMap<String, Object>());
            playResult = null;
        }
    }

    public void setVolume(final float volume) {
        if (volume != 1) requireMusicPcm();
        player.setVolume(volume);
    }

    public void setSpeed(final float speed) {
        PlaybackParameters params = player.getPlaybackParameters();
        if (params.speed == speed) return;
        player.setPlaybackParameters(new PlaybackParameters(speed, params.pitch));
        if (player.getPlayWhenReady())
            updatePosition();
        enqueuePlaybackEvent();
    }

    public void setPitch(final float pitch) {
        PlaybackParameters params = player.getPlaybackParameters();
        if (params.pitch == pitch) return;
        if (pitch != 1) requireMusicPcm();
        player.setPlaybackParameters(new PlaybackParameters(params.speed, pitch));
        enqueuePlaybackEvent();
    }

    public void setSkipSilenceEnabled(final boolean enabled) {
        if (enabled) requireMusicPcm();
        player.setSkipSilenceEnabled(enabled);
    }

    public void setLoopMode(final int mode) {
        player.setRepeatMode(mode);
    }

    public void setShuffleModeEnabled(final boolean enabled) {
        player.setShuffleModeEnabled(enabled);
    }

    public void seek(final long position, final Integer index, final Result result) {
        if (processingState == ProcessingState.idle || processingState == ProcessingState.loading) {
            result.success(new HashMap<String, Object>());
            return;
        }
        completeSeek();
        seekPos = position;
        seekResult = result;
        try {
            int windowIndex = index != null ? index : player.getCurrentMediaItemIndex();
            player.seekTo(windowIndex, position);
            // Media3 can ignore a seek without changing its playback state.
            final int state = player.getPlaybackState();
            if (state == Player.STATE_READY || state == Player.STATE_ENDED) completeSeek();
        } catch (RuntimeException e) {
            takeSeekResult();
            throw e;
        }
    }

    public void dispose() {
        preparedAlbumSnapshot = null;
        if (disposed) return;
        disposed = true;
        try {
            methodChannel.setMethodCallHandler(null);
            finishPendingRequests();
        } finally {
            try {
                releaseDecoder();
            } finally {
                closeEventChannels();
            }
        }
    }

    private void finishPendingRequests() {
        try {
            completeSeek();
        } finally {
            try {
                if (prepareResult != null || processingState == ProcessingState.loading) {
                    abortExistingConnection(true);
                }
            } finally {
                final Result pending = playResult;
                playResult = null;
                if (pending != null) pending.success(Collections.emptyMap());
            }
        }
    }

    private void closeEventChannels() {
        // ConcatenatingMediaSource also uses this Handler for method replies.
        handler.removeCallbacks(bufferWatcher);
        handler.removeCallbacks(reportPosition);
        try {
            eventChannel.dispose();
        } finally {
            dataEventChannel.dispose();
        }
    }

    private void releaseDecoder() {
        opening = null;
        mediaSources.clear();
        progressiveSources.clear();
        try {
            clearAudioEffects();
        } finally {
            if (player != null) {
                final ExoPlayer decoder = player;
                decoder.removeListener(this);
                player = null;
                decoder.release();
                processingState = ProcessingState.idle;
                broadcastImmediatePlaybackEvent();
            }
        }
    }

    private void abortExistingConnection(boolean switchToIdle) {
        sendError(ERROR_ABORT, "Connection aborted", null, switchToIdle);
    }

    // Dart can't distinguish between int sizes so
    // Flutter may send us a Long or an Integer
    // depending on the number of bits required to
    // represent it.
    public static Long getLong(Object o) {
        return (o == null || o instanceof Long) ? (Long)o : Long.valueOf(((Integer)o).intValue());
    }

    @SuppressWarnings("unchecked")
    static <T> T mapGet(Object o, String key) {
        if (o instanceof Map) {
            return (T) ((Map<?, ?>)o).get(key);
        } else {
            return null;
        }
    }

    static Map<String, Object> mapOf(Object... args) {
        Map<String, Object> map = new HashMap<>();
        for (int i = 0; i < args.length; i += 2) {
            map.put((String)args[i], args[i + 1]);
        }
        return map;
    }

    static Map<String, String> castToStringMap(Map<?, ?> map) {
        if (map == null) return null;
        Map<String, String> map2 = new HashMap<>();
        for (Object key : map.keySet()) {
            map2.put((String)key, (String)map.get(key));
        }
        return map2;
    }

    enum ProcessingState {
        idle,
        loading,
        buffering,
        ready,
        completed
    }

    private final Runnable reportPosition = () -> {
        if (!disposed && updatePositionIfChanged()) broadcastImmediatePlaybackEvent();
    };

    public class ObserverRenderer extends NoSampleRenderer {
        private long lastPosUs = 0L;
        private int consecutivePosCount = 0;

        @Override
        public void render(long positionUs, long elapsedRealtimeUs) {
            if (positionUs == lastPosUs) {
                consecutivePosCount++;
            } else {
                if (consecutivePosCount >= 3) {
                    handler.post(reportPosition);
                }
                consecutivePosCount = 0;
            }
            lastPosUs = positionUs;
        }

        @Override
        public String getName() {
            return "ObserverRenderer";
        }
    }
}
