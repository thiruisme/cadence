<a href="docs/film.mp4?raw=true"><img src="docs/film.webp" width="100%" alt="Cadence playing song after song, each one a poster in the colours of its cover"></a>

<h1 align="center">Cadence</h1>
<p align="center">A music player for iPhone that turns every song into a poster.<br>
It plays the music you own. No account, no ads.</p>
<p align="center"><b><a href="docs/film.mp4?raw=true">Download the film with sound</a></b><br>63 seconds, 9 MB</p>

<p><a href="#player"><img src="docs/menu-player.webp" width="100%" align="top" alt="Player"></a><a href="#swipes"><img src="docs/menu-swipes.webp" width="100%" align="top" alt="Swipes"></a><a href="#search"><img src="docs/menu-search.webp" width="100%" align="top" alt="Search"></a><a href="#icons"><img src="docs/menu-icons.webp" width="100%" align="top" alt="Icons"></a><a href="#build"><img src="docs/menu-build.webp" width="100%" align="top" alt="Build"></a></p>

## Player

The cover picks the colours. The title is cut to fill the page. One of **8 patterns** moves to the beat behind it.

![Four songs playing, each with its own colours, pattern and lettering](docs/player.webp)

Pull the waveform to move through the song. Tap anywhere else to go back.

## Swipes

**7 swipes** do most of the work.

![Swiping to the next song, to the next album, and up to the queue](docs/swipes.webp)

| Where | Swipe | |
|---|:-:|---|
| On the cover | ← | Next song |
| | → | Previous song |
| | ↑ | Next album |
| | ↓ | Previous album |
| Below the cover | ↑ | The queue |
| On a song in a list | → | Play it next |
| | ← | Play it last |

## Search

Pull down on the home page and type it the way it sounds. `mazhai` finds மழை, and `amaoto` finds 雨音.

![Searching for a Tamil song and a Japanese song in Latin letters](docs/search.webp)

## Icons

**154 icons**: 14 designs in 11 colours. Pick yours in the options.

<details>
<summary><b>Show me all of them</b></summary>
<br>

![All 154 icons](docs/icons.webp)

</details>

## Everything else

![The home page, the albums by year, and the queue under the player](docs/pages.webp)

<details>
<summary><b>What it does</b></summary>

- Gapless playback, shuffle and repeat
- Playlists and favourites
- A queue you can add to from any list
- Albums by year, title or artist, with a strip down the side to jump through them
- A sleep timer, in minutes or at the end of the song
- Siri and Shortcuts: play, pause, skip, next album, shuffle everything
- Sends what you listen to to [ListenBrainz](https://listenbrainz.org), if you sign in
- Titles in Latin, Tamil and Japanese each get their own lettering

</details>

<details>
<summary><b>What it plays</b></summary>

MP3, AAC, Apple Lossless, FLAC, WAV, AIFF and CAF files. Add them from the options, or put them in Cadence's folder with Finder or the Files app. Folders stay folders.

It also plays the songs in your phone's Music library. Songs from an Apple Music subscription are locked by Apple, so they don't show up, even when they are downloaded.

</details>

<details>
<summary><b>What it knows about you</b></summary>

Your music stays on your phone. Nothing is sent anywhere unless you sign in to ListenBrainz. The whole answer is in [PRIVACY.md](PRIVACY.md).

</details>

## Build

Cadence isn't on the App Store yet, so for now you build it yourself. It is Swift, SwiftUI and Metal, with **0 dependencies**. You need Xcode 26 and an iPhone on iOS 26, or the Simulator.

1. Open `Cadence.xcodeproj`, choose a simulator and run it.
2. For your own iPhone, make a file called `Mine.xcconfig` in `Signing` with one line in it. Git ignores this file.

   ```
   DEVELOPMENT_TEAM = <your team ID>
   ```

3. Change the bundle identifier in `project.yml` to one of your own, then run [`xcodegen`](https://github.com/yonaskolb/XcodeGen). Run it again whenever you add or remove files.

## Credits

The lettering uses [Coiny](https://fonts.google.com/specimen/Coiny), [Oi](https://fonts.google.com/specimen/Oi) and [Mochiy Pop P One](https://fonts.google.com/specimen/Mochiy+Pop+P+One), under the SIL Open Font License. The licences are in [`Cadence/Fonts`](Cadence/Fonts).

The songs, artists and covers in the film and the pictures are made up.
