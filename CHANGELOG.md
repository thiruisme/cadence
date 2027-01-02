# Changelog

## 1.4.1 (2 January 2027)

### Fixed

- Cadence could quit when a music server sent a size, length, date or track number that is not possible. Such a number is now left out and the song plays.
- Once such a number was saved in the list of songs, Cadence could quit at every start.
- A song whose server gave a wrong total size was asked for over and over and never arrived whole.

## 1.4 (2 January 2027)

### New

- Download button in the player, beside the heart, for songs from a server. It fills as the song arrives. Settings has a switch for it.
- Aggressive caching: the next 5 songs and the last 5 played are kept whole on the device. It can be on for Wi-Fi or always, and is off until you switch it on.

### Changed

- Songs from a server start sooner. Cadence fetches the beginnings of the songs around the one playing and of those on the open page.
- Holding a song, a cover or the player opens its panel after 0.25 seconds. It took 0.36 to 0.45.
- The panel of the song playing has Download where Favourite was. Favourite is the heart in the player.

### Fixed

- A song made smaller by the server started only when all of it had arrived.
- A FLAC file with a large cover was slow to start from a server.
- A long touch that moved a little could start a song or close the player.
- A song downloaded while it was playing was fetched twice.

## 1.3 (2 January 2027)

### New

**Music servers**
- Songs from [Jellyfin](https://jellyfin.org) and [Navidrome](https://www.navidrome.org) servers, in the same lists as the songs on the device.
- Several servers at once. A song that is on more than one is shown once.
- Servers on the same network are found. Jellyfin can also be signed in to with Quick Connect.
- Cadence asks before it uses a certificate it does not know, an unencrypted address over the internet, an address that leads to a server somewhere else, or a server that cannot show it is the one you signed in to.
- Favourites, playlists, lyrics and covers come from the server. Changes to favourites and playlists are sent back to it.
- New playlists can be made on a server. On Jellyfin they are private.
- What you play is reported to the server it came from.
- Separate quality settings for Wi-Fi, mobile data and downloads.
- Files that Cadence cannot read are converted to MP3 by the server.
- Songs played from a server are kept for a while. The space for them can be limited, from 1 to 64 GB.
- Songs whose server cannot be reached are greyed out and passed over.

**Downloads**
- Songs, albums and playlists can be downloaded. Songs added later to a downloaded playlist are downloaded too.
- Smart downloads fill the space you allow, 1 to 100 GB, with songs you are likely to play. They are worked out on the device and are off until you switch them on.

**Crescendo, a new equaliser**
- 1 to 31 bands, drawn as one curve that can be pulled. It replaces the equaliser with 8 bands.
- 9 presets, and your own.
- Correction for 6,033 headphones, from AutoEq. The headphones picked are remembered for each output.
- Can imitate another pair of headphones, or follow a target: Cadence House, Harman in-ear 2019, Harman over-ear 2018, Optimum Hi-Fi, tilted diffuse field or diffuse field.
- Reads a curve from a file.
- Undo and redo.

**Colours**
- Four styles: Poster, Natural, Pale and Rich.
- Six ways of picking colours from a cover: Strongest, Dominant, Focus, Edge, Vibrant and Balanced.

**Play counts**
- The player shows how often a song was played. Lists can show it too, and can be sorted by it.

**Sound**
- Cadence asks the output for the song's own sample rate. The settings show the rate in use.

### Changed

- Settings have a first page and a short page for each subject. The text follows the size set on the device.
- Panels stay open when the song changes, and their colours blend into the new ones.
- Equaliser settings from 1.2 are carried over as "Custom".
- Less work while the app is out of sight.
- The privacy policy covers servers, play counts and smart downloads.

### Fixed

- The equaliser turned the whole song down, so some settings could hardly be heard.
- Deleted songs stayed in the queue and came back with repeat.
- Covers with almost no colour were shown in red.
- ListenBrainz looked signed out if the app started before the device was first unlocked.
- The widget could show the song before, or one that had been deleted.
- A second finger, or a swipe that was interrupted, left a row of a list out of place.
- Lyrics could belong to the wrong song for a moment when the song changed.
- A file with an empty stretch of sound could close the app.
- Seeking just as the song changed could be ignored.
- CarPlay lists were rebuilt again and again. CarPlay is only on in Simulator builds.
- The project could not be built for the Simulator on a Mac with an Intel processor.

## 1.2 (30 December 2026)

- Lyrics from a song's tags, or from an `.lrc` or `.txt` file beside it.
- Equaliser and even volume, both off until switched on.
- Songs in a playlist can be moved.
- Sort by date added.
- The player shows the device in use and opens the list of others.
- Home Screen widget.
- CarPlay screens, in Simulator builds only.
- Settings are one list.
- When paused, the play sign stands in the middle of the bar.

## 1.1 (28 December 2026)

- Two pages side by side on an open iPhone Duo and on an iPad held sideways.
- Albums with several discs show where each one begins.
- Settings and search on the home page.
- Reduced motion.
- The bar at the foot can be swiped, and dragged to seek where it is wide.
- The needle starts at the left edge and runs to the middle before the waveform moves.
- Fixes in the queue, the lists, the waveform and the naming of playlists.

## 1.0 (26 December 2026)

- First version.
