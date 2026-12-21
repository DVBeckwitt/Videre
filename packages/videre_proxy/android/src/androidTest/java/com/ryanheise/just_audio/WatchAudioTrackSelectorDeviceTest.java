package com.ryanheise.just_audio;

import androidx.media3.common.C;
import androidx.media3.common.Format;
import androidx.media3.common.MimeTypes;
import androidx.media3.common.TrackGroup;
import androidx.media3.common.Tracks;
import androidx.media3.exoplayer.ExoPlaybackException;
import androidx.media3.exoplayer.source.TrackGroupArray;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import org.junit.Test;
import org.junit.runner.RunWith;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertSame;
import static org.junit.Assert.assertThrows;

@RunWith(AndroidJUnit4.class)
public class WatchAudioTrackSelectorDeviceTest {
    private static TrackGroup audio(String id, String language, String label) {
        return new TrackGroup(id, new Format.Builder()
                .setSampleMimeType(MimeTypes.AUDIO_AAC)
                .setLanguage(language)
                .setLabel(label).build());
    }

    private static WatchAudioTrackSelector.Preference preference(String language, String label) {
        final Map<String, String> values = new HashMap<>();
        values.put("id", "fixture");
        values.put("preferredAudioLanguage", language);
        values.put("preferredAudioLabel", label);
        return new WatchAudioTrackSelector.Preference(values);
    }

    private static TrackGroup track(String id, String mimeType) {
        return new TrackGroup(id, new Format.Builder().setSampleMimeType(mimeType).build());
    }

    private static Tracks tracks(TrackGroupArray groups, TrackGroup... chosen) {
        final List<Tracks.Group> tracks = new ArrayList<>();
        final List<TrackGroup> selected = Arrays.asList(chosen);
        for (int i = 0; i < groups.length; i++) {
            final TrackGroup group = groups.get(i);
            tracks.add(new Tracks.Group(group, false,
                    new int[]{C.FORMAT_HANDLED}, new boolean[]{selected.contains(group)}));
        }
        return new Tracks(tracks);
    }

    @Test public void separateHlsAudioOmitsEmbeddedMainVariantTracks() {
        final TrackGroup video = track("main", MimeTypes.VIDEO_H264);
        final TrackGroup videoMetadata = track("main:id3", MimeTypes.APPLICATION_ID3);
        final TrackGroup captions = track("main:cc:0", MimeTypes.APPLICATION_CEA608);
        final TrackGroup soundtrack = audio("audio:English", "en", "English");
        final TrackGroup audioMetadata = track("audio:English:muxed:0", MimeTypes.APPLICATION_ID3);
        final TrackGroupArray groups = new TrackGroupArray(video, videoMetadata, captions, soundtrack, audioMetadata);
        final TrackGroupArray eligible = WatchAudioTrackSelector.withoutUnusedHlsVariantTracks(groups,
                tracks(groups, soundtrack, videoMetadata, captions));
        assertEquals(3, eligible.length);
        assertSame(video, eligible.get(0));
        assertSame(soundtrack, eligible.get(1));
        assertSame(audioMetadata, eligible.get(2));
    }

    @Test public void selectedMuxedHlsAudioPreservesItsMainVariantMetadata() {
        final TrackGroup video = track("main", MimeTypes.VIDEO_H264);
        final TrackGroup muxedAudio = audio("main:audio", "en", "English");
        final TrackGroup metadata = track("main:id3", MimeTypes.APPLICATION_ID3);
        final TrackGroup alternate = audio("audio:Spanish", "es", "Spanish");
        final TrackGroupArray groups = new TrackGroupArray(video, muxedAudio, metadata, alternate);
        assertSame(groups, WatchAudioTrackSelector.withoutUnusedHlsVariantTracks(groups,
                tracks(groups, muxedAudio, metadata)));
    }

    @Test public void audioOnlyHlsPreservesInBandMetadata() {
        final TrackGroup audio = audio("main", null, null);
        final TrackGroup metadata = track("main:id3", MimeTypes.APPLICATION_ID3);
        final TrackGroupArray groups = new TrackGroupArray(audio, metadata);
        assertSame(groups, WatchAudioTrackSelector.withoutUnusedHlsVariantTracks(groups,
                tracks(groups, audio, metadata)));
    }

