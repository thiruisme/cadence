# Checks for the streaming code

`Cadence/Streaming` has no interface in it and compiles on its own. These checks run it from the command line on a Mac against real servers.

    check.sh up              start the two test servers and the bad lines in front of them
    check.sh build           compile
    check.sh alone habits    what needs no server
    check.sh jumps asks reads smaller rough stubborn ahead app doors once odd
- `stubborn`: no line at all, songs that are gone, far shorter than said, or replaced by others; signing in again in the middle of a song
    check.sh down            stop everything again

`ONLY=jellyfin` limits the parts that need a server to one kind of server. `T=` sets the time limit of a part in seconds.

| Part | What it holds the code to |
|---|---|
| alone | addresses, dates, the store of songs, the catalogue file with 50 000 songs, the same songs on two servers |
| habits | smart downloads: 72 made-up listeners, compared with keeping the last played and the most played |
| jumps | into the middle of FLAC and MP3 files of which nothing has arrived |
| asks | catalogue, favourites, playlists, plays, lyrics, covers, finding a server, wrong passwords |
| reads | every kind of file, compared with Apple's own reader sample by sample; three songs without a gap |
| smaller | songs made smaller by the server |
| rough | a line that breaks off, dies and comes back, or is slow |
| ahead | the start of a song: how little of every kind of file is enough to begin it, with and without a large picture; what is fetched first on each kind of network, for a page and for a finger, and far ahead |
| app | signing in, favourites without a line, songs kept on the device, signing out |
| doors | somebody else at the server's address in another network: nothing that opens the server is sent there |
| once | the song that plays is downloaded: it is not fetched a second time |
| odd | a server whose numbers no song can have: sizes, lengths, dates, counts. Nothing ends the app, and the song is played. `CASE=` runs one of them |

The servers are two containers, `cadence-jellyfin` on port 18096 and `cadence-navidrome` on port 14533, with the music that `make.py` makes. `setup.py` makes the account in them. The files are kept in `~/Library/Caches/cadence-checks`, or where `CADENCE_CHECKS` points.

## Another kind of server

1. One file in `Cadence/Streaming`, like `Navidrome.swift`, with a type that follows `MusicService`. The comments there say what each function has to do.
2. Its name in `Services.all`, in `Service.swift`.
3. A test server with the same music, and its two ports in `places`, in `main.swift`.

Nothing else knows one kind from the other: not the player, not the settings, not the store. When all parts say ALL GOOD, it works in both apps.
