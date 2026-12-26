<h1 align="center">Cadence</h1>
<p align="center">A music player for iPhone that draws every song as a poster.</p>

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
| Song in a list | → | Play next |
| | ← | Play last |

## Search

Pull down on the home page to search. Tamil and Japanese titles can be typed in Latin letters: `mazhai` finds மழை, `amaoto` finds 雨音.

![Search results for mazhai and amaoto](docs/search.webp)

## Icons

14 designs in 11 colours. Change the icon in the options.

<details>
<summary>All 154 icons</summary>
<br>

![All 154 icons](docs/icons.webp)

</details>

## Features

![Home page, albums and queue](docs/pages.webp)

- Gapless playback
- Playlists, favourites and a queue
- Sort by year, title, artist or length, with a scrubber on long lists
- Sleep timer
- Siri and Shortcuts
- [ListenBrainz](https://listenbrainz.org) scrobbling

<details>
<summary>Supported files</summary>
<br>

MP3, AAC, ALAC, FLAC, WAV, AIFF and CAF.

Add them from the options, or copy them into the Cadence folder with Finder or the Files app. Songs in the Music library also show up, except Apple Music downloads, which are DRM-protected.

</details>

## Build

Needs Xcode 26 and iOS 26. No dependencies.

1. Open `Cadence.xcodeproj` and run it in the Simulator.
2. To run it on an iPhone, create `Signing/Mine.xcconfig` with your team ID. Git ignores this file.

   ```
   DEVELOPMENT_TEAM = XXXXXXXXXX
   ```

3. Change the bundle identifier in `project.yml` and run [`xcodegen`](https://github.com/yonaskolb/XcodeGen).

## Licence

[MIT](LICENSE). The fonts, Coiny, Oi and Mochiy Pop P One, are under the [SIL Open Font License](Cadence/Fonts).

The songs and artists in the screenshots are fictional. [Privacy policy](PRIVACY.md).
