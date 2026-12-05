# On device music dates and portrait fullscreen

The December 5, 2026 checks used the existing Android 16 (API 36) phone emulator and an isolated Videre test profile. The installed baseline was `1.22.62-beta.4+60990` at `df20d85d`.

## Music library

The fixture contained an ordinary Android-indexed audio file with a January 2019 modification date, a later private Videre Music download (**Storage QA A**), and a still later shared Videre Music download (**Storage QA B**). Both downloads were made through the Music screen. Android also indexed the shared file.

On the baseline build, **Date added → Descending** put B first, then the ordinary file, then A. The row for A displayed “Downloaded” without a date. Android's file information confirmed that A was saved after the ordinary file was indexed.

After an in-place upgrade, the tester downloaded a new shared song (**C**) and kept a cached song through **Keep as download** (**D**). To distinguish addition from modification, the tester set only C's file modification time to July 2021 and verified that its bytes, MediaStore ID, and added date stayed the same. **Date added → Descending** showed D, C, B, A, then the ordinary file. Each file appeared once. A carried the label **Estimated date added**.

**Date modified → Descending** showed D, B, A, C, then the ordinary file. Both ascending sorts gave the exact reverse of the corresponding descending order. Every real test file on this emulator had a modification time. Storage and widget tests supplied a genuinely undated provider response.

A cold restart retained **Date modified → Ascending**, its row order, and A's estimated date. File details showed **Estimated date added** for A. For C, the library row and the playing-song menu both showed December 5 as **Date added** and July 1 as **Date modified**.

The [library tests](../../test/music/on_device_music_downloads_test.dart), [sort tests](../../test/music/local_music_folder_test.dart), and [File details tests](../../test/music/music_track_details_test.dart) cover confirmed dates, labeled estimates, unknown dates in either sort direction, and verified duplicate files. The [download manager tests](../../test/downloads/download_manager_test.dart) exercise normal transfer and Keep cached. The [database tests](../../test/utils/sembast_database_test.dart) cover stable dates and redownloads.

## Video rotation

On the baseline build, an inline portrait video entered fullscreen in landscape and stayed fullscreen when the emulator rotated back to portrait. The queue stayed hidden and the same native audio track continued playing. Choosing fullscreen explicitly in portrait also kept it active through rotation.

The candidate played a controlled video through the ordinary Watch screen and used the emulator accelerometer to rotate. Both round trips kept the same process and Android audio track (121). Android reported the following playhead and window-inset measurements.

| Starting presentation | Playhead across the round trip | Portrait result |
| --- | --- | --- |
| Inline | 54.605 to 64.752 s | Video queue, status bar, and navigation bar visible |
| Explicit portrait fullscreen | 74.621 to 84.031 s | Video queue, status bar, and navigation bar hidden |

The [player session tests](../../test/player/playback_session_test.dart) cover both portrait round trips, an explicit exit, a cancelled drag, fullscreen first entered in landscape, and restoring the player from picture-in-picture.

## Build and checks

The pinned Flutter validator passed formatting, analysis, and 6,957 offline tests with six skips. All four Android JVM targets passed, covering 491 tests. The profile build produced ARM64, ARMv7, and x86_64 APKs. The tested x86_64 APK had SHA-256 `579c129718fc5f9df9fa865264beeae881ccb24e53a17d60d63833924d7a41ba`. Screen captures, accessibility row order, and Android media and window measurements are in the local `build/music-dates-portrait/` evidence directory.
