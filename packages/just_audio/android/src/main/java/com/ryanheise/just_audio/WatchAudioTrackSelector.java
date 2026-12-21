package com.ryanheise.just_audio;

import android.content.Context;
import androidx.media3.common.AudioAttributes;
import androidx.media3.common.C;
import androidx.media3.common.Format;
import androidx.media3.common.Label;
import androidx.media3.common.MediaItem;
import androidx.media3.common.MimeTypes;
import androidx.media3.common.PlaybackException;
import androidx.media3.common.Timeline;
import androidx.media3.common.TrackGroup;
import androidx.media3.common.TrackSelectionParameters;
import androidx.media3.common.Tracks;
import androidx.media3.common.util.Util;
import androidx.media3.exoplayer.ExoPlaybackException;
import androidx.media3.exoplayer.RendererCapabilities;
import androidx.media3.exoplayer.source.MediaSource.MediaPeriodId;
import androidx.media3.exoplayer.source.TrackGroupArray;
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector;
import androidx.media3.exoplayer.trackselection.TrackSelector;
import androidx.media3.exoplayer.trackselection.TrackSelectorResult;
import androidx.media3.exoplayer.upstream.BandwidthMeter;
import java.io.IOException;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/** Restricts adaptive audio playback to its source's track before sample selection. */
final class WatchAudioTrackSelector extends TrackSelector {
    static final class Preference {
        final String sourceId;
        final String language;
        final String label;
        final String adaptationSetId;

        Preference(Map<?, ?> source) {
            sourceId = (String) source.get("id");
            language = normalizeLanguage((String) source.get("preferredAudioLanguage"));
            label = normalizeLabel((String) source.get("preferredAudioLabel"));
            adaptationSetId = (String) source.get("preferredAudioAdaptationSetId");
        }
    }

    private final DefaultTrackSelector delegate;

    WatchAudioTrackSelector(Context context) {
        delegate = new DefaultTrackSelector(context, new TrackSelectionParameters.Builder(context)
                .setTrackTypeDisabled(C.TRACK_TYPE_VIDEO, true).build());
    }

    @Override public void init(InvalidationListener listener, BandwidthMeter bandwidthMeter) {
        super.init(listener, bandwidthMeter);
        delegate.init(listener, bandwidthMeter);
    }

    @Override public void release() {
        delegate.release();
        super.release();
    }

    @Override public boolean isSetParametersSupported() {
        return delegate.isSetParametersSupported();
    }

    @Override public TrackSelectionParameters getParameters() {
        return delegate.getParameters();
    }

    @Override public void setParameters(TrackSelectionParameters parameters) {
        delegate.setParameters(parameters.buildUpon()
                .setTrackTypeDisabled(C.TRACK_TYPE_VIDEO, true).build());
    }

    @Override public void setAudioAttributes(AudioAttributes attributes) {
        delegate.setAudioAttributes(attributes);
    }

    @Override public RendererCapabilities.Listener getRendererCapabilitiesListener() {
        return delegate.getRendererCapabilitiesListener();
    }

    @Override public void onSelectionActivated(Object info) {
        delegate.onSelectionActivated(info);
    }

    @Override public TrackSelectorResult selectTracks(RendererCapabilities[] rendererCapabilities,
            TrackGroupArray groups, MediaPeriodId mediaPeriodId, Timeline timeline) throws ExoPlaybackException {
        final Timeline.Period period = timeline.getPeriodByUid(mediaPeriodId.periodUid, new Timeline.Period());
        final MediaItem item = timeline.getWindow(period.windowIndex, new Timeline.Window()).mediaItem;
        final Object tag = item.localConfiguration == null ? null : item.localConfiguration.tag;
        final Preference preference = tag instanceof Preference ? (Preference) tag : null;
        final TrackGroupArray eligible = preference == null ? groups : eligibleGroups(groups, preference);
        TrackSelectorResult result = delegate.selectTracks(rendererCapabilities, eligible, mediaPeriodId, timeline);
        if (preference != null && MimeTypes.APPLICATION_M3U8.equals(item.localConfiguration.mimeType)) {
            final TrackGroupArray hlsGroups = withoutUnusedHlsVariantTracks(eligible, result.tracks);
            if (hlsGroups != eligible) {
                result = delegate.selectTracks(rendererCapabilities, hlsGroups, mediaPeriodId, timeline);
            }
        }
        if (preference != null && !result.tracks.isTypeSelected(C.TRACK_TYPE_AUDIO)) {
            throw unavailableTrack();
        }
        return result;
    }

