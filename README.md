# Relay

## 3.1.1

Quit any running Relay beta before opening the stable app. Both versions use the same library.

- **Xtream Codes** · Choose **Add playlist → Source type → Xtream Codes**. Enter a name, server address (including any port and path), username and password. Relay requests an M3U Plus playlist from the provider’s get.php endpoint. Addresses without a scheme use HTTPS. Only use HTTP if required by your provider. Credentials are part of the playlist URL stored on this Mac. Enter the password again when changing the server or username.
- **Offline library** · Open **Downloads** in the top bar to browse completed MP4s in **Downloads/Relay**, even without a playlist or internet connection. Choose **Play**, **Resume** or **Start over**. Relay tracks progress by filename separately from streaming history. Moving or renaming a file can break that link.

- **Channel surfing** · In the live player, press ↑ for the next channel, ↓ for the previous one or L to return to the last channel watched. Change these under Settings → Playback → Keyboard shortcuts. Stop a manual recording before switching channels.
- **Guide search** · Press ⌘K and choose Guide. Search titles and subtitles of current and upcoming programs across your playlists.
- **Reminders** · Choose Remind me in a program’s details or Guide search. Allow notifications to receive alerts five minutes before airtime, even when Relay is closed. With notifications disabled, keep Relay open. Manage alerts under the bell in the top bar.
- **Hidden groups** · Open the channel groups button in Live TV or Settings → Hidden groups in Movies and TV shows. Right-click a channel to hide it individually. Uncheck entries to restore them.
- **Filters** · Open Settings beside the group picker to filter movies and TV shows by genre, year, language, minimum rating and resolution. Relay uses the tags and labels supplied by each playlist. Filters are remembered per tab and playlist during the session.

