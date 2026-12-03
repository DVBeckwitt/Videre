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

## Initial build and checks

The pinned Flutter validator passed formatting, configured static analysis,
and the offline suite (6,680 passed, six skipped). The three Android JVM test
targets passed 463 tests in total. An in-place update preserved app data.
The installed x86_64 profile APK's SHA-256 matched
`7035f0197bfc62e99ad3fe522a75ad0b32e6572401b0bac80b1804cd77099950`.
Live Invidious integration under Nix and physical-device audio were outside
these checks. The emulator network measurements used controlled fixture
servers.

## 1.22.61 Beta 1 regression pass

Request-level tests reproduced an account change when reopening a bookmark
whose playlist had no visibility flag. The bookmark now keeps the original
account. Removing that account produces an error before any request goes to
a different instance.

Player regressions covered local video clips with positive and negative
offsets, a crossfade muted before a pause, and an unavailable upload with no
matching alternate. Retrying that upload requests fresh metadata. A chooser
test kept its Back prompt open during a refresh and saved the draft after
discovery finished.

The pinned validator passed formatting, configured analysis and the offline
suite (6,686 passed, six skipped). The three Android JVM suites passed 464
tests. All four Media3 range tests passed on the persistent Android 16
emulator, including resuming inside a valid short final slice. The profile
APKs for ARMv7, ARM64 and x86_64 contained the corresponding native libraries
and reported version `1.22.61-beta.1`, Android build `60983`.

The installed x86_64 beta profile APK had SHA-256
`4cc2ffa7da594fd4e9bb718235e13eee7427967f9fcabd04f308b3ec7a9f138c`.
With profile default A and Music first choice B, B served the chart, song
metadata and audio. A Back gesture retained an edited draft, Discard restored
the saved value, and toolbar Back followed by Save persisted across relaunch.
A separate per-account check held the backend-list request for over five
seconds. The open confirmation enabled Save as soon as discovery completed.
Choosing Discard preserved the prior backend.
A deliberately expired media URL continued to return HTTP 404. After Retry,
the server received a fresh metadata request and the app buffered the new URL.
Android reported both songs in sequence while asleep. The recording contained
the second song's advancing audio markers before the display woke.

In the interrupted crossfade, the incoming song reached about 7.19 seconds
before pause and continued at about 7.31 seconds after handoff. The recording
showed no repeated opening. The interval between those two measurements did
not establish sample-perfect continuity.

The 30 fps paired-video fixture held frame 7.567 seconds while paused.
Resumed audio matched the source at 7.568–7.573 seconds. Median picture lag
was 27 ms before seeking and 84 ms afterward. The largest measured lag after
seeking was 0.83 seconds and fell below 0.10 seconds in about five seconds.
These measurements used the emulator's virtual audio output.

The release notes disclose the post-seek delay. After that documentation
change the x86_64 profile APK had SHA-256
`9b6933fed468a82834cb4fb08c8243b5dc1e0dcbce49f26a70d1baaf5ea13e2d`.
All three rebuilt profile APKs contained the final release notes and the
native application library for their target architecture.

### Playlist version selection

Later beta builds used a three-song Music playlist and a fourth fixture for
a matching upload. Each playable recording had distinct audio markers. The
middle song returned HTTP 410 with a short JSON response identifying the video
as unavailable. The first build stopped at that song because the Android
media error classifier recognized only the plain-text form of this response.

With the corrected classifier and **Skip to the next song**, captured audio
went from the first song to the third while the screen was off. The first
song's final marker ended at 33.51 seconds and the third song became audible
at 42.08 seconds. The server received no audio-version search until the tester
returned to the middle song and tapped **Find another version**.

With **Find and play another version**, the server received a recording search
for the unavailable song and served the matching upload. Captured audio
contained the first song, the replacement, and then the third song. Automated
regressions additionally covered an all-unavailable queue, duplicates,
explicit row selection, profile or account changes during a write, and a
candidate that reported ready without actually advancing.

On the final APK, a playlist with three unavailable songs tried each in order
and stopped on the last. It made no further fixture requests during a
59-second observation. Tapping **Retry** requested only the last song.

After an in-place update and a process restart, the test selected the same
entry in the saved playlist with new matching results disabled. Videre
requested the replacement's details directly and its distinctive audio was
recorded. The original media URL received no retry. The installed final
x86_64 profile APK had SHA-256
`4926d0ff6a4149f299967ef480718a42b3eb2dfe5fb234a2c1022c10219ce837`.

The final pinned Flutter validator passed formatting, configured analysis
and 6,725 offline tests, with six skipped. The four Android JVM targets passed
467 tests. The feedback service passed 52 tests under the repository's
pinned Node version.
