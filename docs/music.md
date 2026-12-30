# Music in Videre

Music uses Invidious for browsing, YouTube artwork, and playback
metadata, together with Videre's queues, local library, and download engine.
Opening Music does not contact `music.youtube.com`. It does not sign in to a
Google account or synchronize a Google library.

On a phone, **Music** has its own tab in the main navigation. Choose **For you**,
**Charts**, **Genres**, or **Library** at the top. Each list remembers where
you left it. **For you** puts familiar songs and quick picks first when
available. On your first visit you can start with **Discover**. The mini player
sits above the main navigation. In landscape on short screens, use the filter
button in **Library** to switch categories. Choose **All** to see the full
library again.

Tap the magnifying glass in **Library** to search your whole music library,
even when you have a category open. Results update as you type. Tap **Clear**
to start another search or use **Back** to return to the category you left.
On a phone or tablet, tap a saved song’s title to play it or tap the artist
to browse their music online. You can pick a performer for a collaboration.
The magnifying glass on **For you**, **Charts**, and **Genres** opens online
Music search. The keyboard hides the navigation rows until it closes.
From a video tab, the app-wide **Search** opens video search.

On devices with Android speech recognition, tap the microphone and choose
**Use microphone** to dictate a query. Your speech provider may use the
internet. **Library** filters results as soon as the text arrives. In
**Online**, review the words and press **Search** to submit them.

In Music Search, choose **Online** or **Library** above the results.
Choose **Songs**, **Albums**, **Artists**, or **Playlists** to narrow either
source. Online searches Invidious. Under **Songs**,
turn on **Music only** to show results the instance categorizes as Music.
Use **Load more** if a page has no matches. Online search shows albums
that the instance indexes as public release playlists and verifies artist
identities against that instance. Library searches the active profile’s
saved music, Music playlists, playable completed Music downloads, and
authorized device tracks and groups. You can search this Library metadata
offline and match accented words without their accents, such as `cafe`
for `Café`. Hidden and excluded files stay out of results. Each source
keeps its query, type filter, and place in the results when you switch.

Song searches can match small spelling mistakes in titles and artist names.
For example, try “vouge don tolivr” to find **VOGUE** by Don Toliver. On the
first page of Online **Songs**, exact words come before close spellings.
If your search returns no entries, Videre can try one close spelling suggested
by the same Music instance. **Close matches** shows only songs verified as
Music. Your original query stays in the search box. Library searches stay
on your device. Finding a song in a playlist keeps the playlist order.

Choose **All** in Online to see songs, albums, artists, and playlists in
the instance's order. The first visible item appears under **Top result**.
Results in **All** can appear while Videre verifies artist identities. With
**Music only**, you can choose a verified song while Videre checks the rest
of the page. Loading the next page waits for the current page to finish.
Scroll or move D-pad focus toward the end of the results to fetch the next
page. You can also select **Load more**, including when a short or filtered
list fits on screen. If a page fails, **Retry** fetches it again once the
instance allows another request. Earlier results stay in place.

Repeating the same **Online** search can show eligible results from its first
page while the Music instance refreshes them. The fresh page replaces the
preview. You can select a displayed song through the usual playback checks.
Automatic song preloading waits for a fresh page. Videre keeps these previews
in memory for the current Music session, typically for up to 30 seconds and at
most a minute when the instance allows longer reuse. After a temporary error,
eligible results can stay visible with **Retry**. The preview clears when
access or the connection changes.

Tap a song in Search, artist search, or a discovery shelf to play that song
on its own. For eligible online songs, the song menu also offers **Start a
mix** and **Start related radio**.
The tapped row and the player show which song is loading. If another song is
playing, you can keep listening until the new one starts. After a tap replaces
a multi-song queue, **Restore previous queue** brings back your place in it.
On Android, a regular tap on a public song can play its complete audio from
the playback cache. The cached audio must match the recording, any known
duration, and the current profile, instance account, backend, and streaming
quality. An incomplete or missing cache entry uses the normal playback path.
On Android, when nothing is playing, Videre can prepare an empty audio player
while Discover is visible. This step requests no audio and takes no audio focus.
Leaving Discover or waiting 30 seconds releases an unused player. Videre can
also prepare the player while fetching the song you tapped.
If Discover is already fetching that song's details from your Music instance,
Videre can reuse the response once it checks the connection, filters and
stream URLs. After 1.2 seconds it can start a fresh request if needed.
The player opens the selected stream as soon as it has usable details.
Optional result verification and audio preparation yield for up to 20 seconds
while the selected song starts. Requests needed for playback can continue.
If Android is already checking the exact next song in the queue, playback
can give that request up to 200 milliseconds to finish before starting its
own lookup.
When you select a different song, Videre cancels the earlier request if nothing
else still needs it.

When refresh on a second tap is enabled, tap the selected Music section to
refresh it and return to the top. Search keeps its query, and Library keeps
its current filter and selection.

To move **Music** or **Search** in the main phone navigation, open **Settings →
Browsing → Customize app sections**. You can also choose Music as your startup tab.
To change the buttons inside Music, open **Customize Music layout** in Browsing
settings. Choose which Home shortcuts appear and in what order. On the phone
tab, moving **Library** before **Home** puts it before **For you**. Search
stays in the header. Each profile keeps its own layout.
On TV, open the same editor from **Settings** and use a button’s menu to move
it earlier or later with the remote.

To move whole sections, select the sliders icon (**Edit Home**) in Music.
Under **Home sections**, drag a section’s handle or use its menu to move
it up or down. On phones, hiding **Discover** also hides **Charts** and
**Genres** from the top row. Use **Add section** to bring it back.

Paste a song, artist channel, or public Music playlist link from a saved
Invidious instance into Music Search to open it in Music. A timestamped watch
link starts at that position. Video Search opens the same links in Videos.
For a recognized content ID on an unfamiliar host, choose **Open on current
instance** to open it through your selected server, or **Search as text** to
search for the address.

On a Music catalog artist, album or playlist page, tap the back arrow to go
up one level. Hold it to return directly to your Music Search results, or to
the page that opened a direct link.

Use **Search artist catalog** on an Online or On Device artist page to find
that artist’s songs and releases. The catalog page uses the selected instance
and the artist’s channel identity. On Device searches the artist’s indexed
tracks and releases. Clear the query with the **Clear** button or go Back to
return to the artist page at the same position.

## Home and Search

**Home** shows saved music, listening history, and recommendations. On phones
and tablets with a Music tab, Videre gives video discovery and Subscriptions
the first turn. Once their initial requests finish, even if one failed, Videre
can prepare local picks and the first general Discover grid in the foreground.
On Wi-Fi it can cache pictures and check short samples for up to nine public
songs. If **Download on Wi-Fi only** is off, Videre can check up to two public
songs on mobile data. Opening Music earlier starts the request immediately
or picks up work in progress. Preparation pauses during playback startup and
stays off when Music history recording is paused. Searches for saved
interests, artists and genres wait until you open Music.

On phones, **Keep listening** shows up to 18 recent songs in two rows.
Swipe sideways to see up to nine columns.

When you reopen Music, **Discover** keeps eligible songs in their saved order.
After six hours, an automatic refresh fills gaps first and replaces a few of
the oldest songs. Newer songs stay in place. Videre can recheck audio links
sooner without changing the list. If you open Music during a background
lookup, Discover
can show songs as soon as their details pass your filters. Audio checks
continue in the background. The **Discover music** shortcut appears when it
can take you to songs. Saved artist choices appear as their tracks become
available.

Tap the circular arrow beside **Discover** to request a new selection, or
pull down to refresh the page. During the current session, these actions
skip songs previously shown for **All music** or
the selected artist, including other uploads with matching titles and credits.
If Videre finds no new songs, it keeps the current list and tells you.

If your instance returns incomplete song details three times in a row,
**Discover** pauses audio checks and keeps eligible previews visible.
Choose **Retry** to check again or **Instances** to review your Music servers.

In Music recommendation settings, **Discovery variety** lets you favor
**Familiar artists** or **New artists**. **Balanced mix** is the default.
Videre can give other songs a turn when you have recently seen a suggestion,
including on a previous visit. Songs remain eligible when choices are limited.

Open **Music → Genres** on a phone or **Genres** in **Discover** on larger
screens to browse the full genre list. Choose
**Manage genres** to show, hide or reorder genres for your profile, then select
**Save**. Open a genre to find up to 50 individual songs. In the US, supported
genres start with a published YouTube Music chart or a curated playlist.
Songs from those lists can appear as soon as the list arrives. Playback
availability can change and is checked when you play a song. Videre skips
known failures, recognizable DJ sets, continuous mixes and full albums.
An individual track can still be a remix or an extended mix.
A progress bar shows how many songs have been found while the list fills.
Reopening one of the last four genres can show its songs while the new list
loads. **Retry** keeps available songs after an interruption. **Refresh**
checks the sources again if the search finished with an empty list.
Changing the Music instance, region or filters starts a fresh lookup.

