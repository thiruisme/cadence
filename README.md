<h1 align="center">Cadence</h1>
<p align="center">A music player for iPhone and iPad that draws every song as a poster.</p>

<p><img src="docs/film.webp" width="100%" alt="Songs playing in Cadence"></p>

<p align="center"><a href="CHANGELOG.md"><img src="https://img.shields.io/github/v/tag/thiruisme/cadence?style=flat-square&label=release&color=f71a14&labelColor=1f0c0d" alt="Latest release"></a> <a href="#install"><img src="https://img.shields.io/badge/iPhone%20and%20iPad-iOS%2026%20or%20later-70092b?style=flat-square&labelColor=1f0c0d" alt="iPhone and iPad, iOS 26 or later"></a> <a href="LICENSE"><img src="https://img.shields.io/badge/licence-MIT-70092b?style=flat-square&labelColor=1f0c0d" alt="MIT licence"></a></p>

<p align="center"><a href="https://github.com/thiruisme/cadence"><img src="docs/at-iphone.webp" width="33%" alt="Cadence for iPhone and iPad, this page"></a><a href="https://github.com/thiruisme/cadence-mac"><img src="docs/to-mac.webp" width="33%" alt="Go to Cadence for Mac"></a><a href="https://github.com/thiruisme/cadence-android"><img src="docs/to-android.webp" width="33%" alt="Go to Cadence for Android"></a></p>

<p><a href="#player"><img src="docs/menu-player.webp" width="100%" align="top" alt="Player"></a><a href="#swipes"><img src="docs/menu-swipes.webp" width="100%" align="top" alt="Swipes"></a><a href="#colours"><img src="docs/menu-colours.webp" width="100%" align="top" alt="Colours"></a><a href="#crescendo"><img src="docs/menu-crescendo.webp" width="100%" align="top" alt="Crescendo"></a><a href="#servers-and-downloads"><img src="docs/menu-servers.webp" width="100%" align="top" alt="Servers and downloads"></a><a href="#search"><img src="docs/menu-search.webp" width="100%" align="top" alt="Search"></a><a href="#icons"><img src="docs/menu-icons.webp" width="100%" align="top" alt="Icons"></a><a href="#build"><img src="docs/menu-build.webp" width="100%" align="top" alt="Build"></a></p>

## Player

The colours come from the album cover. There are 8 background patterns, and they move with the beat.

<p><img src="docs/player.webp" width="100%" alt="Four songs playing in Cadence on an iPhone"></p>

Tap anywhere outside the waveform to go back to the list.

## Swipes

| Next song | Next album | Queue |
|:-:|:-:|:-:|
| <img src="docs/swipe-song.webp" width="240" alt="A swipe to the left on the cover plays the next song"> | <img src="docs/swipe-album.webp" width="240" alt="A swipe up on the cover plays the next album"> | <img src="docs/swipe-queue.webp" width="240" alt="A swipe up below the cover opens the queue"> |
| Cover ← | Cover ↑ | Below the cover ↑ |

<details>
<summary>All swipes</summary>
<br>

| Where | Swipe | |
|---|:-:|---|
| Cover | ← | Next song |
| | → | Previous song |
| | ↑ | Next album |
| | ↓ | Previous album |
| Below the cover | ↑ | Queue |
| Bar at the foot of a page | ← | Next song |
| | → | Previous song |
| Song in a list | → | Play next |
| | ← | Play last |

</details>

## iPhone Duo and iPad

On an open iPhone Duo, and on an iPad held sideways, there are two pages side by side. The queue comes in from the right.

<p><img src="docs/duo-lists.webp" width="100%" alt="Home page and albums on an open iPhone Duo"></p>
<p><img src="docs/duo-player.webp" width="100%" alt="An album with two discs, and the player, on an open iPhone Duo"></p>
<p><img src="docs/ipad.webp" width="100%" alt="Albums and the player on an iPad"></p>

<p align="right"><a href="#cadence">Back to the top</a></p>

## Colours

Four styles, and six ways of picking the colours from a cover: Strongest, Dominant, Focus, Edge, Vibrant and Balanced.

<details open>
<summary><b>Poster</b>: strong, flat colours</summary>
<br>
<p align="center"><img src="docs/style-poster.webp" width="300" alt="The player in the Poster style"></p>
</details>

<details>
<summary><b>Natural</b>: the colours as they are on the cover</summary>
<br>
<p align="center"><img src="docs/style-natural.webp" width="300" alt="The player in the Natural style"></p>
</details>

<details>
<summary><b>Pale</b>: light colours</summary>
<br>
<p align="center"><img src="docs/style-pale.webp" width="300" alt="The player in the Pale style"></p>
</details>

<details>
<summary><b>Rich</b>: dark, deep colours</summary>
<br>
<p align="center"><img src="docs/style-rich.webp" width="300" alt="The player in the Rich style"></p>
</details>

<p align="center"><img src="docs/colours.webp" width="620" alt="The Colours page and the first page of Settings"></p>

## Crescendo

An equaliser with 1 to 31 bands and 9 presets. It has corrections for 6,033 headphones, can make one pair sound like another, and has target curves such as Harman and diffuse field.

<p align="center"><img src="docs/crescendo.webp" width="620" alt="Crescendo with the Bass preset, and the list of targets and headphones"></p>

## Servers and downloads

