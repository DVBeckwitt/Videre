# Podcasts

Open **Music → Library → Podcasts → Add podcast**. Choose **Search shows** to
search Apple Podcasts by name, then check the publisher and RSS address before
adding a show. Videre sends the query through the configured network route when
you submit it. Choose **Paste RSS link** when you already have the publisher's
feed. The subscription and episode list are saved in the current local
profile. Video episodes appear in **Subscriptions** alongside YouTube videos.
Audio-only episodes appear in **Music**. When a publisher offers both formats
for one episode, Videre uses the video enclosure.

Choose **Import OPML** to open Android's document picker and preview the feeds
in an OPML file, including feeds in nested folders. The preview combines
duplicate RSS links and marks existing subscriptions. Uncheck any feeds you
want to skip, then choose **Import selected**. Use **Retry feed** next to a failed
feed to try it again. Imports accept UTF-8 OPML up to 1 MiB and 1,000 distinct
links. Added feeds count toward the profile's existing library limits.

Manage feeds in **Music → Library → Podcasts**. Open a feed and choose
**Automatic updates** to set how often Videre checks that publisher for new
episodes. The default is every hour. Each feed can instead use 15 or 30 minutes,
3, 6, 12 or 24 hours, or **Manual**. Android can run scheduled checks while
Videre is closed. Android scheduling and network availability affect the
timing. A check updates the episode list. Episode files are fetched when you
play or download them. **Refresh** checks the selected feed immediately,
including feeds set to Manual.

To keep all RSS episodes only in Podcasts, turn off **Show RSS episodes in
Subscriptions and Music** in Music settings under **Library & privacy**.
Changing this setting uses the saved episode list immediately.

When a publisher includes episode notes, the episode list shows a short
preview. Choose **Description** on the episode to read the saved notes, including
from **Downloaded episodes**. Videre shows the text without loading embedded
media. If an older subscription used a description field Videre did not read,
use **Refresh** to save the notes from the feed.

When an RSS feed provides a transcript for an audio or video episode, choose
**Copy transcript** next to the episode or in the full player. Videre fetches
the publisher's transcript on demand and copies it as text. Refresh an older
feed to pick up its transcript links.

Video episodes open in a video player. Audio episodes use Videre's Android
media controls. The compact audio player remains available while browsing.
Open it for seeking, playback speed, back 15 seconds, and forward 30 seconds.
Starting a podcast stops the current video or song.
Changing profiles stops playback and active podcast downloads.

Episodes remember your playback position in the current profile. Select the
episode again to continue where you stopped, including after restarting Videre
or switching between streaming and its downloaded copy. Finished episodes start
from the beginning. By default, positions stay on this device. To continue a
subscribed episode on another device, pair its profile using
[Sync playback position](profiles-and-authentication.md#resume-videos-and-podcasts-across-devices).
Videre keeps positions for the 2,000 most recently updated episodes. Audio
progress saves on pause, seek, stop, and every five seconds during playback.
Video progress saves when you leave the player.

## Offline playback

Use an episode's **Download** button, then open **Downloaded episodes** to play
from the saved file. Completed downloads and their episode labels survive app
restarts and feed refreshes. Unsubscribing keeps downloaded episodes. Use their
remove button to delete a saved file. Missing or incomplete files are
never silently streamed from the Downloaded episodes view.

Downloads use private app storage and respect the existing **Download on Wi-Fi
only** preference. One episode downloads at a time. Cancel stops the transfer;
retry starts a fresh copy to avoid combining bytes from different dynamically
served versions of an episode. A transfer requires the app process to remain
running; completed downloads remain available offline. Uninstalling the app
removes its private episode files.

## Connections and supported feeds

Feed refresh and streaming/downloads connect directly to the publisher's feed
and media hosts, using the configured network proxy. They do not use Invidious
accounts, Google login, YouTube APIs, server subscription sync, or remote watch
history. Known Google/YouTube service domains, including FeedBurner, are blocked
before connections and on redirects. Use an independent publisher feed when a
Google-hosted feed is blocked. Exported/request URLs are never used for artwork;
podcasts display a local icon.

Supported input is a UTF-8 RSS 2.0 feed with publisher audio or video enclosures.
Videre also recognizes full Media RSS content and direct Podcasting 2.0 alternate
enclosures. Feed reads are limited to 4 MiB and the first 1,000 supported
episodes. The local library holds up to 100 feeds and 10 MiB of metadata.
Each download is limited to 1 GiB,
with up to 1,000 completed download records and 5 MiB of download metadata.
Videre checks the actual HTTP transfer length before making the file available
offline. The enclosure length reported by the feed is advisory.

Subscriptions and update intervals are stored locally per profile. There is no
automatic episode download, account sync, or OPML export in this version.
Encrypted full backups preserve podcast subscriptions, update intervals, and
playback positions. Restored feeds resume their saved automatic update schedule.
Standard library backups omit podcast data. Backups do not include downloaded
episode files.
