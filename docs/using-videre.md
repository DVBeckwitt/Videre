# Using Videre

[<img src="../assets/star-history.svg" align="right" width="340" alt="Videre GitHub star history">](star-history.md) The [project README](../README.md) has downloads for Android and Linux. [Start watching on Android](#start-watching) or [install Videre on Linux](#install-and-launch-videre). This guide covers setup, common playback actions and the services your device contacts.

[![Build](https://github.com/DVBeckwitt/Videre/actions/workflows/build.yml/badge.svg)](https://github.com/DVBeckwitt/Videre/actions/workflows/build.yml)

## Screenshots

| Watch | Music | Podcasts |
|---|---|---|
| [![Spring on Android](../screenshots/videre-video.png)](../screenshots/videre-video.png) | [![Music Home on Android](../screenshots/videre-music.png)](../screenshots/videre-music.png) | [![Adding a podcast feed](../screenshots/videre-podcasts.png)](../screenshots/videre-podcasts.png) |

Captured from Videre 1.22.46 on Android. *Spring* © Blender Foundation, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). [Film credits](https://studio.blender.org/projects/spring/pages/about/) · [Screenshot details](store-artwork.md#android-gallery)

## Features

![Sponsor Block, Local Library, Background Playback, Offline Downloads, TV Remote, YouTube Music, and RSS Feeds.](../assets/features.png)

- **SponsorBlock.** Enable it during setup or from **YT Music → SponsorBlock** or **Video player → SponsorBlock**. New profiles start with it off. Choose the categories both players skip. Choose **Play once** after a skip to hear the original passage when it is available.
- **Local Library.** Keep subscriptions, Watch Later, playlists, and history on your device, with separate profiles for each person. [Library and profiles](profiles-and-authentication.md)
- **Background Playback.** Keep listening with background audio, picture-in-picture, and a sleep timer.
- **Offline Downloads.** Save videos, audio, and playlists on phones and tablets, with quality choices, pause, resume, retry, and Wi-Fi-only transfers. In Music you can choose **Download upcoming songs** from the queue. With SponsorBlock enabled, **Remove SponsorBlock segments** starts checked in the audio download dialog. The SponsorBlock switch also controls segment lookups for downloads.
- **TV Remote.** Send the current video and position to Videre on your TV over trusted Wi-Fi, then control play/pause from your phone.
- **YouTube Music.** Find music from YouTube through your chosen Invidious instance, save songs, build playlists, and use the dedicated audio player. Tapping a search result plays the selected song. Scroll or move focus near the end of a page to see more results. Import songs from a local Google Takeout file. [Music guide](music.md)
- **Community AI filters.** Optionally label or hide channels listed by AiSList, with separate rules for block entries, warnings, and Music. [Filter coverage and sources](music.md#home-and-search)
- **RSS Feeds.** Add publisher podcast feeds, listen in the background, save episodes offline, and pick up where you left off. [Podcast guide](podcasts.md)

## Start watching

1. Download an APK from [GitHub Releases](https://github.com/DVBeckwitt/Videre/releases/latest) and allow installation if Android asks. Choose the smaller APK for your device's CPU architecture (`arm64-v8a`, `armeabi-v7a`, or `x86_64`), or choose the universal `app-release.apk` if you are unsure.
2. Choose **Public instances** or enter your server address, then select **Test and add server**.
3. Find videos, follow channels, and save to Watch Later.

Switching tabs keeps eligible **For You** videos in place. Videre can also restore the order and public previews after an app restart for the same profile and connection. After six hours, returning to the feed can refresh one topic and replace about a quarter of the cards. Refresh a topic to get another selection just for that topic. Watching a video, changing filters or giving feedback can change what appears sooner.

To shape your feed, open **For You → Recommendation interests**. Enter one keyword or phrase per line, such as “backyard astronomy.” Choose **Use my subscriptions** to preview topics from the channels you already follow. Edit or remove any suggestions, then choose **Save**. Saved suggestions stay in your list until you edit, clear, or reset them.

On a phone, open **Music → Edit Home → Recommendation interests**. On larger screens, look under **Music → Discover → For you**. Try an artist or genre there. Each profile keeps its Video and Music interests separately. With learning enabled, saved interests influence local ranking and can be used as searches through your selected instance.

Add or switch instances in **Settings → Instances → Manage saved accounts**. Saved logins stay with their original instance. Open **Profiles** from Home or Settings to manage people. On a phone or tablet, press and hold a saved account in **Profiles** to edit its settings without switching accounts. Profiles organize a shared device without a PIN.

When automatic backend fallback is enabled for an instance, Videre tries the selected backend first and can try eligible alternatives on the same account. **Instances** has first choices and ordered backups for Video playback, Music, and Downloads. **Instances → Playback recovery** holds the alternate backend limit and shows the starts and failures Videre uses to rank eligible retries. **Connection help** checks the video API and offers retry, instance switching, or a link to the instance’s video page. [Instance preferences](profiles-and-authentication.md#instances-and-subscription-accounts)

Videre suggests NerdVPN and ChocolateMoo from the official Invidious directory. Test your choice before saving, since availability can change. [Official Invidious directory](https://docs.invidious.io/instances/)

| Instance | Recorded Android check |
|---|---|
| [NerdVPN](https://invidious.nerdvpn.de) | November 10, 2026 — Video and Music playback, captions, background controls, and downloaded audio. An API key is required. [Coverage and limits](verification/nerdvpn-default-privacy.md) |
| [ChocolateMoo](https://yt.chocolatemoo53.com) | November 26, 2026 — Music search, Music and Watch playback, and a Watch request using Backend4 after approving the media hosts. [Operator status](https://status.chocolatemoo53.com/) |

To run your own instance, follow the [Invidious installation guide](https://docs.invidious.io/installation/).

### When a self-hosted instance plays only in a browser

Open **Connection help → Test connection** on a failed video. Videre checks the failed instance using the public recording offered under **Web player** when available, or a sample video otherwise. The check reads metadata without opening the stream. A server can return a title and a DASH link without listing any formats. Videre still tries the DASH link during playback.

If a public video or song has zero duration and no formats and playback fails, Videre may offer **Web player**. Review the address and warning, then choose **Open once** to try the same instance’s [SABR player](https://github.com/iv-org/invidious/pull/5814) in an Android browser tab. This requires HTTPS and Videre’s proxy must be off. Your browser uses its own cookies and connection. It may contact sites you have not approved in Videre. Close the tab to return to Videre. The choice applies only to this attempt.

To stay in the app, use **Switch instance** for one recording or add a backup under **Settings → Instances → Video playback** or **Music**. You can keep the same account for browsing. If Videre asks permission to use a separate host, review [Media companion hosts](#media-companion-hosts).

If you run the instance, try the same video while watching Companion’s logs (`docker compose logs -f companion` in the standard installation).

- A 503 mentioning [PO token initialization](https://docs.invidious.io/youtube-errors-explained/#po-token-initialization-taking-too-much-time-to-complete) means Companion could not prepare playback in time. Check for Invidious and Companion updates and verify that Companion can reach YouTube.
- To isolate a 502 on a separate Companion host, temporarily omit only `public_url`, keep `private_url`, apply the configuration and retry. If playback recovers, check that the [public proxy](https://docs.invidious.io/installation/#advanced-improve-performance) forwards the full `/companion/` path to Companion before restoring `public_url`.

## Your connection and privacy

Sharing offers an Invidious link or a YouTube link, with an optional playback timestamp. In **Settings → Instances → Sharing instance**, enter a public Invidious address to use in this profile’s shared links while watching on a private instance. Leave the address blank to share with the current instance. Choosing a YouTube share link only constructs the address; Videre does not connect to YouTube.

SponsorBlock, Return YouTube Dislike, and DeArrow contact their own services when enabled. They start off for new profiles. Videre checks subscribed RSS feeds about once an hour by default and loads episodes from their publishers through your configured proxy. You can change the update interval for each feed. Local and server libraries remain separate. [Privacy policy](privacy.html)

For Orbot, open **Settings → Network proxy → Use Orbot preset** and start Orbot’s SOCKS listener. The editable preset is `127.0.0.1:9050`. Applying a connection change stops playback and pauses downloads. An enabled proxy must be available for internet requests to work. [SOCKS5 setup](socks-proxy.md)

Protected HTTPS servers support gateway sign-in with Android WebView isolated-profile support. NerdVPN offers external browser sign-in when Videre’s proxy is off, plus in-app sign-in and manual API keys. Settings shows API eligibility. The external browser uses its own network settings. Onion access requires SOCKS/Orbot setup and a key for that exact server address. [Sign-in and API-key guide](profiles-and-authentication.md)

### Media companion hosts

Some Invidious instances use a separate HTTPS server, called a *media companion*, to send video or audio to your device. If playback works, you can leave the list empty.

1. Open **Settings → Instances → Manage saved accounts**, select an account, and find **Media companion hosts**.
2. Choose **Find media hosts** to check one sample video on Android. Videre shows the addresses it finds and lets you choose which to allow. The advanced check when adding a server can also suggest hosts. Other videos on the same instance may use a different host.
3. If the sample misses a host, ask the instance operator for its public HTTPS address. For example, if they give you `https://media.example.org:8443/companion`, enter `https://media.example.org:8443`. If you run the instance, look up `invidious_companion.public_url` in your configuration. A companion served at the instance’s own origin needs no separate approval. [Invidious Companion configuration](https://docs.invidious.io/installation/#advanced-improve-performance)

4. When a download needs a separate HTTPS media host, Videre shows its exact address. Choose **Allow once** for that download, **Always allow** to remember the address for this instance and profile, or **Cancel** to pause the download. Forget remembered hosts in the saved account's settings. The separate **Allow downloads from approved media hosts** switch lets this instance use all its approved playback hosts for downloads.

For ChocolateMoo, setup and **Find media hosts** offer the six known hosts for the selected US or EU region for review. Previously unapproved hosts remain unchecked. If you added an EU account previously, run **Find media hosts** again to review its regional media addresses. When you select a ChocolateMoo backend, Videre requests fresh video details from that backend. ChocolateMoo chooses the host that delivers the media. If it advertises a channel avatar on an approved companion, Videre can load the image from that companion without sending account headers.

An approved host can see the media it serves and the IP address used to reach it. Account credentials stay with their saved account. Videre requests artwork and browsing through the account that owns the request. Accounts on the same instance share host approvals and the download switch within a Videre profile. Another profile, port, or instance path has its own settings.

## Useful tips

- **Search by voice.** Tap the microphone in a search field, then choose **Use microphone**. Android’s speech provider handles the audio and may send it over the internet. Local filters such as Settings and chapters update immediately. For online searches, review the text and choose **Search**. Cancelling leaves your draft intact. If your device has no speech provider, you can still type.
- **YouTube link defaults.** In Android's **Settings → Apps → Videre → Open by default**, enable opening supported links and select the YouTube domains, including `youtu.be` and `music.youtube.com`. This is an Android app default; there is no separate Videre toggle. Android 12 and later require this choice for automatic opening from other apps. If an address is unavailable, turn off supported-link handling for the app that currently owns it first. Another app's **Share → Videre** action also accepts links. Videre interprets incoming links and timestamps locally and uses the Invidious selection for the activity or saved account. Shared or pasted content links from that instance also open inside Videre.
- **Paste a link into Search.** A watch, channel, or playlist link from a saved Invidious instance opens through your current server. Use Music Search to open a song or artist in Music. For an unfamiliar site with a recognizable content ID, you can choose **Open on current instance**.
- **Player.** Pull down from the description or comments to minimize. Press Home for picture-in-picture where supported. Closing that window keeps audio playing, which you can stop from the notification.
- **Comments without suggestions.** In **Settings → Browsing**, turn off **Distraction free mode** and turn on **Hide suggested videos**. This removes related videos from Watch and stops adding them to your queue. You can still open comments on phones and tablets. Your existing queue and autoplay choices stay intact.
- **Find a moment.** Drag along the timeline to preview the time, chapter and thumbnail when available. Slide up while dragging for finer control. When a video has chapters, select one above the comments or open the list to search by title or timestamp. On TV, press **Up** from the timeline.
- **Start a video automatically.** Tapping or selecting a video card starts playback by default on phones, tablets and TVs. To open the preview first, turn off **Automatically play video on load** in **Settings → Video player** or in TV's settings. Videre remembers your choice. The TV playlist **Details** action opens the details screen. The Watch player can briefly defer the comments preview and recommendations while playback starts.
- **Preload video playback while browsing.** This separate option for Android phones and tablets starts off for each profile. Find it in **Settings → Video player**. On unmetered Wi-Fi, it can prepare a paused player for one visible public video before you select it. It requires a signed-out first-choice Video instance and **Automatically play video on load**. Videre uses one extra decoder briefly. The instance and any approved media host serving the video can see the requested video and the connection's IP address. Enable the option again if you restore the profile from a backup.
- **Quality and queue.** Set remembered quality and **Autoplay next in queue** in **Settings → Video player**. Adaptive quality sets a maximum and may drop with bandwidth.
- **Video display.** Tap the aspect-ratio button on Watch, or focus it and press Select on TV, to cycle through Fit, Crop, Stretch, 4:3, 3:2, 16:9, and 21:9 while the video plays. Open **Video display** in the player menu to jump straight to a mode.
- **Downloads.** Under **Settings → Download folders**, set locations for new video and audio downloads independently. Video defaults to app storage. On Android 10 and later, Music downloads default to **Music/Videre**. Choose MP3, Opus, or M4A (AAC) under **Settings → YT Music**. Reopen Videre to recover interrupted transfers. Deleting a download removes its saved file. A copy made with **Export a copy of this song** stays in the destination folder. Reconnect removable storage before retrying.
- **Navigation.** Use the home pencil button or **Settings → Browsing → Customize app sections** to reorder tabs and icons, hide sections, and choose a startup tab.
- **Watch Later and playlists.** Choose **Add to playlist → Watch Later** from a video’s menu. Signed-in users can use **Save a copy on server** after a playlist fully loads.
- **History.** **Video history** and **Music history** track playback separately on this device. **All history on this device** includes older entries. **All history on your server** shows the selected account’s combined history.
- **TV remote.** Select **Receive from phone** on TV, then enter its IP, port, and six-digit code under **Send to TV / remote control** on your phone. Pairing uses unencrypted local HTTP.
- **Cast a video.** In Watch, open **Playback output** and select an FCast or Chromecast receiver on the local network. Keep the phone connected while the receiver plays. Choose **This device** to bring playback back to the phone. The picker also includes the existing Videre TV remote.
- **Backups.** Use **Export backup** in Settings and choose **Encrypted full backup** to save profiles, libraries, instance settings, and available saved sign-ins. Keep the backup password to unlock it through **Restore or import subscriptions**. Library-only backups carry portable data for the current profile. Videre opens Home when the restore finishes. Downloaded files and device-specific storage permissions stay on the original device.

## Updates and contributing

Open **Settings → App updates** and choose **Check now** to check GitHub. Turn on **Check automatically** to check once a day while Videre is open and idle. This option starts off for each profile. A small dot on the Settings gear marks a newer version. Open **App updates** to see the version and copy its release link. Stable builds check stable releases. Beta builds also check newer betas.

Open **Settings → About → Release notes** to read what changed in your installed version or browse older releases offline. Update through [GitHub releases](https://github.com/DVBeckwitt/Videre/releases) or add this repository to Obtainium. APK updates require the same signing key.

Videre and Clipious install separately. Set up Videre before removing Clipious, since Android does not transfer their data and Videre cannot directly import Clipious app storage.

Thanks to weidenwiesel at NerdVPN for bouncing ideas around with me and for running a public Invidious instance that Videre users can connect to over HTTPS with an API key. [NerdVPN](https://nerdvpn.de/) · [weidenwiesel on GitHub](https://github.com/Sommerwiesel)

Send bugs and ideas through **Settings → Bugs and suggestions** in supported builds, or through GitHub Issues. The in-app form works without a GitHub account. Screenshots and diagnostics are optional and off by default. Review the public report before sending. [GitHub Issues](https://github.com/DVBeckwitt/Videre/issues)

In-app submission requires a configured feedback relay. Builds without one can save drafts. Translations live in `lib/l10n/*.arb`. Keep pull requests focused, reuse existing code, and remove obsolete alternatives. [Feedback service setup](../services/feedback/README.md)

## Build from source

### Linux desktop

Videre for Linux uses C++20, Qt 6.4 or later and libmpv. It runs on X11 and Wayland. A new profile starts in **Dark** mode with **Classic purple** accents. Press **Ctrl+,** for settings, **Ctrl+L** to search, **Ctrl+O** to open a file, **Ctrl+J** for the queue, **Ctrl+Shift+P** for picture in picture or **Ctrl+/** for all shortcuts. Right-click a video or song for more actions.

#### Install and launch Videre

Choose the archive for your distribution from [GitHub Releases](https://github.com/DVBeckwitt/Videre/releases/latest). Both downloads are for x86_64 computers.

| Distribution | Download |
| --- | --- |
| Ubuntu 24.04 | `videre-linux-x64.tar.gz` |
| Arch Linux | `videre-linux-arch-x64.tar.gz` |

Install the [runtime libraries](#linux-runtime-libraries) for your distribution. Extract the archive in your file manager, open **Install Videre** in the extracted folder and choose **Install** or **Update**. You can also open **videre** in that folder and choose **Settings → Help & support → Install or remove Videre…**.

Search for **Videre** in your application launcher. The desktop shortcut starts the app directly and includes actions for Music, Search, Library and Shuffle. Installation applies to the current user. Updating or uninstalling keeps profiles, settings, downloads and local music.

Click the Videre logo or name to return to Home in the current mode. Playback continues. Use **Alt+Left** to go back.

In Music, choose **Top charts** next to **Genres** to browse charts in the same window. Select a chart source and region, then choose the chart to load.

#### Sign in on Linux

Choose **NerdVPN** or **Choco** on Home, or choose **Connect an instance** to add your own HTTPS server. You can also open **Settings → Profile & connections → Manage instances**. Select the server and choose **Apply** before signing in. For Choco, review **Media hosts…** and select the playback servers you trust. Local music works without an instance.

Choose **Sign in with token… → Open browser** and authorize Videre on your server. Return to Videre to check the result. You can also paste a token issued by that server into the masked field. With a proxy enabled, use the token field. Select **Remember this sign-in in the desktop keyring** to keep the account across restarts.

For NerdVPN, enable API access in your server preferences. Token sign-in requests the playback key along with access to your feed, subscriptions, playlists and history. For playback alone, choose **API key…** and enter your NerdVPN key. Choose **Save** when finished.

#### Update Videre on Linux

Open **Settings → Help & support → Check for updates**. Choose **Check now** or enable daily alerts for this profile. Automatic checks start off. When a newer release is available, **Review update…** opens the update dialog. **Later** hides the alert for the rest of this profile session.

On supported Arch Linux and Ubuntu builds, choose **Download and open installer…**. Videre checks the matching archive against the SHA-256 digest published by GitHub and verifies the program version. Confirm **Update** in the installer, then quit and reopen Videre. Official builds replace local customizations and preset suggestions. Saved instances and other profile data stay on this computer. If a matching package is unavailable, use **Copy release link** to review the release.

#### Linux runtime libraries

Use your distribution’s software manager to install the packages below, or run the command for your system.

**Ubuntu 24.04**

```sh
sudo apt-get install libmpv2 ffmpeg libarchive13t64 libsecret-1-0 libssl3t64 \
  libsqlite3-0 libqt6widgets6t64 libqt6opengl6t64 libqt6network6t64 libqt6sql6-sqlite \
  libqt6concurrent6t64 libqt6xml6t64 qt6-qpa-plugins qt6-image-formats-plugins \
  qt6-wayland libicu74 libstemmer0d libxml2 zlib1g
```

**Arch Linux**

Arch is a rolling release. The following command updates your whole system and installs the runtime packages. If a library update prevents Videre from starting, look for a newer Arch build on GitHub Releases or [build from source](#build-the-linux-app) against your installed libraries.

```sh
sudo pacman -Syu --needed qt6-base qt6-imageformats mpv ffmpeg libarchive libsecret \
  openssl sqlite icu libstemmer libxml2 zlib
```

#### Build the Linux app

Run these commands from the repository root. The desktop build needs the repository's bundled resources and translation files. You can leave the Flutter, Android and Java toolchains uninstalled.

On Ubuntu 24.04, install the development packages.

```sh
sudo apt-get install g++ cmake ninja-build pkg-config qt6-base-dev qt6-qpa-plugins \
  qt6-image-formats-plugins qt6-wayland libqt6sql6-sqlite libmpv-dev \
  libavformat-dev libavcodec-dev libavutil-dev libsqlite3-dev libsecret-1-dev \
  libarchive-dev libssl-dev libicu-dev libstemmer-dev zlib1g-dev libxml2-dev ffmpeg
```

On Arch Linux, use the corresponding system packages.

```sh
sudo pacman -S --needed base-devel cmake ninja pkgconf qt6-base qt6-imageformats \
  qt6-wayland mpv ffmpeg sqlite libsecret libarchive openssl icu libstemmer zlib libxml2
```

Build and run the executable on either distribution.

```sh
cmake -S linux/native -B build/native -G Ninja -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF
cmake --build build/native --parallel 2
./build/native/videre
```

Use the installer in Settings or run `./build/native/videre --install` to open the graphical installer for this build. Run `./build/native/videre --help` to see file, URL and Music shortcuts. For example, `./build/native/videre --music-library` opens your local library.

To run the native tests, configure with `-DBUILD_TESTING=ON`, rebuild and run `ctest --test-dir build/native --output-on-failure` in a desktop session. The [Linux workflow](../.github/workflows/linux-native.yml) also runs a playback check with generated video and audio, an isolated profile and a virtual audio device.

#### Profiles and desktop services

Videre stores native profiles in `$XDG_DATA_HOME/com.github.dvbeckwitt.videre/native`, normally `~/.local/share/com.github.dvbeckwitt.videre/native`. Earlier Flutter preview profiles stay separate. Use a backup to transfer supported library data and settings. Sign in again, grant access to local music folders and download offline media on the new device. Keep a copy of the original profile until you have checked the result.

Your desktop D-Bus session provides media keys, MPRIS controls, notifications and single-window activation. A Secret Service keyring stores saved account and sync credentials. Wi-Fi-only downloads use NetworkManager. Periodic checks and transfers run while Videre is open, including when minimized to the tray. Quitting stops them. Google Cast uses a separate VLC window and VLC's renderer menu. Floating windows and always-on-top behavior depend on the window manager.

### Android

Use JDK 21 and Android SDK Platform 36. Run these commands from the repository root to install the pinned Flutter version, restore packages, and run the offline checks. On Windows, the Flutter and Dart launchers have a `.bat` extension.

```sh
git submodule update --init
./submodules/flutter/bin/flutter pub get
./submodules/flutter/bin/dart tools/validate.dart
```

Linux Android builds use FFmpeg libraries built by the repository script. Install `build-essential`, `autoconf`, `autogen`, `automake`, `libtool`, `cmake`, `pkg-config`, `nasm`, `curl`, `xz-utils`, `bzip2`, `unzip`, and `patch`. Then build the native libraries:

```sh
sdkmanager 'ndk;28.2.13676358'
export ANDROID_NDK_ROOT="$ANDROID_HOME/ndk/28.2.13676358"
bash tools/build_ffmpeg_android.sh fetch
bash tools/build_ffmpeg_android.sh build
```

The script puts its output in `build/ffmpeg-android`. Run `./submodules/flutter/bin/flutter build apk --debug` to create `build/app/outputs/flutter-apk/app-debug.apk`.

For a single-ABI APK, set `VIDERE_FFMPEG_DIR` to a new output directory and pass the matching ABI to the native build. These commands build an ARM64 split.

```sh
export VIDERE_FFMPEG_DIR="$PWD/build/ffmpeg-android-arm64"
bash tools/build_ffmpeg_android.sh build arm64-v8a
./submodules/flutter/bin/flutter build apk --release --split-per-abi --target-platform=android-arm64
```

Use `armeabi-v7a` with `android-arm` or `x86_64` with `android-x64` for the other splits. The ARMv7 build includes both the base and NEON FFmpegKit libraries. Run the native build without an ABI for a universal APK or app bundle.

For a signed release on Windows, build FFmpeg on Linux or WSL and point `VIDERE_FFMPEG_DIR` at that output directory. Point `ANDROID_KEY_FILE` at your external Gradle signing properties file and run `pwsh -NoProfile -File ./tools/build_android_release.ps1`. The helper installs its pinned Android toolchain and expects `storeFile` to be an absolute path. Keep the keystore and passwords outside the checkout. [Release helper](../tools/build_android_release.ps1) · [Repository checks](../AGENTS.md)

### Reading release stack traces

Android release builds write Dart debug symbols to `build/dart-symbols/<version>+<build>/`. The Windows release helper and GitHub release workflow verify the build IDs in the split APKs, universal APK and app bundle, then save a checksummed `dart-symbols-*.zip` with the release assets.

To decode a trace from App Logs, extract the symbols ZIP from the matching release and find the trace's `build_id` in `build-ids.json`. Use `app.android-arm.symbols` for ARMv7, `app.android-arm64.symbols` for ARM64 and `app.android-x64.symbols` for x86_64. For an ARMv7 trace saved in `trace.txt`, run

```sh
./submodules/flutter/bin/flutter symbolize -i trace.txt -d app.android-arm.symbols
```

### Persistent NerdVPN test emulator

The Windows acceptance setup uses the saved `Videre_NerdVPN_Test` Android virtual device in `%LOCALAPPDATA%\Videre\testing\avd-home`. Run `pwsh -NoProfile -File ./tools/start_test_emulator.ps1` to start it or reconnect to it on port 5596. To install an update with the same signing key and preserve the account, pass `-ApkPath` followed by the APK path. The launcher expects an existing device and reports its registration path if it cannot find one. Offline validation runs without the emulator. [Emulator launcher](../tools/start_test_emulator.ps1)

For playback timing tests, set `hw.audioOutput=yes` in the AVD's `config.ini` and start the AVD from a stopped state. This lets Android use the host audio output clock. Keep `hw.audioInput=no` if the test only needs playback. On hosts with a compatible GPU, set `hw.gpu.mode=host` for hardware-accelerated graphics. The launcher uses SwiftShader by default.

## Credits and license

Videre is an independently maintained Clipious fork. The name means “to watch,” a nod to Invidious’s Latin roots. [Clipious](https://github.com/lamarios/clipious)

Original Clipious code © 2023 Paul Fauchon and contributors. Videre modifications © 2026 DVBeckwitt and Videre contributors.

Video interactions and local recommendation algorithms include code ported from
[Flow](https://github.com/Flow-Tube/Flow). Music interactions include code translated
from [Muzza](https://github.com/Maloy-Android/Muzza). Pinned revisions, source files
and adaptations are recorded in the [Flow source ledger](flow-video-ui-sources.md),
[Music source ledger](music-ui-sources.md) and
[algorithm attribution](../packages/videre_recommendations/ATTRIBUTION.md).
Their GPL v3 notices are included in **Settings → About → Licenses**.

Licensed under the GNU Affero General Public License v3.0 or later, without warranty. Videre is unaffiliated with Google, YouTube, Invidious, or the original Clipious maintainers. Users are responsible for applicable laws and terms. [License](../LICENSE)
