[![Videre with its GitHub star count and history](./assets/readme-banner.svg)](./docs/star-history.md)

I forked this from Clipious to keep up the work on an Android app and later expanded to a linux application after adding music. 

# Ad-free video and music for Android and Linux with Invidious

Watch YouTube and **stream music through [Invidious](https://invidious.io)** without a Google account.

**No self-hosting required.** Choose **NerdVPN** or **ChocolateMoo** from the [public instances](./docs/using-videre.md#start-watching) Videre lists by default. NerdVPN requires an [API key](./docs/profiles-and-authentication.md#nerdvpn-api-access). You can also add your own server.

**Save multiple Invidious instances.** If one can’t play a public video or song, Videre can try a backup you chose. On [Linux](#linux-desktop), **Watch**, **Music** and **Downloads** can each have their own first choice and up to two backups.

| Platform | Download |
| --- | --- |
| Android 7.0+ | **[Download the APK](https://github.com/DVBeckwitt/Videre/releases/latest/download/app-release.apk)** |
| Ubuntu 24.04 (x86_64) | **[Download for Ubuntu](https://github.com/DVBeckwitt/Videre/releases/latest/download/videre-linux-x64.tar.gz)** |
| Arch Linux (x86_64) | **[Download for Arch](https://github.com/DVBeckwitt/Videre/releases/latest/download/videre-linux-arch-x64.tar.gz)** |

[Get started on Android](./docs/using-videre.md#start-watching) · [Install on Linux](./docs/using-videre.md#install-and-launch-videre) · [All releases](https://github.com/DVBeckwitt/Videre/releases) · [Verify your download](#verify-your-download) · [Matrix chat](https://matrix.to/#/#Videre:matrix.org)

<p align="center">
  <a href="./screenshots/readme-video.png"><img src="./screenshots/readme-video.png" width="24%" alt="For You on Android with Spring and Big Buck Bunny"></a>&nbsp;
  <a href="./screenshots/readme-linux-video.png"><img src="./screenshots/readme-linux-video.png" width="71%" alt="Video Home on Linux with six Blender open movies"></a>
</p>

## YouTube Music and local files

Stream music through your chosen Invidious instance or play local files offline. Videre **personalizes video and music recommendations on your device**.

Explore **daily mixes** or start **song radio**. Follow **synced lyrics** when available, crossfade local tracks and adjust the equalizer. [Music guide](./docs/music.md)

<p align="center">
  <a href="./screenshots/readme-linux-music.png"><img src="./screenshots/readme-linux-music.png" width="59%" alt="Local music on Linux with twelve songs and Afterglow playing"></a>
  <a href="./screenshots/readme-player.png"><img src="./screenshots/readme-player.png" width="18%" alt="Now Playing on Android with Afterglow playing and Ember queued next"></a>
  <a href="./screenshots/readme-discover.png"><img src="./screenshots/readme-discover.png" width="18%" alt="Discover on Android with personalized song suggestions"></a>
</p>

## Watch anywhere

Download videos, music and playlists for **offline playback**. Keep listening in the **background** or watch in **picture-in-picture**. Send videos to Videre on **Android TV** and use your phone or computer as the remote over trusted Wi-Fi.

| Feature | Android | Linux |
| --- | --- | --- |
| Picture-in-picture | Press Home where supported | Press **Ctrl+Shift+P** |
| Downloads | Phones and tablets | Desktop |
| Local music | Browse songs on your device | Add folders to your library |
| Playback controls | Touch, notifications and TV remote | Keyboard shortcuts and media keys |

## Linux desktop

You can watch videos through one instance and stream music through another. Add both in **Settings → Profile & connections → Manage instances**.

Under **Playback routes**, set your **First choice** for each activity. Add **Backup 1** and **Backup 2** if you want them. Choose **Apply**, then **Check saved backups…** to test them. Direct links stay on your first choice until Videre confirms they’re public.

Videre’s native Linux app uses C++, Qt 6 and libmpv. It runs on **Wayland** and **X11**. Install the [libraries for your distribution](./docs/using-videre.md#linux-runtime-libraries), extract the archive and open **Install Videre**.

Press **Ctrl+L** to search, **Ctrl+O** to open a file or **Ctrl+/** to see all shortcuts. Open **Settings → Help & support → Check for updates** to [install a newer version](./docs/using-videre.md#update-videre-on-linux) or turn on daily alerts.

## Choose what you see

- Skip community-marked sponsor segments with **SponsorBlock**.
- Label or hide channels flagged by [community AI content filters](./docs/music.md#home-and-search).
- Replace clickbait titles and thumbnails with **DeArrow**.
- See estimated dislike counts with **Return YouTube Dislike**.

## Verify your download

### Verify the Linux archive

Save [SHA256SUMS](https://github.com/DVBeckwitt/Videre/releases/latest/download/SHA256SUMS) from the same release as your archive. Run this command in the folder containing both files.

```sh
sha256sum --check --ignore-missing SHA256SUMS
```

Check that your archive’s name appears with `OK` before you extract it.

### Verify the APK

For APKs from Videre’s GitHub releases, copy both lines into [AppVerifier](https://github.com/soupslurpr/AppVerifier). They identify the Android package and the SHA-256 fingerprint of its signing certificate.

```text
com.github.dvbeckwitt.videre
E6:F7:0A:6E:AF:AD:31:F1:1A:8D:19:EA:F2:45:8F:4D:BC:BC:F1:94:4E:A1:69:9E:F0:59:8E:00:8A:F7:B3:F5
```

---

[User guide](./docs/using-videre.md) · <a name="media-companion-hosts" href="./docs/using-videre.md#media-companion-hosts">Media companion hosts</a> · [Privacy](./docs/privacy.html) · [Report a bug](https://github.com/DVBeckwitt/Videre/issues) · [Build from source](./docs/using-videre.md#build-from-source)

Videre is an independent [Clipious](https://github.com/lamarios/clipious) fork. [AGPL v3 or later](./LICENSE) · [Credits](./docs/using-videre.md#credits-and-license) · [Demo images](./docs/store-artwork.md#readme-figures)