    static TrackGroupArray eligibleGroups(TrackGroupArray groups, Preference preference) throws ExoPlaybackException {
        if (preference.adaptationSetId != null) {
            final List<TrackGroup> eligible = new ArrayList<>();
            int matches = 0;
            for (int i = 0; i < groups.length; i++) {
                final TrackGroup group = groups.get(i);
                if (group.type != C.TRACK_TYPE_AUDIO) {
                    eligible.add(group);
                } else if (preference.adaptationSetId.equals(group.id)
                        && matchesLanguage(group, preference.language, true)) {
                    eligible.add(group);
                    matches++;
                }
            }
            if (matches != 1) throw unavailableTrack();
            return new TrackGroupArray(eligible.toArray(new TrackGroup[0]));
        }
        if (preference.language == null && preference.label == null) return groups;

        final List<TrackGroup> languageMatches = new ArrayList<>();
        final List<TrackGroup> labelMatches = new ArrayList<>();
        for (int i = 0; i < groups.length; i++) {
            final TrackGroup group = groups.get(i);
            if (group.type != C.TRACK_TYPE_AUDIO) continue;
            final boolean languageMatchesAll = matchesLanguage(group, preference.language, false);
            if (languageMatchesAll && preference.language != null) languageMatches.add(group);
            if (preference.label != null && matchesLabel(group, preference.label)
                    && matchesLanguage(group, preference.language, true)) {
                labelMatches.add(group);
            }
        }

        // A DASH track may have several representations, and HLS may offer the
        // same named track in several codec groups. Keep those groups eligible
        // for Media3's normal adaptive selection, but reject ambiguous variants.
        final List<TrackGroup> matches;
        if (!labelMatches.isEmpty() && sameLanguage(labelMatches)) {
            matches = labelMatches;
        } else if (preference.label == null && (languageMatches.size() == 1
                || sameNamedTrack(languageMatches))) {
            matches = languageMatches;
        } else if (languageMatches.size() == 1 && hasNoLabels(languageMatches.get(0))) {
            // Some providers advertise a language but omit its display label.
            // There must be only one candidate group for this language.
            matches = languageMatches;
        } else {
            throw unavailableTrack();
        }
        if (matches.isEmpty()) throw unavailableTrack();
        final List<TrackGroup> filtered = new ArrayList<>();
        for (int i = 0; i < groups.length; i++) {
            final TrackGroup group = groups.get(i);
            if (group.type != C.TRACK_TYPE_AUDIO || matches.contains(group)) filtered.add(group);
        }
        return new TrackGroupArray(filtered.toArray(new TrackGroup[0]));
    }

