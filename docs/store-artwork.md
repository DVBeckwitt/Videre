# Store artwork and screenshot provenance

## Videre artwork

The Videre mark is original vector artwork authored for this project with
Codex: a split-ribbon V in violet and lavender, an inset play accent, and a navy
background. Editable sources are `assets/icon.svg`, `icon-with-background.svg`,
`icon_monochrome.svg`, `icon-splash.svg`, `banner.svg`, `tv-banner.svg` and
`github-banner.svg`. Wordmark lettering is outlined Segoe UI Semibold, rendered
with Windows WPF; the font's glyph shapes are not claimed as original artwork.
The newly authored mark and compositions follow the repository's
[AGPL-3.0 license](../LICENSE).

The 512 × 512 store icon, 1024 × 500 feature graphic and 1280 × 720 TV banner
are PNG exports in `fastlane/metadata/android/en-US/images/`. The feature
graphic renders [banner.svg](../assets/banner.svg) at its native size. It
adapts the README’s gradient, flow lines, Videre wordmark, video frame, vinyl
record and sponsor-skipping shield to the store’s landscape panel. The
SponsorBlock logo in both banners is by [@munadikieh](https://sponsor.ajay.app/).
See the [logo source](https://github.com/ajayyy/SponsorBlock/blob/6e7015fc8d063c5e07be150b543bc2c34f9c38da/public/icons/LogoSponsorBlocker512px.png)
and [upstream GPL-3.0-or-later license notice](https://github.com/ajayyy/SponsorBlock/blob/6e7015fc8d063c5e07be150b543bc2c34f9c38da/README.md).
The smaller TV banner used by the app is in `android/app/src/main/res/drawable/`.

## README figures

[The banner](../assets/readme-banner.svg) pairs Videre’s mark with an original
video frame, record and shield. The combined ad and sponsor symbol adds a
crossed-out ad to the [SponsorBlock logo](https://github.com/ajayyy/SponsorBlock/blob/6e7015fc8d063c5e07be150b543bc2c34f9c38da/public/icons/LogoSponsorBlocker512px.png)
by [@munadikieh](https://sponsor.ajay.app/).

The two Linux screenshots in the [README](../README.md) show the public
[Videre 1.22.80 Arch Linux build](https://github.com/DVBeckwitt/Videre/releases/tag/v1.22.80).
We captured the running app in the Classic purple dark theme in an isolated
X11 session. Both PNGs show the full app window without edits.

- [Video Home](../screenshots/readme-linux-video.png) (1184 × 816) shows six
  Blender open movies from a local demo catalog. See the
  [film credits and licenses](#movie-artwork-credits).
- [Local music](../screenshots/readme-linux-music.png) (1176 × 735) shows
  *Afterglow* playing from a folder of twelve silent FLAC files with original
  cover art. The song titles and artists are fictional.

The three Android images in the README show Videre 1.22.70 at
[`a705fc7e`](https://github.com/DVBeckwitt/Videre/commit/a705fc7e6342c5a5b2d0184f2e390adf1ed1dcf2).
Flutter rendered the app’s widgets with demo data in the Classic purple dark
theme at 392 × 800 logical pixels (1176 × 2400 PNGs). These are illustrations
of the interface. No personal account, live recommendations or Android playback
were used to produce them.

- [For you](../screenshots/readme-video.png) shows *Spring* and *Big Buck Bunny*
  with thumbnail artwork by the Blender Foundation.
  See the [film credits and licenses](#movie-artwork-credits).
- [Now Playing](../screenshots/readme-player.png) shows a local song and its queue.
- [Discover](../screenshots/readme-discover.png) shows music suggestions.

The song titles, artists and album covers are fictional demo content created
for Videre. The covers are original vector illustrations.

## Android gallery

The gallery in [Using Videre](using-videre.md#screenshots) was captured on
16 November 2026 using installed
**Videre 1.22.46+60918** on Android 16 / API 36, in the persistent
`Videre_NerdVPN_Test` emulator. All three PNGs are unedited **540 × 1080** native
Android captures in the app's dark theme. The emulator's original light theme
was restored afterward.

| File under `screenshots/` | Displayed screen |
| --- | --- |
| `videre-video.png` | Video player showing a frame from *Spring* with playback controls visible |
| `videre-music.png` | Music Home, with an empty saved-song library and genre searches |
| `videre-podcasts.png` | Add podcast form, with the keyboard dismissed and its example feed placeholder |

The video screenshot shows playback through a saved Invidious instance.
The displayed film frame comes from [Spring](https://www.youtube.com/watch?v=WhWc3b3KhnY)
© Blender Foundation | cloud.blender.org/spring,
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
See the [Blender Studio license notice](https://studio.blender.org/projects/spring/pages/about/).

`assets/features.png` is a generated seven-feature illustration with a navy
background, violet and lavender icons, and two compact rows. It was updated with the
built-in image-generation tool using the earlier graphic as a reference.
The palette follows the existing brand assets, using navy #171D36, violet
#7C3AED, lavender #B69CFF, and soft white #F4F1FF. The exact prompt is
retained in `assets/features.prompt.txt`.
Its only labels are Sponsor Block, Local Library, Background Playback,
Offline Downloads, TV Remote, YouTube Music, and RSS Feeds.
The README explains that music uses the selected Invidious instance.

## F-Droid store screenshots

The twelve store PNGs were captured on 20 December 2026 from installed
**Videre 1.22.71+610330**, running on Android 16 (API 36, x86-64) in the
`Videre_NerdVPN_Test` emulator. The installed QA-signed universal APK had
SHA-256 `08ed9d5935b7a28c10b8da86129c428c93b4540dbbfffb2a2fdbae9623466c92`.
The gallery shows this build’s native UI. The [independent F-Droid device
report](https://gitlab.com/fdroid/fdroiddata/-/merge_requests/55782#note_4530361766)
covers the separately signed 1.22.73 F-Droid APK on a Galaxy A32.

A temporary Android user in the Classic purple dark theme kept the gallery
separate from personal accounts. Videre connected to a loopback demo catalog
serving the four credited Blender films and their posters. The fictional music
used the README demo titles and original cover art, with original synthesized
audio. In the app we played a film and a song, downloaded audio from *Spring*,
subscribed to the *Evening Sessions* RSS feed and indexed six local tracks in
Android’s music library. On tablet the screenshots show the same profile in
the wide layout. On TV they show Videre’s **Force TV interface** with
directional navigation on the emulator.

Android’s System UI demo mode standardized the clock and notification area.
The published images crop four pixels from each edge to remove the emulator's
secondary-user outline. All screen content comes from the running app.

| Gallery under `fastlane/metadata/android/en-US/images/` | Published dimensions | Screens in display order |
| --- | --- | --- |
| `phoneScreenshots/1.png` through `8.png` | 1072 × 2152 | For You, Now Playing, music discovery, *Big Buck Bunny* playback, Downloads, RSS podcast episodes, player appearance, on-device music library |
| `tenInchScreenshots/1.png` and `2.png` | 1912 × 1192 | Blender Studio search results, Music Home |
| `tvScreenshots/1.png` and `2.png` | 1912 × 1072 | TV Home, Popular films |

The frame in the phone playback screenshot is from *Big Buck Bunny*,
© Blender Foundation / www.bigbuckbunny.org, [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/).
The posters in the video, downloads, tablet and TV screens use the artwork credited below.

## Movie artwork credits

The following unchanged source thumbnails are included in the local demo
catalog. Videre may scale or crop them as part of its normal thumbnail layout.
The films and their artwork remain under their respective Creative Commons
licenses; these credits do not imply endorsement by Blender.

| Film and attribution | Official thumbnail source | License and primary notice |
| --- | --- | --- |
| **Big Buck Bunny** — © copyright 2008, Blender Foundation / www.bigbuckbunny.org | [Official thumbnail](https://video.blender.org/lazy-static/thumbnails/bf1f3fb5-b119-4f9f-9930-8e20e892b898.jpg) | [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/); [project license notice](https://peach.blender.org/about/) |
| **Spring** — © Blender Foundation / cloud.blender.org/spring | [Official thumbnail](https://video.blender.org/lazy-static/thumbnails/3d95fb3d-c866-42c8-9db1-fe82f48ccb95.jpg) | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/); [project license notice](https://studio.blender.org/projects/spring/pages/about/) |
| **Sintel** — © copyright Blender Foundation / durian.blender.org | [Official thumbnail](https://video.blender.org/lazy-static/thumbnails/0eb052d0-fd51-43e6-aa33-ecdbf77a5d40.jpg) | [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/); [project license notice](https://durian.blender.org/sharing/) |
| **Cosmos Laundromat: First Cycle** — © Blender Foundation / gooseberry.blender.org | [Official thumbnail](https://video.blender.org/lazy-static/thumbnails/f507dfdc-e73e-45a4-9778-d758cbe1ce96.jpg) | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/); [Blender Studio content license](https://studio.blender.org/terms-and-conditions/) and [project CC BY confirmation](https://gooseberry.blender.org/production-update-2020/) |
| **Caminandes 3: Llamigos** — © Blender Foundation / cloud.blender.org/p/caminandes-3 | [Official thumbnail](https://video.blender.org/lazy-static/thumbnails/23f3ef79-15dc-44c5-aa45-cf92e78a4509.jpg) | [Creative Commons Attribution](https://video.blender.org/api/v1/videos/5ruRYckTcQMTMQvyqMnVsr) · [Blender Studio notice](https://studio.blender.org/blog/caminandes-3-caminandes-on-creative-commons-blog/) |
| **Glass Half** — (CC) Blender Foundation \| studio.blender.org | [Official thumbnail](https://video.blender.org/lazy-static/thumbnails/64222c8a-c4c7-4b3b-9850-7fb2078edcf6.jpg) | [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) · [Project license notice](https://studio.blender.org/projects/glass-half/pages/licensing/) |

Film metadata comes from the corresponding official
[Blender Open Movies channel](https://video.blender.org/video-channels/blender_open_movies).
Dates supplied by that service are upload dates, which can differ from original
film release dates. No audience statistics are invented for the demo.