    @Test public void alreadyDisabledMainVariantDoesNotNeedReselection() {
        final TrackGroup video = track("main", MimeTypes.VIDEO_H264);
        final TrackGroup videoMetadata = track("main:muxed:0", MimeTypes.APPLICATION_ID3);
        final TrackGroup soundtrack = audio("audio:English", "en", "English");
        final TrackGroup metadata = track("audio:English:muxed:0", MimeTypes.APPLICATION_ID3);
        final TrackGroupArray groups = new TrackGroupArray(video, videoMetadata, soundtrack, metadata);
        assertSame(groups, WatchAudioTrackSelector.withoutUnusedHlsVariantTracks(groups,
                tracks(groups, soundtrack, metadata)));
    }

    @Test public void exactAudioLabelDisambiguatesMatchingLanguage() throws ExoPlaybackException {
        final TrackGroup original = audio("1", "en", "Original");
        final TrackGroup description = audio("2", "en", "Description");
        final TrackGroup spanish = audio("3", "es", "Spanish");
        final TrackGroup video = new TrackGroup("4", new Format.Builder()
                .setSampleMimeType(MimeTypes.VIDEO_H264).build());
        final TrackGroupArray groups = new TrackGroupArray(original, description, spanish, video);
        final TrackGroupArray eligible = WatchAudioTrackSelector.eligibleGroups(groups, preference("en", "description"));
        assertEquals(2, eligible.length);
        assertSame(description, eligible.get(0));
        assertSame(video, eligible.get(1));
    }

    @Test public void exactAdaptationIdDistinguishesUnlabelledFrenchVariants() throws ExoPlaybackException {
        final TrackGroup dub = audio("31", "en", null);
        final TrackGroup stable = audio("32", "fr", null);
        final TrackGroup original = audio("33", "fr", null);
        final TrackGroup video = track("34", MimeTypes.VIDEO_H264);
        final TrackGroupArray groups = new TrackGroupArray(dub, stable, original, video);
        final Map<String, String> values = new HashMap<>();
        values.put("id", "fixture");
        values.put("preferredAudioLanguage", "fr");
        values.put("preferredAudioAdaptationSetId", "33");
        final TrackGroupArray eligible = WatchAudioTrackSelector.eligibleGroups(
                groups, new WatchAudioTrackSelector.Preference(values));
        assertEquals(2, eligible.length);
        assertSame(original, eligible.get(0));
        assertSame(video, eligible.get(1));

        values.put("preferredAudioAdaptationSetId", "31");
        assertThrows(ExoPlaybackException.class,
                () -> WatchAudioTrackSelector.eligibleGroups(
                        groups, new WatchAudioTrackSelector.Preference(values)));
        values.put("preferredAudioAdaptationSetId", "removed");
        assertThrows(ExoPlaybackException.class,
                () -> WatchAudioTrackSelector.eligibleGroups(
                        groups, new WatchAudioTrackSelector.Preference(values)));
    }

    @Test public void uniqueUnlabeledLanguageCanPreserveRequestedTrack() throws ExoPlaybackException {
        final TrackGroup original = audio("1", "en", null);
        final TrackGroup spanish = audio("2", "es", null);
        final TrackGroupArray groups = new TrackGroupArray(original, spanish);
        final TrackGroupArray eligible = WatchAudioTrackSelector.eligibleGroups(groups, preference("es", "Spanish"));
        assertEquals(1, eligible.length);
        assertSame(spanish, eligible.get(0));
    }

    @Test public void defaultManifestKeepsNativeTrackCandidates() throws ExoPlaybackException {
        final TrackGroupArray groups = new TrackGroupArray(audio("1", "en", "Original"), audio("2", "es", "Spanish"));
        assertSame(groups, WatchAudioTrackSelector.eligibleGroups(groups, preference("", "")));
    }

    @Test public void missingLabelDoesNotAdmitAnotherSameLanguageVariant() {
        final TrackGroupArray groups = new TrackGroupArray(audio("1", "en", "Original"), audio("2", "en", "Description"));
        assertThrows(ExoPlaybackException.class,
                () -> WatchAudioTrackSelector.eligibleGroups(groups, preference("en", "Dubbed")));
        assertThrows(ExoPlaybackException.class,
                () -> WatchAudioTrackSelector.eligibleGroups(groups, preference("en", "")));
    }
}
