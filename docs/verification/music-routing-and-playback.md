# Music routing and playback on Android

The fixes were tested against Videre 1.22.60 (`59225046`) on the existing
signed-in `Videre_NerdVPN_Test` emulator, Android 16, API 36, x86_64.
An isolated Videre profile used local Invidious fixtures with different
responses for the profile default and the Music first choice. A profile-mode
APK was installed over the existing app. The device recordings used the
[timecoded audio and video fixture](audio-loop.md).

## Music first choice and Back

The fixture profile used A as its current instance and B as its Music first
choice. **Music → Top charts → Worldwide → Play all** displayed B's
distinctive title. B received the chart, track details and AAC media request,
and Android reported an active audio track. For paired Music playback the
fixture also recorded requests for audio and picture on B. Separate request
tests covered a saved playlist becoming unlisted, changing the Music first
choice again, and retrying or reopening the playlist under its original
account.

In the activity editor, Android Back followed by **Keep editing** retained
the draft. **Discard** restored the saved choice. Toolbar Back followed by
**Save** persisted the new first choice across a force-stop and reopen.
Back left an unchanged editor directly. The test restored the original
choice and backup order. In the separate per-account backend dialog, Android
Back after changing a backend showed the same three choices. **Discard**
retained the original **Server default** setting.

## Paired Music video

The Music picture uses a separate, muted video decoder. The regression tests
covered opening the picture while audio was already playing, pausing while
the picture initialized, changing position while a clock read was pending,
and receiving delayed Android position replies. They checked the actual
seek or speed command sent to the video renderer. A delayed reply with both
clocks aligned did not trigger a corrective seek.

On the emulator, the test compared the song's audible markers with the
time visible inside the video. The diagnostic build was tested with both
the original 1 fps clock and a 30 fps moving marker. With scrcpy's
`output` capture, the 30 fps Music picture measured about 0.26 seconds
late at startup. With Android playback capture and audio duplication,
the Music picture measured about 0.69 seconds early. The emulator console's
independent WebM had video but silent audio under the AVD's normal
`-no-audio` configuration.

The measured offset depends on the recording path. Lip sync as heard through
a phone speaker or Bluetooth headphones remains unverified. Videre uses the
decoder clocks to align the picture.

After the fix to the initial video position, the 30 fps test used the same
recording path and clip in Music and Watch. Negative values mean the picture
appeared before the matching tone. The median Music offsets were −40 ms
before seeking (98 matched frames) and −18 ms after seeking (241 matched
frames). The Watch control measured −7 ms and −30 ms respectively. These
medians describe the tested playback intervals. Individual frames varied.
The frame held while paused showed 7.833 s. Matching the resumed audio
samples against the original recording put the song at 7.800 s, a difference
of one 30 fps frame.

A repeat run measured a 22 ms difference between the paused frame and the
first resumed audio. While playing, median offsets were −8 ms before the
seek and +76 ms afterward. This run included a brief post-seek transient.
The picture reached 0.78 s late, then returned to about 0.02 s late within
five seconds. The repeated runs showed recovery with differing peak offsets.

## Queue preparation and locked playback

The test server returned HTTP 403 for the next song's audio while its details
remained available. The queue row showed **Couldn’t buffer the start of this
song**. After the server allowed the stream, **Prepare upcoming songs** changed
the same row to **Start buffered**. The first song remained selected.

During a natural transition, Android reported the first song playing with
the display asleep, then the second song playing while still asleep. The
recording contained the second song's distinct audible markers before the
device woke. The fixture used a network connection, as a buffered opening
alone does not guarantee offline playback of the whole song.

## Repeated audio

The Android Media3 range tests exercised a decoder resuming partway through
a URL-addressed audio slice. The server first returned bytes from the wrong
part of the full recording. The player retried the same requested slice and
read the expected bytes. All three device tests in
`MediaRangePlaybackDeviceTest` passed.

Separate Flutter regressions interrupted an audible crossfade using Pause,
audio ducking, and loss of audio focus. An Android capture also reproduced a
rewind at the end-of-track handoff. The incoming song played part of its
opening before the pause, then repeated those markers when the outgoing song
finished. The fix retains the confirmed position for that queue occurrence
and recording. The tests covered a retained decoder, a replacement decoder,
and an explicit user seek superseding the remembered position.

On an ordinary pause the final change keeps the already-buffered incoming
decoder paused through the handoff. This avoids flushing it and seeking
back to a reported position. If Android takes audio focus and that decoder
must be released, Videre uses its last confirmed position when opening the
same queue occurrence again.

In the final APK recording, the incoming song reached marker 65 before
the pause. At the handoff, the same Android audio track produced marker 66
and advanced through 86. The sampled opening did not repeat.

## Build and checks

The pinned Flutter validator passed formatting, configured static analysis,
and the offline suite (6,680 passed, six skipped). The three Android JVM test
targets passed 463 tests in total. An in-place update preserved app data.
The installed x86_64 profile APK's SHA-256 matched
`7035f0197bfc62e99ad3fe522a75ad0b32e6572401b0bac80b1804cd77099950`.
Live Invidious integration under Nix and physical-device audio were outside
these checks. The emulator network measurements used controlled fixture
servers.
