# Privacy

Cadence has no account, no ads, no analytics and no tracking. Whoever makes it learns nothing about you.

**Your music stays.** Songs, playlists and settings are kept on your iPhone or iPad and in your own backups. So is a record of what you play: which song, when and for how long, which list it came from, and what kind of device it was heard on. The play counts come from it. The record itself is not sent anywhere. What a music server or ListenBrainz is told, if you sign in to one, is described below. If you let it, Cadence reads the Music library to show and play the songs in it. It never changes anything there. You can take that permission back in the device's Settings.

**Your music server, only if you sign in to one.** Cadence can play songs from a [Jellyfin](https://jellyfin.org) or [Navidrome](https://www.navidrome.org) server. It talks to the address you type in or pick, and to no one in between. It asks that server for its songs, covers, lyrics, playlists and play counts, and tells it what you play, what you mark as a favourite and what you change in its playlists. Your password is used once, to sign in, and is not kept. The key made from it is in the device's keychain. While the page for adding a server is open, Cadence looks for servers on your own network. An address that starts with http:// is not encrypted, and the page says so.

Songs from a server that you played or downloaded are kept on the device and are not part of its backups. So are the beginnings of songs you may play next, and whole songs around the one playing if you switch on aggressive caching. If you switch on smart downloads, Cadence works out from your play counts which songs to download. This is done on the device, and the server sees only which songs are asked for.

**ListenBrainz, only if you sign in.** [ListenBrainz](https://listenbrainz.org) is a separate, open service that keeps a history of what you listen to. If you sign in to it in Cadence, each song you hear is sent to listenbrainz.org under your name: artist, album, title, track number, length, and when you heard it. Your ListenBrainz token is kept in the device's keychain and sent only to ListenBrainz, to say who you are. What waits to be sent while you are offline is kept on the device.

**Taking it back.** Sign out of a server in Cadence: its key and the songs kept from it are deleted from the device. Sign out of ListenBrainz: your token is deleted from the device and nothing more is sent. What was sent before can be deleted on ListenBrainz. Their [privacy policy](https://metabrainz.org/privacy) covers what they keep. Deleting Cadence deletes everything it kept there.

Questions: open an issue in this repository.

Last changed: 2 January 2027