Songs from [Jellyfin](https://jellyfin.org) and [Navidrome](https://www.navidrome.org) servers are in the same lists as the songs on the device. A song that is in several places is shown once.

Songs, albums and playlists can be downloaded. Smart downloads fill the space you allow with songs you are likely to play, worked out on the device from your play counts.

The beginnings of the songs you are likely to play next are fetched ahead, so they start at once.

<p align="center"><img src="docs/servers.webp" width="620" alt="The Servers and Downloads pages in Settings"></p>

<p align="right"><a href="#cadence">Back to the top</a></p>

## Search

Tamil and Japanese titles can be typed in Latin letters: `mazhai` finds மழை, `amaoto` finds 雨音.

<p align="center"><img src="docs/search.webp" width="620" alt="Search results for mazhai and amaoto"></p>

## Icons

14 designs in 11 colours.

<details>
<summary>All 154 icons</summary>
<br>

![All 154 icons](docs/icons.webp)

</details>

## Features

<p><img src="docs/pages.webp" width="100%" alt="Home page, albums and queue on an iPhone"></p>

<details>
<summary><b>Library</b>: files, Music app, covers, play counts</summary>

- Plays MP3, AAC, ALAC, FLAC, WAV, AIFF and CAF
- Add files from Settings, or copy them into the Cadence folder with Finder or the Files app
- Songs in the Music library also show up, except Apple Music downloads, which are DRM-protected
- Artists, albums, songs, playlists and folders
- Albums with several discs show where each one begins
- Play counts

</details>

<details>
<summary><b>Playing</b>: gapless, lyrics, sleep timer</summary>

- Gapless playback
- Lyrics from the song's tags, from an `.lrc` or `.txt` file with the same name beside it, or from the server. Timed lyrics follow the song
- Sleep timer
- Output device shown in the player

</details>

<details>
<summary><b>Sound</b>: even volume, sample rate</summary>

- Crescendo remembers the headphones for each output
- Even volume: songs and albums play at about the same loudness
- Plays at the song's own sample rate where the output can

</details>

<details>
<summary><b>Servers and downloads</b>: Jellyfin, Navidrome, offline, smart downloads</summary>

- Several Jellyfin and Navidrome servers at once
- Playlists, favourites, lyrics and covers from the server
- Downloads by song, album or playlist, also from the player. Songs added to a downloaded playlist follow
- Smart downloads, from 1 to 100 GB
- Aggressive caching, off by default, keeps the next 5 songs and the last 5 played
- Separate quality for Wi-Fi, mobile data and downloads
- The formats above and Opus are played as they are. The server converts anything else to MP3

</details>

<details>
<summary><b>Lists</b>: sorting, scrubber, playlists, favourites</summary>

- Sort by year, title, artist, length, date added or plays
- A scrubber on long lists
- Playlists and favourites

</details>

<details>
<summary><b>Accessibility</b>: VoiceOver, text size, reduced motion</summary>

- Labels for VoiceOver
- Settings follow the text size of the device
- Reduced motion, from the device's setting or from Cadence's own

</details>

<details>
<summary><b>Other apps and services</b>: widget, Siri, Shortcuts, ListenBrainz, CarPlay</summary>

- Home Screen widget
- Siri and Shortcuts
- [ListenBrainz](https://listenbrainz.org) scrobbling
- CarPlay, in the Simulator only until Apple grants the entitlement

</details>

<p align="right"><a href="#cadence">Back to the top</a></p>

## What is new

<details>
<summary><b>1.4.1</b>, 2 January 2027</summary>

- 3 fixes for servers that send impossible numbers

</details>

<details>
<summary><b>1.4</b>, 2 January 2027</summary>

- Songs from a server start sooner
- Download button in the player
- Aggressive caching
- Holding a song opens its panel sooner
- 4 fixes

</details>

<details>
<summary><b>1.3</b>, 2 January 2027</summary>

- Songs from Jellyfin and Navidrome servers
- Downloads and smart downloads
- Crescendo, a new equaliser with headphone correction
- Four colour styles and six ways of picking colours
- Play counts
- Settings in short pages
- 11 fixes

</details>

[All changes](CHANGELOG.md)

## Install

Build it with Xcode and install it from there. With a free Apple account it has to be installed again every 7 days, with a paid developer account once a year.

## Build

Needs Xcode 26 and iOS 26. No dependencies.

1. Open `Cadence.xcodeproj` and run it in the Simulator.
2. To run it on an iPhone or iPad, create `Signing/Mine.xcconfig` with your team ID. Git ignores this file.

   ```
   DEVELOPMENT_TEAM = XXXXXXXXXX
   ```

3. Change `CADENCE_ID` in `project.yml` and run [`xcodegen`](https://github.com/yonaskolb/XcodeGen).

## Licence and privacy

[MIT](LICENSE). The fonts, Coiny, Oi and Mochiy Pop P One, are under the [SIL Open Font License](Cadence/Fonts). The headphone corrections come from [AutoEq](https://github.com/jaakkopasanen/AutoEq) by Jaakko Pasanen, under the [MIT licence](Cadence/Sounds/AutoEq-LICENSE.txt).

The device frames in the pictures are [Apple's](https://developer.apple.com/design/resources/) and are not covered by the MIT licence.

[Privacy policy](PRIVACY.md)

Found a bug? [Open an issue](https://github.com/thiruisme/cadence/issues).