On the phone Music tab, open **Edit Home** to find **Starter artists** and
**Recommendation interests**. On larger screens, open **Discover → For you**.
Use **Recommendation interests** to add an artist, genre, or phrase. Choose **Use my subscriptions** to preview verified
music creators and credited artists from channels you follow. Review and edit
the suggestions before choosing **Save**. Each profile keeps its own Music
interests. With recommendation learning on, saved interests influence local
ranking and may be used in searches through your Music instance. When the first
interest yields no playable matches, Discover can try one more interest.
Refresh advances through each interest’s search pages. A failed request keeps
the current songs and retries the same page on the next refresh. After the
last page, the next refresh starts that interest again.

With recommendation learning on, saving a catalog song, adding it individually
to a playlist, or repeating an Online search can influence Music recommendations.
**Exclude from recommendations** applies to the source playlist when you save
a song and to the source and destination when you add a song to a playlist.
Autoplay listens carry less weight than songs you choose. Repeated early skips
of songs you chose can make those songs less likely to appear in recommendations.
Search-based recommendations depend on the shared Search History setting.
Turning off Search History or clearing it also removes its recommendation
influence.

Choose **Ignore for recommendations** in a song's actions to keep listening
without those plays shaping Discover. **Ignored songs** in recommendation
settings lets you undo a choice. Earlier plays can be removed back to the
history shown there. Older versions stored combined scores, so the app cannot
identify every contribution made before the upgrade.

When Videre finds several uploads of the same release for Discover, Music
recommendations, radio, mixes, or an Android Auto voice request, it can favor one
that recently played through the current Music instance and account at your
streaming quality. It can also use a verified audio opening or briefly check
other matching uploads. To choose a specific upload, select it in Search.

Until you save a custom order, Explore can move Pop, Jazz, Classical, or
Electronic higher based on genre tags of songs you listen to on your device.
This requires Music history and recommendation learning to be on. Device titles
and file paths stay out of recommendation data.

On touch screens, pull down from the top of **Music Home** to refresh the
current Discover selection, the regional chart, and releases from saved
artists. Music keeps playing during the refresh, and a failed request keeps
the previous results for that section.

While Music Home is visible, it also checks the first page of your regional
chart, or the worldwide chart where no regional playlist is available. It
checks one releases page for each of up to three saved artists. **From your
regional chart** and **Releases from saved artists** appear when the instance
returns usable results. Select a release to open its playlist. **Refresh**
reloads the shelves through the selected instance and favors chart tracks
you have not recently seen in the current Music session. A failed refresh
keeps the previous results for the affected shelf.

Swipe horizontally in **Quick Picks** to move one column at a time. Tap **⋮**
on a song for **Play next**, **Add to queue**, and recommendation feedback such
as **More like this**. Holding a song also opens its actions.
Tapping a song in Quick Picks or Discover music opens **Now playing** while the
song loads. Press Back once to return to the same place in the list. On phones
and tablets the song continues in the mini player.

When your listening history suggests a **Daily mix**, Home looks up related
songs. A mix appears once it has at least four eligible tracks. Tap its cover
to see the track list, play an individual song, or choose **Play all**.

Open **Music → Charts** on a phone or **Discover → Charts** on a larger
screen. Tap a service’s logo to switch charts. Scroll down for the first
50 songs, or use **Open chart** or **Open playlist** for a separate view.
Each profile remembers the source and its market. In the main phone Music
tab, Spotify opens at #1 with **All genres**. Selecting a genre filters that
visit. Tap the Spotify logo again to restore the Top 50. On the compact
header you can also tap **×** beside the genre. Other sources keep their
saved genre choices.

Press and hold a chart song, including its cover, to open the usual song
actions. Choose **Start a mix** to use that recording as the first song or
**Select song** to choose several rows. For charts from other services, Videre
first looks up the recording on your Music instance. If there are several
possible versions, you can choose one.