    /** Media3 1.5.1 identifies its HLS variant wrapper as "main" and URI-backed
     * alternate audio wrappers as "audio:" plus their rendition name. Its
     * optional ID3/caption groups can keep the main video wrapper loading even
     * when video rendering is disabled. Suppress only those embedded groups
     * when the actual audio selection belongs to a different wrapper. */
    static TrackGroupArray withoutUnusedHlsVariantTracks(TrackGroupArray groups, Tracks tracks) {
        boolean separateAudioSelected = false;
        boolean mainVideo = false;
        boolean mainEmbeddedTrackSelected = false;
        for (Tracks.Group selected : tracks.getGroups()) {
            final TrackGroup group = selected.getMediaTrackGroup();
            final boolean main = isHlsMainGroup(group);
            mainVideo |= main && group.type == C.TRACK_TYPE_VIDEO;
            if (!selected.isSelected()) continue;
            if (group.type == C.TRACK_TYPE_AUDIO) {
                if (!group.id.startsWith("audio:")) return groups;
                separateAudioSelected = true;
            } else if (main && group.type != C.TRACK_TYPE_VIDEO) {
                mainEmbeddedTrackSelected = true;
            }
        }
        if (!separateAudioSelected || !mainVideo || !mainEmbeddedTrackSelected) return groups;
        final List<TrackGroup> filtered = new ArrayList<>();
        for (int i = 0; i < groups.length; i++) {
            final TrackGroup group = groups.get(i);
            if (!isHlsMainGroup(group) || group.type == C.TRACK_TYPE_AUDIO || group.type == C.TRACK_TYPE_VIDEO) {
                filtered.add(group);
            }
        }
        return new TrackGroupArray(filtered.toArray(new TrackGroup[0]));
    }

    private static boolean isHlsMainGroup(TrackGroup group) {
        return group.id.equals("main") || group.id.startsWith("main:");
    }

    private static String normalizeLanguage(String language) {
        if (language == null || language.trim().isEmpty()) return null;
        final String normalized = Util.normalizeLanguageCode(language.trim());
        return "und".equals(normalized) ? null : normalized;
    }

    private static String normalizeLabel(String label) {
        return label == null || label.trim().isEmpty() ? null : label.trim().toLowerCase(Locale.ROOT);
    }

    private static boolean matchesLanguage(TrackGroup group, String preferred, boolean allowUnknown) {
        if (preferred == null) return true;
        for (int i = 0; i < group.length; i++) {
            final String language = normalizeLanguage(group.getFormat(i).language);
            if (language == null && allowUnknown) continue;
            if (language == null || !(language.equals(preferred) || language.startsWith(preferred + "-")
                    || preferred.startsWith(language + "-"))) return false;
        }
        return true;
    }

    private static boolean matchesLabel(TrackGroup group, String preferred) {
        for (int i = 0; i < group.length; i++) {
            final Format format = group.getFormat(i);
            boolean found = preferred.equals(normalizeLabel(format.label));
            for (Label label : format.labels) {
                found |= preferred.equals(normalizeLabel(label.value));
            }
            if (!found) return false;
        }
        return true;
    }

    private static boolean hasNoLabels(TrackGroup group) {
        for (int i = 0; i < group.length; i++) {
            final Format format = group.getFormat(i);
            if (normalizeLabel(format.label) != null) return false;
            for (Label label : format.labels) {
                if (normalizeLabel(label.value) != null) return false;
            }
        }
        return true;
    }

    private static boolean sameLanguage(List<TrackGroup> groups) {
        if (groups.isEmpty()) return false;
        final String language = normalizeLanguage(groups.get(0).getFormat(0).language);
        for (TrackGroup group : groups) {
            for (int i = 0; i < group.length; i++) {
                if (!java.util.Objects.equals(language, normalizeLanguage(group.getFormat(i).language))) return false;
            }
        }
        return true;
    }

    private static boolean sameNamedTrack(List<TrackGroup> groups) {
        if (!sameLanguage(groups)) return false;
        final String label = normalizeLabel(groups.get(0).getFormat(0).label);
        if (label == null) return false;
        for (TrackGroup group : groups) {
            if (!matchesLabel(group, label)) return false;
        }
        return true;
    }

    private static ExoPlaybackException unavailableTrack() {
        return ExoPlaybackException.createForSource(new IOException("Requested manifest audio track is unavailable."),
                PlaybackException.ERROR_CODE_PARSING_MANIFEST_UNSUPPORTED);
    }
}
