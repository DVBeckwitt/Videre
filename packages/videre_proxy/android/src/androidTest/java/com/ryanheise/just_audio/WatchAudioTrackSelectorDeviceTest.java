package com.ryanheise.just_audio;

import androidx.media3.common.Format;
import androidx.media3.common.MimeTypes;
import androidx.media3.common.TrackGroup;
import androidx.media3.exoplayer.ExoPlaybackException;
import androidx.media3.exoplayer.source.TrackGroupArray;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import java.util.HashMap;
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
