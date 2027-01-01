<h1 align="center">Cadence</h1>
<p align="center">A music player for iPhone and iPad that draws every song as a poster.</p>

<p><img src="docs/film.webp" width="100%" alt="Songs playing in Cadence"></p>

<p><a href="#player"><img src="docs/menu-player.webp" width="100%" align="top" alt="Player"></a><a href="#swipes"><img src="docs/menu-swipes.webp" width="100%" align="top" alt="Swipes"></a><a href="#search"><img src="docs/menu-search.webp" width="100%" align="top" alt="Search"></a><a href="#icons"><img src="docs/menu-icons.webp" width="100%" align="top" alt="Icons"></a><a href="#build"><img src="docs/menu-build.webp" width="100%" align="top" alt="Build"></a></p>

## Player

The colours come from the album cover. There are 8 background patterns, and they move with the beat.

![Four songs playing in Cadence](docs/player.webp)

Drag the waveform to seek. Tap anywhere else to go back to the list.

## Swipes

![Next song, next album, and the queue](docs/swipes.webp)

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

## iPhone Duo and iPad

On an open iPhone Duo, and on an iPad held sideways, there are two pages side by side. The queue comes in from the right. The waveform in the bar at the foot can be dragged to seek.

![Home page, albums, an album with two discs, and the player on an open iPhone Duo](docs/wide.webp)

## Search

Tamil and Japanese titles can be typed in Latin letters: `mazhai` finds மழை, `amaoto` finds 雨音.

![Search results for mazhai and amaoto](docs/search.webp)

## Icons

14 designs in 11 colours. Change the icon in Settings.

<details>
<summary>All 154 icons</summary>
<br>

![All 154 icons](docs/icons.webp)

</details>

## Features

![Home page, albums and queue](docs/pages.webp)

- Gapless playback
- Songs from a [Jellyfin](https://jellyfin.org) or [Navidrome](https://www.navidrome.org) server, beside the ones on the device. Several servers at once: a song that is on more than one is shown once
- Downloads for offline use, by song, album or playlist
- Smart downloads: fills the space you allow with songs, albums and artists you are likely to play, worked out on the device from your play counts. Off until you switch it on
- Play counts, and sorting by them
- Playlists, favourites and a queue. Songs in a playlist can be moved by dragging
- Sort by year, title, artist, length or date added, with a scrubber on long lists
- Lyrics from the song's tags, or from an `.lrc` or `.txt` file with the same name beside it. Timed lyrics follow the song; tap a line to go to it
- Even volume: songs and albums play at about the same loudness
- Crescendo, an equaliser that can be switched off: 1 to 31 bands, 9 presets and your own. It can cancel the sound of 6,033 headphones and imitate another one, use a target curve such as Harman or diffuse field, or read a curve from a file
- The player shows which device the sound comes out of. Tap it to pick another
- Home Screen widget
- CarPlay screens. They need a CarPlay entitlement from Apple, so they are only on in Simulator builds
- Albums with several discs show where each one begins
- Sleep timer
- Reduced motion
- Siri and Shortcuts
- [ListenBrainz](https://listenbrainz.org) scrobbling

<details>
<summary>Supported files</summary>
<br>

MP3, AAC, ALAC, FLAC, WAV, AIFF and CAF.

Add them from Settings, or copy them into the Cadence folder with Finder or the Files app. Songs in the Music library also show up, except Apple Music downloads, which are DRM-protected.

From a server, these and Opus are played as they are. The server converts anything else to MP3.

</details>

## Build

Needs Xcode 26 and iOS 26. No dependencies.

1. Open `Cadence.xcodeproj` and run it in the Simulator.
2. To run it on an iPhone or iPad, create `Signing/Mine.xcconfig` with your team ID. Git ignores this file.

   ```
   DEVELOPMENT_TEAM = XXXXXXXXXX
   ```

3. Change `CADENCE_ID` in `project.yml` and run [`xcodegen`](https://github.com/yonaskolb/XcodeGen).

## Licence

[MIT](LICENSE). The fonts, Coiny, Oi and Mochiy Pop P One, are under the [SIL Open Font License](Cadence/Fonts). The headphone corrections come from [AutoEq](https://github.com/jaakkopasanen/AutoEq) by Jaakko Pasanen, under the [MIT licence](Cadence/Sounds/AutoEq-LICENSE.txt).

The songs and artists in the screenshots are fictional. [Privacy policy](PRIVACY.md).