- **Guide** · Use the arrow keys to browse channels and programs. Return opens a program and Escape returns to the listing. Switching tabs keeps your place in each playlist during the session. Choose **Now** to jump back to the current broadcast.
- **Live player** · With time-shifting enabled, the blue line shows the available buffer. Hover or drag to preview the target time and delay. Choose **Go live** to catch up.
- **TV shows** · Play the first episode, resume a partially watched episode or continue with the next one from the show details.
- **Saving** · Favorites stay in the current playlist. Watchlist spans playlists. After adding a title, open the collection or choose **Undo**.
- **Settings → Live TV → IPTV-org channel matching** is on by default for channel names. **IPTV-org channel logos** is off by default. Turn it on to use directory logos for matched channels. Relay uses a bundled [IPTV-org directory](https://github.com/iptv-org/api) to match live channels by ID, feed, name, aliases and country. It keeps the playlist name if the match is ambiguous and falls back to the original logo when a directory logo is unavailable. The directory ships with the app. Logo hosts receive requests as images are displayed. Relay caches downloaded logos on this Mac.
- **Change a channel match** by right-clicking the channel and choosing **Change match**, or open **Details → Channel match**. Search by name or ID and select a station or regional feed. **Use playlist** keeps the original branding for that channel. **Automatic** clears the correction. The global switch preserves corrections for when you turn it back on. Matching leaves stream URLs, favorites and XMLTV guide identifiers unchanged.
- **Live TV** · Right-click a channel or use the group button beside the group picker. Create a group, add the selected channel and use the arrows to reorder groups or their members.
- **Program details → Record series** · Record matching airings on that channel, including reruns. Relay checks new guide entries after each EPG refresh. Manage the series or skip individual airings in **Home → Recordings**. Select Play after the first few recording segments are ready to watch without stopping capture.
- **Movies and TV shows** · Details use your selected artwork source, genres, named episodes and cast and crew credits when available. Select a person for a biography, filmography and matches in your playlists.
- **Player settings** · Playback statistics show resolution, bitrate, video and audio codecs, frame rate and dropped frames. A dash indicates an unavailable measurement. The sleep timer can stop at the end of a movie, episode or current guide program. Delayed live playback uses the time-shifted position.
- **Settings → Playback → Keyboard shortcuts** · Click a binding and press a new combination. Escape cancels. The default recording shortcut is **R** in a live player.
- **Settings → Playback → iCloud Drive** · Finished video copies go to **Relay/Recordings** by year. Settings, favorites, Watchlist and personal groups go to **Relay/Backups/Latest** and **Relay/Backups/Daily**. Local originals stay on the Mac. These JSON snapshots exclude playlist URLs and credentials. They are tied to the original playlist identifiers. Turning off backups leaves previous copies in place.

Open Relay.app and choose **Add playlist**. Enter a name and a link or browse for a local file. Leave the guide override blank to use automatic detection. You can supply your own XMLTV or XMLTV.gz link or file instead. The optional Public TV.m3u sample contains three free broadcaster links. To use it, choose Browse beside **URL or local file**, select the file, and leave **TV guide** blank.

## Search all playlists

Press **⌘K** or click the magnifying glass in the header. Type a title or channel name, then select a result. Return opens the first result from the search field or the focused result when navigating with the arrow keys. Choose **Results** from the title details to return to the same search. Relay matches accents and common spelling mistakes, groups episodes by show and lists the playlist for each match.

With TMDB connected, **All** and **People** automatically send search text to TMDB after a brief pause to suggest people with portraits.

Choose **People** and start typing a name to see more matches. Select a person to see their portrait, biography and movie roles matched to your playlists. Click a movie to open it or choose **← People** to return to the list.

## Watchlist

Select the bookmark on a movie or TV show to save it. Bookmarking an episode saves the whole series. Choose **Home → Watchlist** beside **Recordings** to browse saved posters. Search by title, year or playlist and filter by Movies or TV Shows. Opening a saved title selects its original playlist. Select its filled bookmark to remove it. Watchlist is stored on this Mac, separate from Favorites. Deleting a playlist removes its saved titles.

## Spatial Audio

Relay uses Apple’s audio renderer for VLC 3 playback, including MKV and Multiview, and enables spatialization on its native player for buffered live TV. While a video plays on an Apple silicon Mac with compatible AirPods, open **Control Center → Sound → AirPods**. Choose **Head Tracked** to anchor sound to the screen, **Fixed** for spatial audio without tracking, or **Off**. macOS manages this preference per app, so select it for Relay even if you already chose it for another player.

Relay preserves 5.1 and 7.1 speaker layouts when available on the selected audio track. A stereo source can use macOS stereo spatialization. On a multichannel audio device, output depends on the speaker configuration in Audio MIDI Setup. Time-shift buffers, recordings and converted downloads now encode AAC with the source channel count. Files previously converted to stereo contain only those two channels.

## Live TV Multiview

In either Live TV layout, choose **Multiview**, select two to four channels and click **Watch**. The current channel starts selected. Click a video to hear it. Right-click to change audio or remove a channel.

Each channel uses a separate connection. Check your provider’s simultaneous stream limit. For time-shifting, recording or Picture-in-Picture, open a single channel.

## TMDB

Choose **Settings → Library → TMDB → Connect** and enter your own [TMDB API Read Access Token or v3 API key](https://www.themoviedb.org/settings/api). Relay verifies it and saves it in macOS Keychain. Relay retrieves the key at launch, even if its preferences were reset. Updating or reinstalling the app leaves the login Keychain item in place. On the first upgrade from an older version, macOS may ask **RelayKeychain** to access the existing TMDB item. Choose **Always Allow** for that item to remember the decision. Choosing **Allow** grants access once. If access was denied or your keychain was locked, open **Settings → Library → TMDB → Reconnect TMDB** after unlocking it. You don’t need a new TMDB key. Only **Disconnect** removes the saved item. Watchlist works without TMDB.

With **Settings → Library → TMDB artwork** on (the default), Relay sends visible movie and show titles, years or IDs to TMDB while browsing. Missing matches and disconnected accounts show placeholders. Turn this off to use playlist artwork. Live channel logos are unchanged.

When connected, opening a movie, show or episode looks up its poster, overview, rating, genres, runtime and cast where available. When TMDB supplies a trailer, click **Trailer** to open YouTube or Vimeo in your browser. Select the TMDB rating to open the corresponding title on TMDB. Relay sends the title or TMDB ID and relevant year, season and episode numbers. Results are cached in memory. If a match is ambiguous or unavailable, Relay keeps the playlist details. See the [TMDB API usage and attribution requirements](https://developer.themoviedb.org/docs/faq).

This product uses the TMDB API but is not endorsed or certified by TMDB.

## Home and playback

Relay opens on **Home**. Use **Live TV**, **Movies** or **TV shows** to browse the selected playlist. Click the Relay logo or name to return Home. Drag an empty part of the header to move the window. Hover over the window controls for their symbols and tooltips. The green button opens Relay in its own full-screen macOS Space with the native title bar hidden. Press Escape or click the green button again to return to the previous window size. In full screen, the window controls fade in when you move the pointer over the header or the macOS menu bar. When you leave both areas, the controls fade out and the logo and navigation slide left to the content margin. Search and playlist controls stay in place. Relay respects Reduce Motion.

- **Picture in Picture** is beside full screen. It keeps the current stream playing in a floating window across desktops and full-screen Spaces. Only the red close button appears in the floating window. Drag the video to move it, resize from an edge, or select **Return to player** to restore your window.
- **Next episode** sits beside Play when another episode is available. It also works in Picture in Picture.
- **Up Next** shows the next episode during the final 15 seconds. Press play on the preview to start it immediately or × to cancel autoplay for this episode. If the picture freezes near the end, Relay checks the remaining audio for silence before starting a five-second countdown. Choose **Settings → Playback → Up Next preview → Hide** to keep autoplay without the preview or extra countdown.
- During a movie or episode, press **Left Arrow** to rewind 10 seconds or **Right Arrow** to skip ahead 10 seconds. These shortcuts also work while paused.
- When an episode ends, Relay plays the next available episode from the beginning in the same window. At the end of a season, it continues with the first available episode of the next season. Closing the player stops autoplay.
- **Continue watching** shows unfinished movies and one card per series across your playlists. Each show displays the season and episode you watched most recently. Open the series to resume any other unfinished episode. Additional titles appear in rows below. Click a title to resume or the circular arrow to start over. Relay saves progress locally about every five seconds and when the player closes. Resume requires a stream that supports seeking. When you close the player during Up Next, the next episode appears here, even across seasons.
- **Recent channels** keeps up to 24 channels. Select a channel to tune into its current live stream. A saved position applies to movies and episodes only.
- Open a title or an episode for its description. For compatible HTTPS providers Relay can look up missing descriptions on demand. Some sources have no plot information.

## Time-shifting live TV

The timeline spans the program at your playback position. The white marker shows where you are. The blue section shows the available buffer inside that program. Dragging outside it stops at the nearest available point. Choose **Live** to return to the broadcast. During gaps in the guide, the bar spans the available buffer.

In **Settings → Live TV → Live TV time-shifting**, choose **Off** for direct playback or a buffer of 5, 15, 30, 60, 90 or 120 minutes. The default is two hours. Relay remembers your choice and applies it when you next open a channel. With time-shifting enabled, FFmpeg builds a temporary buffer. Allow a few seconds for the initial buffer. Pause and resume with the play button or Space. Drag the timeline or use the 15-second rewind and forward buttons (Left and Right Arrow). Click **Live** to resume near the live broadcast. The delay indicator shows how far behind live you are. Changing channels or closing the player clears the buffer. FFmpeg must be installed and sufficient temporary disk space must be available. If the buffer cannot start, Relay falls back to direct playback.

## Recording live TV

Select a program in **Live TV** and choose **Record** in the guide or program details. A red dot marks scheduled programs in Guide and List. For a program already on air, Relay starts immediately and records the remainder. Relay uses the listed times saved when you schedule. If the broadcaster changes the airtime, cancel and reschedule.

Review or cancel upcoming programs in **Home → Recordings**. The red close button or Command-W closes the window and leaves Relay running in the background. Scheduled recordings start and stop with all windows closed. Click Relay in the Dock to reopen it. Keep your Mac awake. Command-Q quits Relay and stops recording. Reopening Relay during a scheduled program starts a new recording of the remaining time. Overlapping recordings each need a stream connection. Deleting the playlist cancels its upcoming recordings.

Move your pointer over a live channel’s video. Click the red record circle to start and the red square to stop. Closing the player, switching streams or quitting also ends recording. Keep your Mac awake, allow disk space and use a source you have permission to record. With time-shifting enabled, Relay starts at the position you are watching and saves a continuous clip for the elapsed time until Stop. Later playback seeks do not change the recording. Saving a long clip can take time after Stop. Recording requires FFmpeg. Direct playback and scheduled recordings use a separate connection, so timing can vary with the provider’s startup delay.

Open **Home → Recordings** to play, stop, export or delete a recording. **Save as MP4** exports a copy to **Downloads/Relay**. Use the Downloads arrow to reveal the saved file. Recordings remain in Relay until deleted, even if you delete their playlist. Deleting a recording leaves its exported copies untouched.

## Settings

- **Appearance → Accent color** changes the header logo, running Dock icon and interface accents. Pick a swatch, choose a custom color or enter a six-digit hex value. Reset restores the original blue. The dark background stays fixed. Relay lightens very dark accents for legible text.
- **Playlists** lists each source, entry count and available refresh dates. Select **Edit**, **Source**, **Update playlist** or **Reload guide** on the relevant row. Confirming **Delete** removes that playlist's local index, guide, favorites and playback history. Original files and recordings stay on disk.

## Browsing

Choose **Settings → Live TV → Live TV layout** to switch between Guide and List. Relay remembers the last choice on this Mac.

Use **⌘K** or the magnifying glass next to Downloads to search all playlists. In a library dropdown, type the start of a name or navigate with the arrow keys. Escape closes the dropdown.

## Playback settings in Relay 3.1.1

Open the gear just left of Picture in Picture. Choose a playback speed from 0.5× to 2× for movies, episodes and recordings. The sleep timer stops playback after 5 to 120 minutes and continues across automatic episode changes. Select Off to cancel it.

In Guide or List, hover over a channel to preview it in the artwork area. The muted video appears after the first frame loads. It uses a separate stream without time-shifting. If your provider limits simultaneous streams, turn off **Settings → Live TV → Channel previews**.

## Captions

Use **Settings → Playback → Captions** to preview and save the font, size, text color, background color and opacity. The default is white on 75% opaque black. Reopen a VLC video to apply changes. Image subtitles and embedded styling can override these preferences.

Relay shows **English** for live CC1 and hides the other numbered CC services. Movie and episode tracks use their language names when available.

Open the gear to the left of Picture in Picture and choose **Subtitles**. Choose a track under **From stream** to display subtitles or closed captions supplied by the source. Relay uses AVFoundation for native playback and VLC’s track list for VLC playback. **Off** clears the selected track. Captions permanently printed into the picture remain visible. Relay preserves and lists in-band CEA‑608 captions when it detects them in the live buffer. Separate subtitle tracks may be absent from that buffer. Choose **Watch live · Clear buffer** to reconnect to the original stream for this session. This discards the current rewind buffer.

- **Auto captions** uses the spoken language you choose. On macOS 26 or later Relay transcribes its own playback audio on the Mac. It may need audio capture permission and a one-time speech model download. Keep player audio enabled. When you skip ahead or back, Relay clears the previous scene and restarts recognition at the new position. The next words appear after playback resumes. Recognition can lag and make mistakes, especially with background music. It does not translate speech.
- **Open SRT or WebVTT** displays a local subtitle file timed to the player, including after seeking. Select **Off** to stop captions. The overlay is for playback only.

## Favorites and downloads

- Use the star on the live channel panel, a movie or show poster, or an episode’s details. Choose **Favorites** in the channel or group dropdown of the same section. Favorites are saved separately for each playlist. Star an entire show to see all seasons in Favorites, or star individual episodes to see only those episodes under the show. Removing the show star leaves any separately saved episodes in place.
- **All groups** lists one movie per title and year and one show per title, ignoring capitalization. The shelf hides group names. Episodes with the same season and episode number appear once. Where multiple streams share the same title and year, the first matching entry represents them. Use a specific group to choose another version.
- Open a movie or episode and select **Download MP4**. The download arrow in the top bar shows active transfers and the offline library. Cancel a running transfer or reveal a saved MP4 in Finder. Identical filenames get numbered copies. Keep Relay open until the transfer finishes.
- **Settings → Library → Movie and episode downloads** defaults to **Playback speed**. Relay uses FFmpeg to read one remote title at roughly its running time, then creates the MP4 locally with AAC. Keep Relay open through conversion. Progress shows media time and a percentage when duration is available. Network buffering, seeks and HLS segments can cause bursts. Providers may still identify downloads. If a file needs seeking on a server that cannot seek, choose **Fast** and retry.
- In **Fast** mode, for direct files, Relay shows bytes received and transfer speed. When the server reports a total size, Relay can also show progress and estimated time remaining. Large files can use two simultaneous requests when the server supports byte ranges. Relay checks each range and can fall back to a single transfer.
- In **Fast** mode Relay keeps compatible MP4 files intact, including surround sound, after checking video and audio playback in macOS. Sources without an audio track fail this check. Conversions require FFmpeg from Homebrew, /usr/local/bin or the installed ClipGrab app. Converted files use H.264 when video conversion is needed and 48 kHz AAC audio. Conversion omits embedded subtitles and chapter metadata. Allow space for both files and grant Downloads folder access if prompted. Use content you have permission to save. Protected streams and sources that block downloads may fail.
- During playback, Relay keeps the display awake and prevents the idle screen saver, including in Picture in Picture and Multiview. Pausing, finishing or closing playback restores normal idle behavior.
- Player controls start hidden. Move the pointer over the video to show them. The playback bar and window controls fade in together, then begin fading out after three seconds without movement. The pointer hides at the same time. Move it to bring everything back. Reduce Motion skips the fades. They stay available while the player settings menu is open. Space still pauses and resumes VLC.

## Automatic guides and TV show posters

Relay uses your manual guide override first, followed by any guide links in the playlist header. For compatible HTTPS Xtream playlists with a get.php address, it automatically requests the provider guide if neither is set. This works with existing playlists on launch, scheduled refreshes and **Reload guide**. Leave **Guide override** blank to use the built-in guide. Listings depend on the provider and the available channel IDs. When possible the guide starts on a channel with a current program.

On compatible HTTPS playlists, opening **TV shows** retrieves the provider’s series catalog from the same server. Relay matches posters by title and uses available year information for disambiguation. The show shelf and season selector use the same poster. Episode details keep their own images. An unresolved provider match displays the show’s initials when there is no explicit series artwork. The poster index is cached locally. Regular M3U playlists can supply a series-poster or series-cover field.

## Adding streams and large playlists

- **Playlist or HLS manifest** accepts M3U, M3U8, gzip-compressed playlists and VLC XSPF files. A standalone HLS manifest becomes one playable entry. Relay passes the manifest to the player so it can select video quality and load segments.
- **Direct stream (VLC or HLS)** opens a stream address without downloading it as a playlist. Use this for continuous HTTP feeds, HLS URLs, VLC links such as `vlc://https://example.org/live.m3u8`, RTSP, RTP, UDP, RTMP and SRT. Availability depends on the installed playback engine, codecs and network. HTTP user agent, referrer and VLC network and live caching options are supported. Arbitrary VLC command-line options are ignored.
- New playlist imports and updates build a SQLite index on disk. Existing saved playlists remain readable. Choose **Update playlist** to index an older playlist. Search covers the selected section and group. In Live TV, scroll through channels in Guide or List, or drag the scrollbar to jump ahead. Relay loads nearby channels automatically and stops at the last match. Movies and TV shows retain page controls with up to 64 titles per page. Select a series to see its seasons.
- Relay sets no fixed playlist file size or entry-count limit. Keep space for the original file and index, plus a second copy during updates. A 127 MiB test playlist used about 614 MiB for the index. Disk space, memory, server timeouts and unusually large individual records, XMLTV guides or series can still limit imports. Relay keeps the previous index if an update fails.

## Watching

- Choose a playlist in the top bar. Choose **Settings → Playlists → Add playlist** for another playlist. Use **Settings → Playlists** to edit names and links or delete the saved copy. **Update playlist** downloads both the playlist and its guide. **Reload guide** downloads only listings.
- **Live TV** shows a continuous 168-hour schedule starting at the most recent half hour. At 4:43 PM it runs from 4:30 PM through 4:30 PM seven days later. Scroll across midnight, use the arrows or jump to a date with the menu. **Now** returns to the current time. Select a program to see its description. **Watch live** plays the current stream even when you select a future listing. Double-click a channel to play directly.
- **List** shows the selected channel’s schedule for the same rolling week, grouped by date. Times use the Mac’s local time zone. Listings depend on matching channel IDs or names and provider coverage. When available, Relay caches an extra day to keep the window filled between refreshes. The last day can be partial. Missing end times use the next start or a 30-minute estimate.
- **Settings** offers launch refresh or intervals of 2 through 24 hours. Interval checks run while Relay is open and on launch if overdue. The default is launch refresh. A manual reload is always available.
- **TV shows** groups episodes by series tags or recognizable names such as S04E02. Choose a season, then an episode. Movie and series detection uses tags, titles, groups, stream paths and extensions. Providers with unusual labels can be misclassified.
- **Details** and **Playlist information** show artwork, descriptions, fields and source lines. **Source** displays the full imported M3U text, including unrecognized tags. Only accessible web images or embedded image data render as artwork. Source text may contain credentials. Saved playlists, history (including stream addresses), recordings and guide data are local, unencrypted files in ~/Library/Application Support/RelayIPTV. Use trusted feeds.
- Playback uses the installed Apple silicon VLC 3 in /Applications, with AVKit as a fallback for compatible streams. Space pauses or resumes VLC. Protected streams and provider-specific sign-in systems are unsupported.

## Build and verification

Keep the bundle identifier `local.relay.iptv`, Keychain service `local.relay.iptv.tmdb` and account `metadata` unchanged. Release builds use the self-signed **Relay Code Signing** identity in the release Mac’s login Keychain. The certificate alone does not prevent repeated prompts. Relay keeps the same signed RelayKeychain executable between releases. The app and helper verify each other’s signing certificate and identifiers before exchanging a credential through private pipes.

On the release Mac, `build.sh` reads the public certificate fingerprint from `~/.config/relay-release/codesign.sha1`. Keep the signing identity and the private release configuration backed up securely, outside the repository. The first helper build uses `RELAY_INIT_HELPER=1` once. Subsequent builds reuse the signed executable. Changes to its source or binary stop the build for review. Replacing the helper or identity may require another Keychain approval. The ZIP signing step verifies both executables and the pinned helper before producing the separate update signature.

On other Macs, local source builds without a release configuration use ad hoc signing or a Developer ID Application fingerprint specified by `RELAY_DEVELOPER_ID_SHA1`. These builds use Keychain directly.

The included app was compiled on Apple silicon for the current Mac and signed locally. It is not notarized for distribution. Run `bash build.sh "$PWD/Relay.app"` in the extracted source directory with the Swift compiler and macOS SDK installed. Run parser tests with `swiftc Parser.swift ParserTests.swift -o ParserTests && ./ParserTests`.

Local tests covered M3U import by file and HTTP, gzip XMLTV, date parsing and matching, both guide views, season selection, movies, full playlist text, manual updates, cached launch, startup refresh, interval selection and a failed link change. A local MOV played through VLC. Long-running timer behavior and AVKit fallback playback were not tested end to end.

## Version 1.5

A full-length movie matched the server’s byte count. All 288 progress samples advanced. Native playback checks found distinct video frames and non-silent audio at 11 positions. FFmpeg decoded both tracks from start to finish without errors. A separate controlled transfer verified the progress display and Finder reveal action.

## Version 1.4.1

Download progress uses the received byte count and displays a percentage when the expected size is available. A real episode exposed a 5.1 AAC track that macOS did not recognize. The updated converter produces stereo audio and rejected the previous output in a regression test. The repaired episode passed native audio decoding and video frame checks.

## Version 1.4 verification

In a temporary test library, duplicate films, mixed-case show names and repeated episodes collapsed into single listings. Channel, movie, show and episode favorites survived a restart. Test MKV and AVI videos saved as H.264 and AAC MP4s, with numbered copies on repeat. A localhost HLS sample also converted. The VLC controls appeared on a mouse movement and disappeared after five seconds. The download tests used generated material and a temporary folder, without downloading subscription content.

## Version 1.2 verification

A generated 300,002-entry M3U imported in the app. Checks covered search, filtering, the last channel on page 4,688, Season 4 of a series, source paging, reopening the index and recovery from a missing file. A two-entry VLC XSPF playlist imported. ARD-alpha played with displayed video and audio buffers from a standalone HLS master manifest and a VLC-wrapped URL in muted test windows. The public sample still populated both guide views. Other protocols were not individually playback-tested.

## Public feed verification in version 1.1

The [IPTV-org Germany playlist](https://iptv-org.github.io/iptv/countries/de.m3u) was paired with [EPGShare Germany](https://epgshare01.online/epgshare01/epg_ripper_DE1.xml.gz) using the XMLTV override. The playlist header referenced a US guide during testing. Of 282 entries, 61 matched the German guide after the matching fixes, up from 13. An entry with listings is not a guarantee that its stream works. The sample uses three entries from that playlist, with the German guide embedded instead.

| Public channel | Video frames displayed at the last playback check in the first run | Logo width in both views | Programs in the guide |
| --- | ---: | ---: | ---: |
| Das Erste | 191 | 960 px | 117 |
| ARD-alpha | 175 | 960 px | 177 |
| tagesschau24 | 425 | 512 px | 114 |

VLC also reported audio buffers played on all three channels during muted tests. Guide and List titles and start/end times agreed on all dates. EPGShare had about four calendar days of coverage. A separate test with [XMLTV France](https://xmltvfr.fr/xmltv/xmltv.xml.gz) returned 215 Das Erste programs across the seven-day window including partial days. The two sources reported different current programs on Das Erste. Relay displays the selected feed’s information. Availability, regional restrictions and scheduling accuracy depend on the broadcaster and guide provider.

The new matching pass prefers exact IDs and names, then handles quality suffixes and unambiguous punctuation variations. Artwork falls back to the channel image if a program image fails. Live streams with rewind buffers now show live status instead of a movie runtime.

## Design notes

The desktop player uses a dark graphite background, a cool blue time line and fixed channel labels. A visual review led to left-aligned program text that stays visible as blocks scroll, quieter times, consistent row spacing and a shorter first-run prompt. Artwork comes from the playlist and guide. No image prompts were used.

The time marker draws on [Hulu’s Live Guide](https://techcrunch.com/2019/08/28/hulu-debuts-an-expanded-live-tv-guide-on-web-apple-tv-and-roku/). The channel filters and single-channel schedule draw on the [Xfinity X1 guide](https://www.xfinity.com/support/articles/x1-guide-index). See inspection.md for the TiviMate evidence and limitations.

### Updating the bundled directory

Download channels.json, feeds.json and logos.json from [IPTV-org](https://iptv-org.github.io/api/) into one folder. From the project root, run `python3 StationDirectory.py /path/to/folder` before building. The checked-in Stations.json is sufficient for offline builds. Station logos belong to their respective owners.
