# Android album boundaries

The Android QA APK came from `0f912b5c1b1cf4a801577361010e7ced0e771821` and used version code `610394`. Its SHA-256 was `aadd4802be1339514bc3cbd6b68f15315f4166caf773242c37c0d1f56add4544`. The isolated interests QA profile on `Videre_NerdVPN_Test` played all cases through the emulator's ordinary audio output.

## Measurement

[The capture tool](../../tools/check_gapless_album_capture.py) generates 48 kHz FLAC and LAME MP3 tracks from one continuous waveform split at sample 386,173. The FLAC split retains exact PCM. The first MP3 half carries 1,105 leading skip samples and 946 tail discard samples in FFprobe's decoded packet metadata. The managed-download fixture serves Opus source files with the same exact decoded sample counts. Videre downloaded those inputs and produced its default MP3 output.

The QA driver recorded Android playback losslessly with scrcpy using `--no-video --no-playback --no-control --audio-source=playback --audio-dup --audio-codec=flac`. The measurement compares 100 ms reference windows before and after the split. Three unsplit controls per local route each measured zero timing displacement and zero sustained silence. The permitted difference was fixed at one sample before scoring each split. A positive offset means the second reference window arrived late. The silence measurement separately counts output below 1% of the first reference window's RMS level using sliding one-millisecond RMS windows.

| Route | Prior QA build join offset | 610394 join offset | 610394 quiet samples |
| --- | ---: | ---: | ---: |
| Device library FLAC | +11,139 samples (232.0625 ms) | 0 samples | 0 |
| Device library LAME MP3 | +14,211 samples (296.0625 ms) | 0 samples in two runs | 0 |
| Videre-managed download, Opus converted to MP3 | — | 0 samples | 0 |

Android media session metadata advanced through `Half 1`, `Half 2`, and `Unsplit control` in order. Explicit Android Next selected `Half 2` once at the requested early boundary. Changing to Repeat Song during playback kept `Half 1` active through its end. When the next Device FLAC was temporarily unavailable, the first half retained zero displacement between anchors at 2.000 s and 7.925 s, and the queue skipped to `Unsplit control`. The fixture file was then restored.

## Network qualification

The first warmed AAC run made no further network requests for audio. Its boundary still contained 899 extra samples (18.729 ms), equal to the decoded tail padding measured offline for the first fixture half. The cold run added 28,547 samples (594.729 ms). AAC therefore uses the ordinary transition path.

The original warmed MPEG run reused cached media ranges but had a 25,475-sample gap (530.729 ms), compared with 29,571 samples (616.0625 ms) cold. The original cache did not register the exact decoder-confirmed MPEG Music catalog entry required by the album successor. The cache now registers eligible MPEG, and adjacent preparation rechecks the exact cached representation after its isolated decoder opens.

The retest APK came from `c70b120176dd9f368c0d73601a56f0080b99a9a1` with SHA-256 `7918dc178e0ae1b879a001604dbb10012842de39a5a9497a5def0f9060faddf9`. A fresh MPEG album served the same LAME fixture bytes as the Device MP3 controls. Both the first play with a fully warmed successor and the replay measured zero offset and zero quiet samples at the existing one-sample limit. The initial play fetched three audio bodies and the replay fetched none. Native receipts recorded matching 48 kHz mono formats with encoder delay 576 and encoder padding 1475, verified cache snapshot append, and an accepted automatic Media3 boundary on both runs. Device FLAC, Device MP3, and Videre-managed MP3 each repeated zero displacement and zero silence on the retest APK and had a corresponding native automatic boundary receipt.

The clock-exact WebM/Opus fixture also reached the exact cache format probe. FFprobe identified a pre-skip of 312 samples and final packet discard padding of 395 samples. Media3 exposed the pre-skip but reported zero encoder padding, so the experimental gate declined that successor. WebM/Opus continues through the ordinary transition path.

The isolated Android test `PlaybackCacheDeviceTest#albumSnapshotUsesCompleteBytesAndStillRevokesProfileReads` passed on the same emulator. It verified exact snapshot bytes and range reads without network requests, a miss after removing the underlying cache entry, and rejection of the existing snapshot after profile revocation.

The final source removes the experimental Opus gate and its format probe. The FLAC and MPEG eligibility and handoff paths exercised in the retest are the same. Physical audio devices were outside this measurement.
