# Instance switching, companion selection and outgoing links

Tested on December 5, 2026 against Videre 1.22.62 Beta 2 (`31e913f7`). The reported private server and original video ID were unavailable. Controlled tests used the same recording on two distinguishable servers so the destination of each request could be asserted.

## Reproductions

| Action | Beta 2 | With the local changes |
| --- | --- | --- |
| Open a public Watch recording on A, receive HTTP 500, change the Video playback primary to B and tap Retry on the same screen | The page kept A as its original account and never requested the recording from B. | A received both initial failed attempts. After Retry, B received one metadata request and A received zero. Switching from a pinned A back to **Use current** with B selected also passed. |
| Retry a failed player after selecting B, or press Play on details already loaded from A | A manual companion choice could retry A twice. A prepared stream could also start on A. | All three player cases fetched metadata once from B and passed B's media URL to the player. Retry retained the queue entry and its 17-second position. |
| Request a ChocolateMoo companion using a previously saved address with a capitalized host, explicit default HTTPS port and trailing slash | The exact address check missed the companion override. The saved slash also produced a double slash in the API path. | US and EU accounts requested the correct metadata path with `companion=1` and then `companion=2` on retry. The fixture returned distinct stream URLs. |
| Share a video while using a private instance | The outgoing Invidious URL always contained the current instance address. | **Settings → Instances → Sharing instance** selects a base URL for outgoing links per profile. A timestamped share retained the configured host, port, path, video ID and `t=83`. Clearing it restored the current instance. |

**Controls.** The saved-account chooser already routed a newly opened video to B in Beta 2. A late response from A was rejected. A private-video placeholder kept its original account after changing the Video playback primary. Local and account-owned playlists continued to hide the public share action. Connection help now probes the account that reported a playback failure when it differs from the browsing account.

The request assertions and platform-channel checks are in the [Watch details tests](../../test/videos/state/video_test.dart), [player recovery tests](../../test/player/backend_playback_recovery_test.dart), [session-switch tests](../../test/app/session_switch_test.dart), [companion tests](../../test/network/backend_instance_cookie_test.dart), [connection-help tests](../../test/settings/connection_help_test.dart) and [share-sheet tests](../../test/utils/sharing_sheet_test.dart).

## Public ChocolateMoo check

Anonymous HTTPS requests for public recording `jNQXAC9IVRw` exercised the US and EU frontends. Each received four metadata requests, selecting companion 1 and 2 first with a preference cookie alone and then with the matching explicit API parameter. All eight returned HTTP 200 and advertised media on, or redirected to, the corresponding numbered operator host. All eight sampled audio range requests ended in HTTP 403 with HTML. This sample demonstrated correct routing on the deployed frontends and a separate media-delivery failure. The operator's video API uses one-based numbering for the explicit choice. [ChocolateMoo API change](https://github.com/chocolatemoo53/invidious/commit/ada831e92d1fb9e308835254309f251a52c121ba)

## Android playback

The [ChocolateMoo delivery follow-up](chocolatemoo53-eu.md#december-5-2026-media-delivery-check) records the failing public HTTP hops and live Android playback of the same recording. The instance-switch comparison below used controlled origins.

On the persistent Android 16 emulator (`Videre_NerdVPN_Test`, API 36), two controlled Invidious origins served the same listed recording. A returned HTTP 500 for video details. B returned valid metadata and playable media. The check opened the recording from Video search, used **Connection help → Choose instance** to set B as the Video playback primary with no backups, returned to the open error screen, and tapped **Retry**.

- Released Beta 2 made two initial requests to A, then stayed on the error after Retry. B received zero requests.
- In the patched build, the two initial requests still failed on A. After Retry, B returned HTTP 200. Playback advanced from 1,303 to 3,711 ms, and Android's audio output advanced from 67,972 to 189,924 frames on the same track. The Videre PID stayed 16416 across the selection change and Retry.
- With Video playback set to **Use current**, A returned HTTP 500 twice. Selecting B in **Manage saved accounts** and reopening the same recording in the same process fetched details from B and transferred 2,016,908 media bytes. The player advanced from 268 to 3,856 ms.
- Opening a bare Android VIEW link was a separate control. It carried no evidence that the recording was public, so it retained the originating account.

The Android system share sheet displayed `https://public-share.example/watch?v=SwFixed0001` while A remained the browsing instance and B served 2,016,908 media bytes. The share destination was a fixture hostname. The check stopped at the system preview without choosing a recipient.

The released comparison used the ARM64 payload and the patched comparison used an x86_64 profile build on the same AVD. The original profiles and routing preferences were restored. The patched build remains installed. Local screenshots, request traces, APK hashes and the exact steps are recorded in `build/instance-routing-acceptance/android-evidence.md`.

A second run used the same Android build, disabled the playback cache and selected the live ChocolateMoo EU instance with no backups. After a controlled HTTP 500 for “Me at the zoo” (`jNQXAC9IVRw`), changing Video playback and tapping Retry loaded the recording on the same screen. Android's playhead advanced from 3,987 to 6,395 ms and its 48 kHz audio track advanced from 195,840 to 306,816 frames. Changing the current account and reopening the video also played it, advancing from 4,034 to 6,437 ms in the same process. Screenshots and native counters for both runs are in `build/live-switch-20261205/android-replay.md`.

## Local validation

The repository-pinned Flutter SDK ran `dart.bat tools/validate.dart format`, `analyze` and `test`. The formatter checked 1,250 files. Strict analysis passed, and the application analysis completed with its configured nonfatal diagnostics. The offline suite passed 6,912 tests with six skips. The Windows release-helper suite passed all 14 checks. The Nix live integration suite and Linux build were not run for this working tree.

The eight focused suites below passed all 322 tests. Run them from this checkout on Windows.

```powershell
./submodules/flutter/bin/flutter.bat test test/app/session_switch_test.dart test/videos/state/video_test.dart test/player/backend_playback_recovery_test.dart test/network/backend_instance_cookie_test.dart test/settings/connection_help_test.dart test/settings/view/instances_settings_test.dart test/playlists/playlist_views_test.dart test/utils/sharing_sheet_test.dart
```