The four logos come from the services’ app listings.
[YouTube Music](https://apps.apple.com/us/app/youtube-music/id1017492454) ·
[Spotify](https://apps.apple.com/us/app/spotify-music-and-podcasts/id324684580) ·
[Apple Music](https://apps.apple.com/us/app/apple-music/id1108187390) ·
[Amazon Music](https://apps.apple.com/us/app/amazon-music-songs-podcasts/id510855668)

- **YouTube Music** offers public Top 100 Songs and Music Videos playlists for
  Worldwide and supported countries. The picker puts your browsing country
  first when it has a chart. US listeners can also open Top 50 Music Videos
  for Pop, Jazz, Rock, Latin, Hip-Hop/Rap, Dance & Electronic, Hard Rock &
  Metal, and Country & Americana. Videre loads the playlist through your Invidious
  instance. [YouTube Music Global Charts](https://www.youtube.com/channel/UCrKZcyOJVWnJ60zM1XWllNw)
- **Spotify** offers its public Top 50 for Global and supported countries.
  If Spotify sends only part of the list, Videre checks again once and keeps
  any complete ranking already on screen. If only a partial list is available,
  scroll to **Retry** at the bottom.
- **Apple Music** offers Top Songs for supported countries and regions.
- **Amazon Music** offers its weekly Global chart, published through
  [Soundcharts](https://soundcharts.com/en/charts/amazon/worldwide).

Charts keep the publisher's order. On **Apple Music**, choosing a supported
genre opens Apple's published ranking for that genre. [Apple Music Top Pop Songs](https://music.apple.com/us/new/top-charts/songs/?genreId=14)

When there is no dedicated genre chart, a genre filter shows matching songs
at their original ranks in the overall chart. For sources without genre tags,
Videre checks Apple's overall and genre charts where available. In a genre
view, it skips recognizable sets and collections and keeps each song's rank.

If the selected chart has fewer than 50 matching songs, Videre looks for
more in the Apple Music and iTunes Store charts for that genre and market.
Each additional chart has its own heading and ranks. For supported genres,
Videre fills remaining gaps with unranked songs from your Music instance
under **Discover**. The list can be shorter if the sources run out of
eligible songs. **Retry** checks failed genre lookups without reloading
the ranking.

Videre keeps up to eight recently opened external charts in memory for ten
minutes while you browse. **Refresh** requests a fresh ranking and any genre
matches. When filtering a YouTube Music Top 100 chart, genre matching includes
all 100 positions as the playlist loads.

On Spotify, Apple Music and Amazon Music charts, Videre searches your Music
instance using the song title and primary artist. Guest credits and track
length do not affect matching. Videre keeps version labels such as **Live**
and **Remix** so a different performance does not replace the original.

On phones and tablets, chart rows can show cover art from the chart
provider before a recording is matched. For Spotify, Videre looks up covers
as rows come into view. If a cover is unavailable, Videre can use artwork
from the matched recording through your Music instance.

Videre checks visible rows first. Tap a song to finish the search. When the
artist's verified release has an audio source, the player can open its
YouTube video ID directly. Videre prefers studio recordings and official
audio over music videos. It can reuse a recent match on another chart or try
a second matching upload if the first one fails.

When you tap a song, Videre can recheck a verified artist’s upload if the
instance left out its audio details. With automatic backend fallback enabled,
Videre can check the same recording on other backends of your chosen instance
within your retry limit. If none returns usable details, choose **Retry** or
**Instances**. Your saved backend stays the same.

Open **Versions** to compare uploaders and track lengths. Videre asks before
playing a different performance or another publisher’s lyric upload. Tap the
performer's name to find more of their music.

With Music history enabled, Videre can check a public recording you recently
played before searching again. It verifies the recording against the current
chart entry and instance. Pausing history or removing the listen stops reuse
of that history entry.

Tap the search icon beside an unresolved song to search its title and artist.
If you tap a song and the lookup fails, the available actions appear below
its row on touch screens or in a dialog on TV. If Videre found the song but
couldn’t confirm playback, **Retry** checks the audio again. Use **Other
versions** to look for another recording or **Search Music catalog** to
choose a result yourself. An instance cooldown can temporarily limit these
actions. The song keeps its original chart rank.
In the full chart, **View chart source** lets you view or copy the source
address when available.

Under **Explore by saved artist**, choosing an artist switches to songs already
found for that artist. The artist search skips songs already saved to your
profile. Online Songs search checks the instance's Music category when
**Music only** is enabled.
If a song lookup fails partway through a search, verified results stay
available while **Retry** checks the incomplete page again. Clearing your
query clears the results. When editing a search, dismiss the suggestions to
return to your previous results.

If a Topic channel has no uploads, try **Search music by artist name**.
You can choose **Search all videos for this artist** to widen the search.
Artist mixes and radio can also use the artist's own uploads when the
popular songs list is unavailable.

**Albums** checks one more page automatically if the first page contains
only other kinds of results. When **No albums on this page** appears, you
can still choose **Load more**.

**Discover music** shows three rows of three songs per page. Swipe left up
to four times to browse up to 45 songs. You can tap a song as soon as it appears.
General and saved-artist searches look for official audio first. Among the
results, Discover favors credited album tracks and verified Topic releases,
then verified official audio. A music video can still fill a slot. Videre
compares the artist, title, edition, album and length before grouping uploads.
A music video can run a few seconds longer than the song.

When the Invidious search page has enough clearly identified releases,
Videre can display them straight from that page. The instance may omit
the Music category from search. A credited album track or verified
publisher's Topic or official audio listing can still appear as a preview.
Your filters apply first. Live, upcoming and explicitly non-Music listings
are excluded. For ambiguous results, Videre looks up individual details.
Background checks remove previews if the full category or your filters
rule them out. Preview descriptions stay with your profile and connection.

Your selection takes priority over background audio checks. If a check is
inconclusive while the grid is loading, Videre limits further checks to one
at a time until the catalog catches up. Unavailable songs make room for
replacements. If a check is inconclusive, the song
remains selectable. While Discover stays open, Videre can try once more
with fresh stream details after at least 15 seconds. These retries run one
at a time when the initial checks and catalog requests have settled.

Videre saves up to 45 song descriptions per selection for your profile and
Music connection. When you return, the grid can show these songs straight
away while current availability is checked. A cached description does not
authorize playback. Personal interest selections stay in your profile and
are not restored while Music history recording is paused.

Discover checks up to 20 candidates from each search response and prepares
one page ahead as you swipe. The visible page takes priority over previews
of charts, genres and other artists. The grid can be shorter if the instance
asks Videre to wait, two consecutive pages add no eligible songs, or the
selection reaches 15 search pages.

Explore prepares small previews for up to four visible genres, skipping
genres that can open directly from a chart or curated playlist. If there is
no chart or it has fewer than 50 eligible songs, Videre looks for a public
genre playlist through your Music instance. US sources include YouTube Music lists for House, Lo-Fi,
Opera, Trap, Salsa and Bluegrass, The Ambient Zone for Ambient, Vevo for Afrobeats,
Deutsche Grammophon for Classical and Redlist for Blues. On NerdVPN and
DVB, Videre tries a regular public playlist first for genres where a mix
can repeat songs or fail to load. These are unranked
Discover selections. Videre checks the publisher, playlist ID, genre and
visibility. Videre can check later pages when the first page contains too
many unavailable songs, sets or duplicates. If a public list has disappeared,
Videre can try another list. If a later page is missing, songs already checked
still count toward the 50.
An access denial or a server cooldown stops the lookup.

Repeated pages stop a playlist lookup. If more songs are needed, Videre
searches the same instance for individual recordings. It favors official
audio and credited tracks. For Techno, Trance, Dubstep, Ska and Drum and Bass,
it searches for official music videos first because general searches often
return DJ sets. World searches keep the words “world music” together. Videre
checks titles and tracklists for collections and allows long individual works.
When a song or artist shares a genre's name, Videre looks for other evidence
that the search result belongs to the genre.
If a page yields few new songs, Videre can try another phrase sooner. It tries
up to three phrases and reads at most 60 pages in total. Availability, filters and
instance limits can still leave a genre with fewer than 50 songs.
Same-route metadata retries can add requests when the instance fails. On onion
or SOCKS connections, candidate checks run one at a time. On other connections,
the Discover grid starts with two detail requests at a time and can adjust
between one and three. A slow request can finish while another song is
checked. After repeated timeouts, Discover pauses for ten seconds. If you
are still viewing that selection, it can make one automatic recovery attempt.
If another screen covers the selected genre, its scheduled retry waits until
you return.
On NerdVPN, Videre spaces out background catalog requests and observes the
account's cooldown after a rate limit. An instance cooldown stops further
checks and keeps tracks already verified.
Press **Refresh** for another selection or **Retry** after a connection failure.
Session changes discard old results. An unavailable instance never causes a
direct catalog fallback.
Discovery uses the instance's original titles and artwork without optional
DeArrow enrichment or related-video lookups. Your content filters apply to both
search candidates and verified details; editing those manual filters invalidates
the shelf.

On phones and tablets, **Keep selection offline** saves the displayed Discover
shelf for the active profile. The app downloads discovery audio privately in
Data Saver quality and follows the profile's Wi-Fi setting. Discovery storage
uses the configured playback-cache limit as its own ceiling. **Play offline**
plays the files the device can read. Use **Update offline selection** for a
manual refresh, or enable **Refresh automatically on Wi-Fi** to let Android
schedule updates. Videre checks replacement files before publishing them.
You can see the last successful refresh in the offline selection controls. Choosing
**Stop keeping offline** releases discovery files while preserving explicit
downloads and files still needed by a playlist set to Keep offline.

Under **Settings → Browsing → AI content filters**, choose **Off**, **Label**,
or **Hide** for AiSList block entries, AiSList warnings, and the separate AI
music list. When adding a first Invidious instance, setup preselects **Hide** for
AiSList block entries and **Label** for warnings. You can choose either rule's
action before continuing. The separate AI music list starts off. AiSList
applies to YouTube browsing and Music songs. The AI music list applies to song
search and discovery in Music.
Videre matches the uploader ID or available channel handle locally. Music can
miss credited artists whose tracks appear under another uploader, and upstream
lists can contain mistakes. Use **Show hidden** to reveal filtered results for
the current list, or **Allow this channel** in the match label to save an
exception for that source and profile. Saved music, playlists, history, and
downloads remain accessible.

Videre checks enabled lists automatically on launch and when you return to the
app, usually about once a day. Enabling a rule also checks the list if it has
no verified copy or is due for an update. Videre downloads a snapshot on first
use and when a newer version is available. If a check fails or you are offline,
it keeps using the last verified list. Routine list changes arrive through
Flow's daily mirror without a Videre update.

[Flow](https://github.com/Flow-Tube/AIlist) publishes signed snapshots of
[AiSList](https://github.com/Override92/AiSList) under
[CC BY-NC 4.0](https://github.com/Override92/AiSList/blob/main/LICENSE) and a
converted music list made from [Soul Over AI](https://github.com/xoundbyte/soul-over-ai)
([CC BY 4.0](https://github.com/xoundbyte/soul-over-ai/blob/main/LICENSE.md)) and
[Spotify AI Blocker](https://github.com/CennoxX/spotify-ai-blocker)
([MIT, © 2026 CennoxX](https://github.com/CennoxX/spotify-ai-blocker/blob/main/LICENSE)).
Flow combines and converts the music sources to YouTube channel IDs.

Home does not load the instance's trending feed. Current Invidious versions route
the former `type=Music` trending request to general livestreams, which caused
unrelated videos to appear as music in [issue #33](https://github.com/DVBeckwitt/Videre/issues/33).
The production music catalog therefore treats that feed as unsupported instead
of relabeling the response or falling back to another service. See the
[Invidious trending implementation](https://github.com/iv-org/invidious/blob/9f0b4c89f7a564c1e34ac00cca6cb8ae8f5bd7c9/src/invidious/feeds/trending.cr).
The existing browsing-country setting applies to Search and discovery.

## Browse and listen

Search **Songs**, **Channels**, or **Playlists** through Invidious. Songs use
the server's video search; Channels use channel search and show that channel's
popular uploads. When the selected instance offers release playlists for the
channel, the artist page shows **Releases** above the uploads. Select a release
to open its public playlist. When the instance confirms a Topic channel,
Videre can show its uploads and releases even if the channel details are
unavailable. If its popular uploads are empty or unavailable, **Recent uploads**
shows recordings from the channel overview or its uploads playlist when the
instance supplies matching channel IDs. Artist releases, Topic uploads, and
search results within an artist load more as you scroll or move D-pad focus
toward the end of their section, when the instance supplies another page.
If the instance has no uploads available for a Topic
channel, **Search music by artist name** opens a Music-only search on the same
instance. Back returns to the original channel.

Public playlists retain the server's track order. Selecting a song starts from
the beginning. **Resume listening** continues the saved Music session at its
saved position.

Public playlists, including `OLAK5uy_` IDs, use Invidious's standard playlist
endpoint. Public playlist pagination merges overlapping pages by source position
while retaining repeated recordings at different positions.

Opening a saved mix with an `RD` ID shows the first batch from your Invidious
instance. When you play a supported mix, Videre asks the instance for more songs
as you listen, aiming to keep ten distinct songs ahead. The mix can run out when
the instance has no more eligible tracks to offer.

On a wide tablet, a collection opens with its information and actions beside
the track list. Scroll each pane independently. Back returns to the previous
Music page. On narrower screens, the information and tracks share one page.
Reopening an eligible public artist page, album, or playlist can show its
recent information while the instance refreshes it. Album and playlist
previews can show up to 12 visible track titles. Playback and library actions
become available when the current catalog response arrives. The preview
expires or clears if access changes.

Selecting a track in a public or local playlist keeps the playlist in the
queue, including earlier tracks and repeated occurrences. On a public playlist,
**Play all** becomes available as soon as a playable song arrives. Later tracks
join the queue in playlist order as pages load, even after you leave the page.
If you start a cached Top 100 while it refreshes, the queue keeps the ranking
you chose. Reopen the chart to play the new ranking.
**Resume playlist** becomes available when your saved occurrence arrives.
It returns to that position independently of the last Music session. Progress
indicators use the same per-video resume position as Videos. Each profile keeps
separate Music and Video histories. Open **Music → Library → Music history** to
see what you played from Music. Playing a video in audio-only mode keeps it in
Video history. A recording played from both sections appears in both lists.
Removing it from one list preserves its entry in the other and its resume
position.

Select the instance beside the song title in Now Playing, or open **Song
actions → Switch instance** to choose a saved account for the current
recording. In a saved playlist, **Play on another instance…** starts that row
on the chosen account and keeps the playlist in the queue. Other eligible
public entries follow the Music **First choice** and backup settings. When an
eligible public playlist row omits a recording's visibility, Videre checks it
on the original account before using another instance.

For the original purple colors, choose **Settings → Appearance → Color palette
→ Classic purple**. The choice also applies to the Music player.
For Gruvbox Light, choose **Gruvbox** in the same palette menu and set
**Theme** to **Light**. Choose **Follow system** to switch between the light
and dark palettes with the device.

Tap an artist name in Music Search, on a song card, in Charts, or in Now
Playing to browse the artist’s songs and releases without changing your
queue. On phones you can also tap the artist in the mini player. Choose a
performer if a song has several credits. For a Topic credit, Videre looks
for a matching artist on your Music instance. If several
verified artists match, you can choose one. If there’s no confirmed match,
Videre looks for recordings from the original credit’s channel.

In Now Playing, Videre can recover a missing artist link from a matching
Topic uploader if exactly one artist matches. If only a name is available,
Videre opens the artist’s music when the search returns one exact match.
Otherwise you can choose a result or edit the search. For an older name
ending in “- Topic” without a channel ID, Videre searches **Music only**
using the artist’s name.

When an upload title starts with the artist’s name and a dash, the player
can show the song title first. Edition labels and custom titles stay intact.
Long song titles wrap across lines. At large text sizes, scroll Now Playing to
read the complete title and reach the controls. The displayed title, artist
and known source follow the selected song when you skip. Reduced or disabled
motion makes that change immediate.

On Android, Now Playing shows **Explicit** or **Clean** when the playing
MP4 or M4A file carries a recognized content advisory. Untagged files and
tracks from the current online catalog have no badge.

Open **Song actions** in Now Playing for **Add to playlist**, **Open artist**
when Videre has an identified artist, and the other actions for the current
song. **Remove from** names the local playlist when Videre can verify the
playing entry's membership. It removes that membership while playback continues.

Tap the source under the song credits to reopen its playlist or album. Choose
**Open album** or **Open playlist** when both destinations are available. Back
returns to the player and the same playback session. For indexed device music,
hold the mini player’s title or artwork to open its album at the current song.

When a song has a matching music video, tap **Video** beside **Lyrics** to
watch it in the artwork area. Tap **Cover** to switch back. Both views share
the song’s audio, playback position and queue. Videre can use the playing
upload itself or find an official video for the same recording on your
selected instance. Local songs and audio-only downloads keep their artwork.

On a phone, tap the mini player’s title or cover, or swipe up on it, to open
**Now Playing**.
**Sound** and **Versions** (when available) stay within reach as you scroll.
Drag along the timeline to see the lyric at that point if the song has synced
lyrics. Release to seek.
In Music settings, choose **Mini-player layout** and **Mini-player shortcut**.
**Automatic** keeps the usual layout. **Compact** puts Save beside Play for
catalog songs when there is room. **Transport** puts playback controls next to
Play. You can assign **Next**, **Repeat**, or **Shuffle** to the shortcut.
**More** keeps extra actions available on narrow displays.
Tap **Queue** at the bottom of Now Playing or swipe up on the same strip.
Swipe down on the queue header or press Back to return to Now Playing.
Choose **Share queue** to invite guests on the same local network. A guest can
scan the QR code or open the displayed address in a browser and enter the
code. Their selections go to the end of the playing queue. The host can remove
a guest or end sharing from the same menu.
Swipe down on the Now Playing header to return to the mini player.
On wide touch layouts, the queue stays beside Now Playing.
The queue shows its source when available, the song count and the combined
duration of the displayed entries. Repeated songs count each time they appear.
If some durations are missing or a playlist is still loading, **Known duration**
shows the sum of the entries with a known length.

**Start related radio** plays the chosen song and looks for related tracks.
If that song is already playing, it continues from the same position.
**Start a mix** builds from an online song. On an online artist page, choose
**Build artist mix** and select up to three artists.

Related radio and generated song and artist mixes aim to keep ten distinct
eligible songs ahead as you listen. New songs join the end of the queue, and
eligible songs you've added count toward the ten. Related radio adds songs as
their audio is verified and keeps them queued if a later lookup stalls.
If loading more songs fails, the songs already queued remain available.
In **Queue**, choose **Retry** when it appears.

**Settings → YT Music → Queue & controls → Mix similar songs into radio**
starts off for each profile. When enabled, radio can mix in a suggestion
after three regular songs. For a public seed, it sends the artist and title
to ListenBrainz Labs or, in builds configured for Last.fm, to Last.fm first.
Videre looks up the suggested recording on your Music instance and decodes
its audio opening on Android before adding it. If the provider or recording
is unavailable, radio continues with its usual songs.

In **Queue**, use **Steer mix** to adjust artist variety. With recommendation
learning enabled, you can also favor familiar songs or new discoveries.
Tracks left out of the upcoming selection can still appear in a later refill.
If you undo a queue removal, restored mix tracks can be steered again.

The queue stays in place when the next playing row is already visible. If the
row is offscreen, the list waits for an active scroll or drag to finish before
revealing it. Tap **Jump to current song** in the queue to return to that row.
Each queue row has a song menu, including the current song and rows in a
locked queue. The lock protects moving and removing entries. With the queue
unlocked, drag the current song by its handle or choose **Move up** or **Move down**
from its menu. Playback continues from the same position, and **Previous** and
**Next** follow the new order. Use **Select all**
and **Deselect all** to change a selection without leaving selection mode.
With at least two upcoming songs and the queue unlocked, use **Sort upcoming**
to order the next tracks by title or artist in either direction, including
while Shuffle is on. Ties stay in playback order, and the current song keeps
its position. **Resume listening** in Music Search restores the saved order.
**Play next** and **Add to queue** copy selected catalog songs or device files
into the queue in the order shown, without interrupting the song that's playing.

Open **Queue options** to see how many upcoming songs are available offline.
Each occurrence counts when its full audio is available on this device.
Buffering the beginning of a song leaves it out of that count. On phones and
tablets, choose **Download upcoming songs** to download the missing eligible
songs in playback order. Repeated uploads share one transfer. The audio download
dialog lets you choose the format and Wi-Fi restriction, with SponsorBlock
removal enabled by default. **Saved queues** is also available in this menu.

Tap the cover to play or pause. Swipe the artwork or mini player to move
to an adjacent song in the queue. The full cover shows the neighboring song
as you pull it into view. A short, slow drag returns to the current song.
On phone and tablet, the expanded cover grows while playing and shrinks while
paused. The whole artwork frame remains touchable. With reduced or disabled
motion, the cover changes size immediately.
Turn off **Swipe artwork to change songs** in Music settings to use the cover
without horizontal track changes. The mini player keeps its swipe gestures.
Turn on **Double-tap artwork to seek** to skip back on the cover's left half
or skip forward on its right half. On songs that can seek, the gesture uses
your selected seek interval. A single tap plays or pauses after the
double-tap window.
Under **Settings → YT Music → Buffer upcoming songs**, choose **Off**, **1**,
**3**, or **5**. The default is three. Videre follows the queue's playback
order and uses available device files, downloads, and cached audio first.
This setting controls how many song openings Videre prepares. Radio and mixes
can fill their upcoming track lists with this setting off.
New openings share the playback cache and follow **Download on Wi-Fi only**.
The next song can use the existing standby player when the current song ends.
If the instance reports that an upload is unavailable, preparation can use
a matching upload of the same recording. The song keeps its queue position.
The player shows **Playing another upload** when it switches and uses that
upload's SponsorBlock timings. If Videre finds plausible versions and cannot
identify the recording confidently, use **Choose another version**.

**Settings → YT Music → Queue & controls → Preload song details while
browsing** starts off for every profile. If you turn it on, Videre can send
eligible public song IDs before you tap. The Music **First choice** instance
receives those IDs, or the current instance if you use it for Music. Each
lookup requests song details only and follows your configured network route.
The preference stays with the active profile, outside portable backups.
Lookups follow **Download on Wi-Fi only** and pause when Music history
recording is paused, **Buffer upcoming songs** is off, or the instance asks
Videre to wait.

On phones, tablets, and desktop, preloading can check up to two visible songs
across the current search, shelves, or collection after scrolling stops. With
**Buffer upcoming songs** set to **1**, it can check one song. On TV, only the
focused song can qualify. A row must be at least two-thirds visible on the
active browsing screen. Videre usually waits 750 milliseconds after scrolling
or focus settles. One lookup can start after 300 milliseconds for a focused
song on TV or a focused or hovered song on desktop. The same shorter wait
applies when the first song on a Discover page or in online Music search
results is fully visible. The limit is six lookups per minute, one at a time,
with a 15-second timeout per metadata request.

Videre holds up to 16 sets of prepared details in memory for up to 30 seconds.
It can reuse a response of 512 KiB or less when the instance's cache rules
allow it and the stream links have time left. An ordinary tap can use ready
details once on the same profile, instance account, and connection. If a
lookup for the selected song has already been sent, playback can wait up to
200 milliseconds before starting its own request. A valid reply from the
earlier lookup can still start playback while the new request is in progress.
Once a reply is accepted, Videre cancels the other request if nothing else
still needs it. Access restrictions and instance cooldowns apply during the
handoff.

Selecting the same public song again can reuse details fetched when you last
played it, once Videre has confirmed that playback advanced. It holds details
for up to six recent songs in memory, usually for 30 seconds from the response.
The instance's cache rules can allow up to two minutes. The details expire
sooner when required by the server or the stream links. Reuse requires the same
profile, instance account, and connection. Pausing Music history clears these
details. An explicit retry requests fresh details.

On Android, **Preload song openings while browsing** is a separate option under
**Settings → YT Music → Queue & controls**. It starts off and requires both
**Preload song details while browsing** and **Buffer upcoming songs**. With
this option on and Wi-Fi available, Videre can start one song-detail lookup
after 100 milliseconds. On phones and tablets, the leading song in an eligible
shelf or list must be fully visible. This includes the leading Online Songs
search result and the first card on the current Discover page. On Android TV,
the shorter wait applies to a focused song. Other lookups follow the waits
above.

On Wi-Fi that Android classifies as unmetered, Videre can cache up to 256 KiB
from the start of the preferred audio-only format for each of up to two
eligible visible songs. With a one-song buffer or on TV, only one qualifies.
Videre
requests audio through your Music instance one opening at a time, at most
twice per minute. Queue preparation takes priority. Discover can verify the
same opening while Android buffers it. Selecting that exact stream lets the
player reuse the pending read, with up to 200 milliseconds of extra wait.
Other browsing reads stop when you select a song or leave the screen.
Playback may need the network to continue.

**Preload from approved media hosts**, in the same section on Android, starts
off for each profile. It requires **Preload song openings while browsing** and
its prerequisites. If your Music instance directs an opening request to a
media host you've approved for that instance, Videre can follow it through
your configured network route. The same unmetered Wi-Fi and browsing limits
apply, including up to 256 KiB per opening. The host can see the connection's
IP address and which song was requested before you select it. Videre keeps
these bytes briefly in memory only.

**Preload song playback while browsing** also starts off for each profile.
With **Preload song openings while browsing** and its prerequisites enabled,
Videre can briefly use an Android audio decoder to prepare one eligible
public song while browsing on unmetered Wi-Fi. It prepares the player in a
paused state from the buffered audio. Videre can reuse it when you select the
prepared stream. The Music instance can see the song
request and the connection's IP address before you make a selection. The
same applies to a media host that serves the opening if you separately
enabled **Preload from approved media hosts**. Pausing Music history stops
this preparation. Enable the option again if you restore the profile from a
backup.

Under **Settings → YT Music → Queue & controls → When a song can’t play**,
the default is **Find and play another version**. Videre looks for a matching
upload of the requested recording first. If the recording is unavailable,
it can try another performance by the same artist, followed by a cover
identified with the original song and artist. A failed opening lets the
player try the next match. If it runs out of playable matches, the queue moves
on. Choose **Skip to the next song** to skip without searching.
Profiles that had **Skip unavailable songs during autoplay** enabled start
with **Skip to the next song** selected.
Return to a skipped song and choose **Find another version** to search for
that song yourself. If the instance is down or asks Videre to wait, the queue
waits with it.
If playback of a device file or download stays stalled, Music can skip to the
next song during autoplay without searching for another version.

If a verified song's stream returns a web page or invalid audio, Videre can try
a limited set of verified uploads of the same recording on the same instance.
For liked songs and Music playlists, an imported upload is a starting point.
Videre can look for the same recording through your Music instance while it
loads the original. It checks the artist, title, edition, duration when known,
and available audio. A verified or recently played opening can start directly.
If the search is slow, Videre can use the playable original.

Automatic matches last for one play. Your likes, playlist order and duplicate
entries stay intact. A version you explicitly choose during playlist import
stays selected. Device files and explicitly chosen downloads play directly.

In **Queue**, choose **Prepare upcoming songs** to check the upcoming window.
If a song fails, open its row menu and choose **Retry preparation**.
If the opening fails to buffer, retry requests a fresh stream URL. If the
instance asks Videre to wait, preparation resumes after its retry delay.
You can still play a song normally when its opening could not be buffered.
**Start buffered** means its opening is ready and playback may need the
network to continue. **Available offline** means the full recording is
available locally. The playback cache can evict prepared audio as it fills.

With the phone locked, queue autoplay follows the same order and song
transition settings. Use the lock-screen media controls to pause, resume
or skip a song.

In the expanded Android media controls, tap the square **Stop** button to
close the player. On Android 13 and later, the remaining space favors
**Like** or **Unlike** during playback and **Save to playlist** while paused.
If **Start related radio** doesn't fit, open **Song actions** in Now Playing
for an eligible online song.

On **Now Playing**, choose **Other versions** to look for another performance
of an online song. The list identifies each performer and shows matches as
their audio becomes available. Select a version to play it in the current
queue position.

With Music learning enabled, listening time and skips for a cover count
toward the performer you heard. An equivalent upload of the same recording
keeps the original song’s credit.

In **Now Playing**, tap the heart to like or unlike the song. **Passage
bookmarks** opens the timestamp list for a track that supports seeking. Tap
**Add bookmark** to save the current position, or tap an existing bookmark to
jump to it. **Song actions** groups queue, library, and other track options.

For rewinding within a song on Android, the audio player keeps up to 90 seconds
of recently played audio in memory. The available window can be shorter for
high-bitrate tracks. Seeking further back uses the normal playback source.

Under **Settings → YT Music → Song transition options**, choose how queued
songs change automatically for your profile. **Seamless** is the default and
starts the next song as soon as it is ready. **Pause between songs** inserts
silence. **Fade out then in** lowers the ending song’s volume, then raises the
next song’s volume from silence. **Crossfade** plays both songs together as the
first fades out and the next fades in. For any timed mode, **Transition duration**
can be set from 1 to 10 seconds and defaults to 3 seconds. Fades shorten for
very short songs. Crossfade begins once the next song has buffered. Tapping
Next or swiping still skips immediately.

On Android, **Seamless** can join album tracks on the same player timeline.
This works with compatible device-library files and verified Music downloads.
A fully cached MP3 can also join when Videre confirms the exact recording
and finds its encoder trim information. Tracks must use matching audio output
settings, including sample rate and channel count. Other combinations use
the ordinary song transition.

AAC and WebM/Opus use the ordinary transition. In Android tests the AAC
decoder retained some final padding, and the WebM/Opus decoder did not report
enough information to trim the end reliably. [Android album measurements](verification/android-gapless-albums.md)

When you choose another song yourself, two settings under **Playback and sound**
let you choose the overlap. Set **Crossfade when the song you choose is ready**
for songs the player has already buffered. Set **Crossfade when the song you
choose needs to load** to keep listening to the current song while the new one
loads, then fade between them. Each setting accepts **Off** or **1–10 seconds**
and starts at **Off**. Search Settings for **manual crossfade** to find both.
You can press **Back** immediately after selecting a song and keep browsing
while it loads. Choosing another song replaces the pending selection.

Music playback keeps song titles, artists, albums, and artwork in the player,
queue, local playlists, offline downloads, and Android media notification.
Shuffle, repeat, seeking, playback speed, and the sleep timer reuse the existing
player. The audio decoder remains mounted when the artwork player is minimized
or expanded. TV uses focusable audio controls with the same playback engine.

Turn on **Settings → Video player → Remember playback speed and pitch** to keep
separate values for Music and video in your profile. In Music, open **Sound**
to adjust either value or use the Android equalizer. On phones and tablets,
the shortcuts at the top of **Sound** take you straight to each control.
**Bass boost** and **Treble boost** adjust the appropriate
device bands; individual frequency sliders use the device's actual gain range.
**Reset equalizer** returns the bands to flat and disables the effect. The
equalizer starts disabled, applies only to Music's current audio session, and
resets when playback closes or accounts change. It does not change system-wide
audio settings or edit downloaded files. Devices without a working equalizer
show an unavailable state while speed, pitch and playback remain usable.

## Local library and downloads

**Library** has filters for **Playlists**, **Songs**, **Channels**, and, on phones
and tablets, **Downloads**. Use **Save song**, **Save channel**, or **Save playlist**
to bookmark items in the active Videre profile. Bookmarks do not download audio.
You can remove a bookmark from Library or its detail page.

In Library's **Songs** tab, tap **Search saved songs** to find bookmarks by
title or artist in grid or list view. A matching song plays at its place in
the full collection, in the current sort order. Back closes search and
restores your previous browse position.

Hold a saved song to open its actions in either layout. Choose **Select songs**
to pick several songs. During a search, **Select all** selects the matches.
The selection menu offers playback, shuffle, queue, playlist and download actions. Playback
and queue additions follow the current sort order unless you choose Shuffle.
Closing selection returns to the same query and position.

Album bookmarks from earlier versions remain stored and included in backups for
import/export compatibility, but are hidden from the active library. Their
YouTube Music album browse IDs are not opened. Existing local playlists,
downloads, saved playback, and album labels attached to songs are preserved.

Use **Save to playlist** on a song or collection to choose or create a playlist
on this device. Collections are added in order; existing songs are not duplicated.
Library's Playlists filter includes these local Music playlists and bookmarked
public playlists. Local playlist pages show their Music tracks and provide
**Play all**, **Resume playlist**, and collection actions. Use **Search
playlist** to find songs by title or artist as you type. Selecting a match
starts it at its original place in the full Music queue. Back closes the
search and restores the previous scroll position.

Hold a song to open its actions. Tap **Select songs** to pick several songs.
In search, **Select all** picks the matches, and **Deselect all** clears the selection
without leaving it. Actions for selected songs can start a new queue, shuffle
it, add the selection to an active Music queue, save the songs to a playlist,
or download eligible audio. Play and queue actions keep playlist order unless
you choose Shuffle. Back closes selection first and returns to the same query.
Use **Remove from playlist** in a song's Music actions to remove it from that
local playlist.

Use **Delete playlist** on a local Music playlist to move it to **Recently
deleted playlists**. Open that list from the Music Library toolbar in **All**
or **Playlists**, and choose **Restore** on the playlist you want back. It
returns to its saved position with the same identity and tracks in their
original order, including repeat entries.

Deleted playlists are available for 30 days in the same profile on this device.
Expired copies and their custom covers are cleared on the next local playlist
write. Portable backups include active playlists. Replacing your library from
a backup clears the device's recently deleted playlists for that profile.
Watch Later and server playlists are outside this recovery flow.

These operations belong to the active Videre profile. Switching profiles closes
an open save dialog and stops any remaining collection operation.

When signed in, choose **Save a copy on server** on a fully loaded playlist to
create a private copy in the selected Invidious account. After **Saved on
server** appears, open the app’s main **Playlists** list and look for the
copy labeled **On your server**.

If Invidious returns HTTP 500 while adding a song, Videre checks which songs
it already saved and resumes once automatically. If the song still fails,
Videre shows its name and position. **Resume server copy** continues from the
saved entries in that same playlist.
If you deleted the previous server copy, choose **Create a new copy** to
replace it. If the server did not confirm creation, check the server playlist
list before choosing that action.

Library backups include these saved items. **Merge** combines Music bookmarks
and local-playlist markers, keeping the existing copy of a duplicate. **Replace**
replaces the included local data. An import exceeding the combined Music library
limits fails without partially changing the destination library.

**Download audio** queues songs through Videre's existing download manager on
phones and tablets. Downloaded Music retains its labels and can play offline.
Library's Downloads filter shows Music downloads for the active profile, with
progress, pause, resume, and retry controls. Use **Search downloads** to find
tracks by title or artist, including jobs that are still downloading. Playing
a completed match starts at its place in the full completed-download queue.
Hold a completed song to open its actions. Choose **Select songs** to select
several jobs. **Select all** selects the current matches. Play, Shuffle and the queue actions use
completed files from the selection. **Remove downloads** asks for confirmation
with the selected job count and applies to completed and incomplete downloads.
Use **Sort by** to choose Default order, Title, Artist, Album or Duration,
then Ascending or Descending. The active profile remembers both choices.
Playback follows the displayed order. The Downloads header summarizes the
lengths of completed files and shows **Known duration** when only some
lengths are available.
The Wi-Fi preference, retry, and profile ownership rules apply. TV does not
offer downloads.

Music downloads select the highest available compatible audio bitrate by default.
If a stream disappears or redirects off the selected instance, Videre can try
another stream for the same audio track on that instance. Automatic format
selection can also extract audio from a compatible combined MP4. A download
keeps the account and instance where you started it. The playback backup
instance setting applies to streaming.

Under **Settings → YT Music**, choose **MP3** (the default), **Opus (Best quality)**,
or **M4A (AAC)** for the saved file. Opus preserves an Opus source in an Ogg file.
M4A preserves an AAC source. Videre writes the available song title, artist
and album into the file. The output format applies to new downloads and explicit
exports.

On Android 10 and later, the default Music destination is **Music/Videre**.
Select this folder in another player to discover the songs. On Android 7–9,
choose a shared folder when prompted. Under **Settings → Download folders**,
**Audio downloads** can use private app storage or a chosen folder independently
of **Video downloads**. Changes apply to new downloads. To share an existing
private song, open **Downloads** and choose **Export a copy of this song**.

**Music → Library → On this device** combines playable Music downloads from
the active profile with audio indexed from your device. Private downloads can
play here before you grant device-audio access. **Downloads** remains the
place to check progress, pause, retry, export, or remove downloads.

On Android, allow notifications to see progress, transfer speed, and the result
of a Music download you start. Tap **Retry** on a failure notification to put the
same job back in the queue. If the song already has a video download, manage it
in Watch Downloads. An existing audio download can appear in Music Downloads
with the song information from Music.

**Choose a folder** grants access to that folder and its subfolders. **Use
Android music library** asks for audio permission and shows files indexed by
Android. The selected device source is available across Videre profiles.
Videre keeps a device-local index and loads tags and artwork in the background.
You can play songs while the library updates.

To play a concert or album split by a CUE sheet, use **Choose a folder** and
grant access to the sheet and its audio. Referenced files must be beside the
sheet or in its subfolders, with matching filenames. Open the sheet's album
to play its tracks in CUE order. The original audio file is still playable.

In **Manage music locations**, choose **Add folder from document provider** to
add a folder from a provider already set up in Android's picker. Videre lists
files in that folder and opens the selected audio for playback. A remote
provider may need a connection, and seeking is available when the stream
supports it. If a provider is temporarily unavailable, check its connection and
retry the location. Use **Reconnect to restore access** if its grant was
revoked. Offline indicators require a verified local copy.

If Android verifies that an indexed row and a completed download point to the
same file, the device row represents both. Separate files with identical tags
remain separate. Hiding that device row also hides its verified download alias
from **On this device**.

Search as you type by title, filename, artist or album. Choose **Artists**
or **Albums** to narrow the list using the indexed tags. Starting a song
plays the filtered order at that moment. Changes to the search do not
rearrange music already playing.

Use **Sort** to choose the field and direction. When Android cannot provide
the date a file was added, Videre uses the date it first discovered the file.
Standalone downloads with no indexed date appear after dated files in date sorts.
The song menu offers **Rename file** for supported files, with an Android write
prompt when required. This changes the filename and preserves embedded tags.
Forgetting the library leaves your audio files in place.

Choose **Edit tags** in a device song’s menu to change its embedded title,
artist, album, album artist, genre, release date, or track and disc numbers
with optional totals. Enter the release date as YYYY or YYYY-MM-DD. ID3v2.4
files also accept YYYY-MM. An ID3v2.4 recording date stays in the file and can
still supply the library date after you clear the release date.
Clear both fields to remove a number and its total. This works for MP3 files in
Android's music library or an Android storage folder with enough room in an
existing ID3v2.3 or ID3v2.4 tag. Android may ask you to approve changes to the
song or select the same storage folder again. Saving keeps the file in place and
preserves the audio and unedited tags. **Choose front cover** or **Replace front
cover** stages a JPEG or PNG for that file. **Remove front cover** stages removal
of its embedded front cover and preserves other embedded pictures. Confirm the
change with **Save**. If the image won't fit in the existing tag, choose a
smaller image. A separate legacy tag, if present, can still supply a value after
you clear its ID3v2 field.

Open a device album and choose **Edit album tags** to edit several source files.
Select the tracks and choose shared album, artist, genre, or release tags.
Edit track and disc numbers on their own rows. Supported files can also share a front cover change.
**Review changes** shows the edits by file before you apply them. Android may
ask for write access as each file is saved. **Stop after current file** leaves
the remaining files untouched. The results show which files saved, were skipped,
or need attention.

To save lyrics for other players, open the local song’s **Lyrics** reader and
choose **Edit plain lyrics** to save a draft to your profile. In the device song’s
menu, choose **Edit tags** and then **Embed plain lyrics**. Review the language
and optional description before writing. Videre replaces the embedded lyrics
entry with that language and description, or adds a new entry if there is no
match. The edit needs write access and enough room in the existing ID3v2 tag.

Choose **Hide from this library** in a device song’s menu to leave it out of
browsing and search for the active Videre profile. Use **Undo** immediately,
or open **Hidden files** in **On this device** and choose **Restore** later.
Hiding leaves the audio file, its permissions, and any existing queue entries
in place.

Open **Library exclusions** in **On this device** to turn on **Hide voice
recordings** or exclude a listed folder and its subfolders. On Android 12 and
later, the Android music library can identify voice recordings. Audio without
that classification stays visible unless a folder rule applies.

Open **Excluded files** and choose **Keep in library** to recover an individual
file with a verified identity. Its song menu offers **Remove keep override**.
Library exclusions apply per profile and affect new queues built from visible
rows. Music already queued can continue playing.

Tap a song to play the displayed list from that song. **Play next** inserts
the song after the current track and **Add to queue** appends it. Either action
starts a local queue if you're listening to nothing. Videre asks before
replacing an active Watch or podcast session. A Music queue can include songs
from the selected instance, Videre downloads, and device files. In **Queue**,
you can drag tracks above or below the playing song, or choose **Move up** or
**Move down**. You can add the same file more than once. If Videre detects that
a queued download is missing, its row shows **File unavailable**. You can still
remove that row. For audio stored on this device, the queue, speed and pitch
controls work offline.

## Repair unavailable songs

Open a saved playlist and choose **Repair unavailable songs**. Videre checks
public recordings through your Music instance and looks for playable versions
of unavailable songs. A timeout or server cooldown can interrupt the scan.
It does not establish that a song has disappeared.

Review the proposed versions by playlist position. Select only the changes
you want. **Replace selected** rechecks your choices before updating a local
playlist. For a fully loaded, supported saved catalog playlist, **Save a
repaired copy** creates a new playlist on this device and leaves the original
unchanged.

## Import a Spotify or Apple Music playlist

Open **Music → Library → More → Import playlist** and choose your Spotify
account-data playlist JSON or Apple Music playlist XML. If the file contains
several playlists, choose one. Videre searches for playable recordings and
shows the results before saving. Review alternate editions and unavailable
rows, then choose a match, retry, or skip each unresolved row. The saved
playlist preserves the order and repeated songs you accepted.

## Import Spotify listening history

Open **Music → Library → Music history → ⋮ → Import or export history →
Import Spotify history**. Extract your Spotify Extended Streaming History
download and select one audio JSON file at a time, such as
`Streaming_History_Audio_*.json` or an older `endsong_*.json`. The file limit is
10 MiB. The preview shows the stream end time in UTC. Timestamps must
include a time zone. See [Spotify's export guide](https://support.spotify.com/us/article/understanding-your-data/#extended-streaming-history)
and the [Namida importer used in the feature audit](https://github.com/namidaco/namida/blob/436feae5be45d92bebcdf66cd9e04e613cd7782c/lib/controller/json_to_history_parser.dart#L1581-L1603).

Videre compares titles and artists against the profile's saved songs and known
Music history, and against visible tracks in its approved device library.
Capitalization and spacing are ignored. A matching album can distinguish
editions, and a different known album rules out a candidate. Use the preview
filter to review matches, ambiguous and unmatched rows, duplicates, and skipped
or invalid rows. Confirm to add the new, unambiguous matches to this profile.
Repeat the import after adding missing tracks to the library.

The import runs on the device. Private-session entries, non-music entries,
and plays with zero listening time are skipped. The resulting history contains
Videre track details and the original timestamp. An identifier derived from the
timestamp, time played, and Spotify track URI (or song labels if the URI is
absent) prevents repeats from being added again, including after a Videre backup
and restore. Spotify account and network metadata are discarded.

## Google Takeout import

Use the import button in **Music → Library**, or **Settings → Import Google
Takeout**, to choose a ZIP or UTF-8 CSV saved in this device's Downloads/storage.
The picker accepts on-device Android document providers; save files from cloud
storage to the device first. The import reads IDs and labels from the local
file without contacting Google or your Invidious instance.

The preview lists recognized song collections. Choose the wanted collection and
select **Import songs** to merge it into **Library → Songs** in the current
profile. Existing songs and their metadata are kept; new songs retain file order.
Canceling changes nothing. Reimporting does not add duplicates. Invalid IDs and
duplicate rows are counted in the preview, and an empty collection cannot be
imported. Capacity errors leave the existing library unchanged.

Supported exports include `music-library-songs.csv`, playlist video CSVs, and
older playlist CSVs with a metadata header. A general Music library export can
include saved songs you have not liked; a Liked videos export can include
non-music videos. These are labeled separately from Liked Music. When a ZIP
contains both song metadata and playlist IDs, missing labels are filled only
from matching IDs in that same local export. Remaining missing titles initially
use the song ID. The import saves references to songs. Playback uses your
selected Invidious instance.

To fill missing titles, artist labels, and durations, open **Music → Library →
Songs → Load song details**. This also works on songs you imported previously.
Videre sends their video IDs to your selected Invidious instance one at a time
and fills gaps with the available upload details. It keeps the
details already saved. You can stop the lookup and keep details already saved
by it. Private, deleted, or unavailable uploads may still show their IDs.

ZIPs are limited to 64 MiB, individual CSVs to 10 MiB, and archive CSV data to
16 MiB total. Only relevant CSVs are read from a full Takeout archive; media
files are not extracted. For larger exports, extract the wanted CSV yourself
and select it. The existing Music library limit remains 10,000 entries and
5 MiB of metadata, including previously saved entries. Export formats or data
that Google does not include cannot be reconstructed by this local importer.

## Audio quality, artwork, and lyrics

**Settings → YT Music → Streaming audio quality** sets the active profile's
preference for new Music streams. **Auto** can reuse a format that passed
an audio check in the past two minutes if the same Music connection still
offers it for that song. When audio checks are slow, Auto can favor a lower
bitrate for 30 seconds. Your manual quality choice takes priority.
**Data saver** prefers the lowest advertised bitrate in the selected audio
language, and **Highest available** prefers the highest. In Music Now Playing,
**Audio quality** lists the renditions available from your selected Invidious
instance. Choose a rendition for the playing song or select **Use profile
default**. Downloaded audio has the quality it was saved with.

On Android, a new player for streaming songs can start once it has a
second of audio buffered. If a song stalls, the player aims to buffer
five seconds before resuming. When the same player handles a mixed queue
of online and offline songs, it keeps its initial buffer setting.

**Settings → YT Music → Cover corners** chooses **Rounded** or **Square** for
the cover in expanded Music Now Playing in the active profile.

By default, Music displays a saved cover or an identifiable YouTube Art Track
image through the selected Invidious instance. Ordinary uploads can show their
Invidious-proxied video thumbnail. The music-note placeholder appears when
there is no usable image.

**Settings → YT Music** has a separate opt-in for MusicBrainz and Cover Art
Archive. When enabled, opening Music Now Playing sends the song title, artist,
and available album and duration to MusicBrainz. For a confidently matched
release, Videre loads the front cover from Cover Art Archive and the Internet
Archive. It reuses the local result on Music screens in that profile. Closing
Now Playing stops queued lookups and drops late results. Turning the option off
returns Music to the Invidious artwork. The configured Videre proxy applies to
both providers.
[MusicBrainz API](https://musicbrainz.org/doc/MusicBrainz_API) · [Cover Art Archive](https://musicbrainz.org/doc/Cover_Art_Archive/API)

**Settings → YT Music → Music artwork cache** shows how much space the active
profile uses for online catalog and Community artwork, including images still
loading. Choose a **Storage limit** from 16 to 512 MiB. The default is 128 MiB.
Videre removes older cached artwork as space is needed. **Clear Music artwork
cache** releases stored images and cancels pending artwork for that profile.
Music can cache new artwork requests afterward. Saved songs keep their
artwork, and audio continues playing during Clear.

Expand Music Now Playing and tap **Lyrics** on the cover artwork to look up
synced or plain lyrics from LRCLIB. The first lookup asks you to enable the
provider. The same switch is available in **Settings → YT Music**. Videre sends
the cleaned song title and lead artist when you open the panel. If the first
search does not identify the recording, Videre searches by song title alone
and uses the artist, album, and playback duration to check the results. When
the artist is missing, the first search uses the song title alone. Videre can
refine an unresolved search by album or other credited artists. A slightly
different duration on the matching release can yield plain lyrics.
The Videre network proxy applies when enabled. The active timed line is
highlighted and follows playback. Scroll manually to read ahead or behind,
then select **Follow lyrics** to resume following. With animations off, the
highlight and position update immediately. Select a timed line to seek when
playback supports it. Coverage depends on the recording match and LRCLIB's
catalog.
[LRCLIB API](https://lrclib.net/docs.txt)

For a device song, **Lyrics** reads the file offline. Choose the song's folder
in the On-device library to give Videre access to sibling lyrics files. Videre
reads TTML, SRT, and LRC. For `Song.mp3`, place `Song.ttml`, `Song.srt`, or
`Song.lrc` beside it. Use `Song.mp3.ttml` (or the equivalent SRT or LRC name)
when several recordings share the same stem. A full filename match takes
priority, then formats are tried in TTML, SRT, and LRC order. When no usable
sidecar is available, Videre can read embedded lyrics.

The reader keeps the lines supplied in SRT, including bilingual text and
speaker labels. TTML with media-time clocks or offsets can identify the
singing voice of each part and supply translations under the corresponding
lyric. LRC offsets use milliseconds, with positive values
showing lines earlier. Embedded lyrics also work from Android's system music
library. If the lyrics file is removed, reopen the sheet to read the embedded
lyrics if available. Videre keeps device lyrics on the device.

## Ads and SponsorBlock

Music plays the media streams supplied by Invidious, using Videre's native
player. It does not use the YouTube Music website's advertising player.

SponsorBlock separately skips community-marked sections within a recording.
New profiles start with SponsorBlock off. Open **Settings → YT Music →
SponsorBlock** or **Settings → Video player → SponsorBlock** to turn it on
and choose categories for both players. With SponsorBlock on, the initial
categories are **Sponsor** and **Music: Non-Music Section**. Existing profiles
keep their settings.
After a skip, Music and Video show which categories were skipped. Choose
**Play once** to hear or watch the skipped section. Later skips still follow
your category choices. Audio files with those sections removed cannot replay them.
Category changes take effect when a track is loaded again. Unknown songs or
unavailable SponsorBlock data play normally.

When SponsorBlock is on, **Remove SponsorBlock segments** starts checked
in audio download dialogs. Videre looks up the enabled categories and removes matching sections
on the device before saving the audio. A successful lookup with no matching
sections saves the full recording. Clear the checkbox to save the full
recording from the start. If the lookup or edit fails, **Retry** keeps the
original choice. **Retry without SponsorBlock** saves the full recording and
reuses compatible audio already on the device.

With SponsorBlock enabled, full Music downloads can save segment data for offline
skipping.
Previously downloaded songs need to be downloaded again to get segment data
for categories that were unavailable or disabled at the time. To download a
different edition of an existing song, first remove its download.

In **Downloads → Export a copy of this song**, choose **Export edited copy**
and tap **Export**. Videre saves a separate audio file using saved SponsorBlock
segments for your enabled categories. **Export original** is selected by
default. If the edit cannot be made, you can choose to export the original.

## Network boundary

Music searches, channel details, public playlists, and song metadata
use the standard Invidious API through Videre's request and authentication
layer. NerdVPN API-key access and protected-server gateway
sessions follow the same rules as Videos. Missing access or a failed request
does not switch to YouTube Music. Responses and playlist pagination are rejected
after a profile, account, backend, server, or proxy change.

In **Settings → Instances → Music**, choose the **First choice** for public
Music browsing and playback and add backup instances. After a public Music
search fails, choose **Search on** followed by an instance name to repeat the
query on an eligible backup saved in the active profile. Other eligible
backups stay available if that search fails. Choosing a backup keeps your
current account selected.

Music backups also apply to eligible public playback failures. In
**Settings → Instances → Playback recovery**, use **Alternate backend
attempts** to set how many alternative backends Videre can try on the same
instance during playback. When **Automatically try another backend** is on,
Videre can favor a faster one among equally reliable, eligible backends on the
same instance. It needs at least three recent responses with playable formats
per backend within five minutes. The recent timing ranges must differ by at
least 250 milliseconds and 20 percent. The initial attempt uses the saved
backend preference. Timing-based ordering pauses with Music history.

For an eligible public song, a same-instance HTTP 502, 503, or 504 response
can move playback directly to another allowed backend, then to an eligible
configured backup instance. Videre follows the server's retry instructions and
current access and cooldown rules.

If an instance reports a public upload as unavailable, Music can check the
same upload on the remaining backups before looking for another version.
This includes the specific HTTP 500 response `This video is unavailable`.
Other server errors do not by themselves identify a missing upload.

On Android, if the audio URL returns a plain HTTP 403 refusal while opening,
Music can continue to the next configured backup for that public song.
Sign-in challenges, blocked media hosts and cooldowns still stop this
recovery. Under **Settings → Instances → Music**, **Best saved instance**
selects one backup. Use **Try multiple saved instances** for automatic
ranking across eligible servers in your profile, or add them individually
to specify the order. Save, then select **Test all backups** to check a
public recording and compare response times.

Song-detail requests normally have a 15-second timeout. When an eligible
fallback is available, recent response times can give a delayed request a
shorter deadline of 3–10 seconds before Videre tries the fallback. With too few
successful samples, two temporary outages on the same route within 90 seconds
can set a six-second deadline. These deadlines apply to automatic Music
requests while the route and fallback still have permission to play.

On Android, **Settings → YT Music → Playback & sound → After a stream
disconnects → Retry automatically** allows Music to recover when Android
reports that an online stream has stopped making progress. An eligible stream
opening that has delivered no data for four seconds can check the cache for
the next allowed audio-only format. With **Preload song openings while
browsing** enabled on unmetered Wi-Fi, it can also request up to 256 KiB of that
format from the Music instance while the first stream keeps opening. Music
can switch early if the alternative is ready and the first stream has still
delivered no data. Otherwise the zero-data retry threshold is eight seconds
when an alternative audio-only format is available. The usual retry threshold
is 12 seconds without transfer progress, using another audio format or a
permitted stream refresh. Music can make one such retry per selection.

Once the player reports playback state, recovery can begin after at least 20
seconds with a ready, buffered stream at a fixed position, or after at least
60 seconds without progress while waiting for more data. Pauses, seeks,
audio-focus interruptions, and missing observations break the check. Videre
first tries to recover the same song. If those attempts fail and the problem
is specific to that song, playback can continue with the next queued song.
A brief message explains why Videre skipped it.
Connection problems, account restrictions, and server cooldowns can interrupt
recovery.

YouTube Music artwork uses the Invidious image proxy. Music discovery, playback,
downloads, and notifications can use the selected instance for these images.
Community cover lookups have their own consent and use a local cache for Music
screens. The Android media notification shows song details and controls while
the stream starts. Remote covers for the notification and home screen widget
can load afterward. Optional SponsorBlock playback support retains its
separate setting.

Videre video, audio, and built-in downloads use the selected Invidious media proxy by default.
When a download needs a separate media host, choose **Allow once** for the current download or **Always allow** for that exact address. Remembered download hosts can be forgotten in **Manage servers**.
The direct-playback switch has been removed. Previous `use-proxy=false` settings
and imported backups cannot restore direct Google playback. App transport rejects
official YouTube destinations, including redirects and adaptive stream children,
before opening their connections. If an instance cannot proxy a stream, playback
fails instead of connecting directly to Google. Unsupported Google image paths
show a placeholder or another proxied image, without a direct fallback.

Invidious fetches content from YouTube on its server; this keeps those connections
off the device, rather than removing YouTube from the server's upstream sources.
See the [Invidious API](https://docs.invidious.io/api/) for the standard browsing
and video metadata endpoints used by Music.

The optional **Settings → Network proxy** routes the Invidious connection and
other enabled services through SOCKS or Tor. It does not enable direct YouTube
playback. An unavailable SOCKS endpoint fails without trying a direct connection.

## Music startup measurements

On phones and tablets, open **Settings**, scroll to **About**, and open
**Application Logs**. Select the speedometer icon for **Music startup
measurements**, choose **Start measuring**, then play songs as usual. Return
to the dialog for a summary of up to 120 recent finished attempts. It also
counts preloads started, used when ready, joined while loading, used after
joining, unused, and still pending.

For songs that played, the dialog shows the average, median, and P95 startup
times to the first decoder ready event and to the first confirmed playback
progress. The average is rounded to the nearest millisecond.
The samples can include manual selections and automatic Music queue transitions.
P95 is the time within which at least 95 percent of the measured starts reached
that stage. Android checks the native playhead twice early in playback so
background work can resume when the song is advancing. If the early checks
cannot confirm progress, the regular check can lag the sound by a few seconds.
A song you heard briefly can count as **abandoned** if you switch before the
check confirms progress. The dialog groups progress times by how the player
was prepared.
**Standby source** includes manual song switches where Videre prepares a second
player after you select the song.

The summary also shows why starts failed, how often a server asked Videre
to wait, and which backups recovered playback. A recovery counts only after
the player confirms progress. Its startup time includes earlier attempts.

Measurements stay on this device in memory for the active profile. Choose
**Stop and clear** to discard them. Fully exiting the app, switching profiles,
or pausing Music history also clears the measurement session.

## Verification

The canonical `tools/validate.dart` checks include the offline `test/music`
suite alongside player, download, profile, and video regressions. The Invidious
adapter tests exercise both NerdVPN and `invidious.dvbeckwitt.duckdns.org` origins with
mocked transport, standard API paths and authentication routing, complete
playlist pagination, and rejection of stale results. UI tests cover Home and
search, local library actions, hidden legacy album bookmarks, and artwork proxying.
Mocked endpoints do not establish live server availability or Android playback.

Android acceptance should cover Music search and local Home on both configured
servers, authenticated artwork, playlist queues, screen-off playback, local
saving, offline playback, session restoration, and TV D-pad access. A Windows
APK build or widget test does not establish physical-device or Linux CI coverage.

Recorded beta results cover the two manual crossfade settings, pressing Back
during startup and selection recovery. [Beta 3 acceptance](verification/music-selection-beta3.md)

### Historical direct-catalog checks

These observations describe the earlier direct YouTube Music implementation,
which the application's default Invidious adapter no longer calls. They are not
evidence for current Invidious music behavior.

A bounded rerun late on November 9, 2026 (November 10 UTC) used separate US and
DE exit constraints. Tor's check API confirmed both routes; Tor's local GeoIP
data reported the selected countries, which does not establish Google's own IP
classification. All four live catalog/discovery cases on the US route failed
with the known regional response. One exact startup probe on the DE route also
returned that page without catalog configuration, so the full suite was not
repeated there. These negative checks preserve the earlier successful Tor
observations; they do not establish current catalog availability or fresh Music
playback on either tested route.

The earlier direct-catalog implementation and parser fixtures are now isolated
under `test/music/support/` for offline historical regression evidence. They are
not included in the app. There is no direct-catalog fallback or opt-in mode.

The opt-in live check now exercises only an explicitly supplied Invidious server:

```powershell
./submodules/flutter/bin/flutter.bat test --dart-define=VIDERE_LIVE_MUSIC_TEST=true --dart-define=VIDERE_LIVE_MUSIC_INSTANCE=https://your-invidious-instance test/music/catalog_live_test.dart
```

The instance must allow the test client's API access. Credentials are not accepted
in command-line defines. To exercise a running SOCKS listener, add
`--dart-define=VIDERE_LIVE_MUSIC_SOCKS_PORT=9050`; the optional
`VIDERE_LIVE_MUSIC_SOCKS_HOST` defaults to `127.0.0.1`.
`--dart-define=VIDERE_LIVE_MUSIC_VERIFY_TOR=true` additionally checks Tor's API
without printing an IP address. Live checks remain disabled without the explicit
opt-in, and reject official YouTube addresses or off-origin redirects.
