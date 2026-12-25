# RexMusic

A music player that lives in a [Rex](https://www.superlogical.com/rex) pane. Browse charts and playlists,
search, press enter on a song, and it plays. Lyrics scroll under the list, and the music keeps going after
you close the pane. Sign in by scanning a QR code to get your own playlists and daily recommendations.

```
  RexMusic › Charts › Hot Songs                                                  200 songs

  ▸ 1. ♪ First song                       Artist            Album              ♥  2:50
    2. Second song                        Artist            Album                 3:29
    3. Third song                         Artist            Album                 3:52
    4. Fourth song                        Artist            Album                 3:40

  the line before
  the line being sung   its translation
  the line after

  ▶ ♥ First song - Artist                                   320k   ↻ repeat all   vol 80%
  ━━━━━━━━━━━━━━━━━━━━━━━━━━━●──────────────────────────────────────────── 1:02 / 2:50
  enter play · a play next · f like · s save · space pause · [ ] prev next · ? keys
```

The layout follows [go-musicfox](https://github.com/go-musicfox/go-musicfox): a menu you walk into, lyrics,
the current song, and a progress bar. It is a native Rex block rather than a program in a terminal, so
other panes, scripts, and the command palette can control it.

## Requirements

- Rex with Lua block plugins, on macOS.
- The Xcode command line tools (`xcode-select --install`). The audio engine is a small Swift file that
  the plugin compiles the first time you play a song. That takes a few seconds, once.
- `curl`, which macOS has.

## Install

```sh
git clone https://github.com/0xfelixli/rexmusic ~/src/rexmusic
ln -s ~/src/rexmusic ~/.config/rex/rexmusic
```

Add to `~/.config/rex/init.lua`:

```lua
rex.plugin{ name = "rexmusic", module = "rexmusic" }
require("rexmusic.config") {}
```

Then open the command palette and run **Toggle RexMusic**. It opens the player under the pane you are in,
and closes it when you run it again. **Open RexMusic in a New Tab** gives it a tab of its own, or takes
you to the one that is already open. You can also open one anywhere with
`rex block new felix.rexmusic.player`.

To bind keys, name them when you load the config module:

```lua
require("rexmusic.config") { panel = "shift+cmd+j", toggle = "f8", next = "f9" }
```

The names are `panel`, `tab`, `toggle`, `next`, `previous`, and `like`.

## Keys

| Key | Action |
| --- | --- |
| `enter` | Open the menu, or play the song. A list you play from becomes the queue. |
| `esc`, `backspace` | Back one menu |
| `h` `j` `k` `l`, arrows | Move |
| `g`, `G` | First, last |
| `space` | Pause or resume |
| `[`, `]` | Previous, next song |
| `,`, `.` | Back, forward 10 seconds |
| `-`, `=` | Volume down, up |
| `m` | Play mode: in order, repeat all, repeat one, shuffle |
| `f` | Like or unlike the selected song |
| `a` | Play the selected song next |
| `d` | Remove from the queue, the liked songs, or the saved playlists |
| `s` | Save the playlist you are in, or remove it from the saved ones |
| `/` | Search |
| `tab` | In a search, switch between songs, playlists, albums, and artists |
| `t` | Show the queue at the song that is playing |
| `r` | Reload the list |
| `x` | Stop |
| `?` | Show these keys |
| `q` | Close the pane. The music keeps playing. |

With the mouse: click an item to select it and click it again to open or play it, scroll to move, click
the progress bar to jump there, and click the line with the song's name to pause or resume.

## Menus

- **Charts**, **Recommended playlists**, **Popular playlists**: lists of playlists from the music service.
- **Search**: songs first. `tab` switches to playlists, albums, and artists.
- **Liked songs**, **Recently played**, **Saved playlists**: kept on your machine, not in an account.
- **Daily recommendations**, **My playlists**: from your account, after you sign in.
- **Queue**: what plays next. `enter` jumps to a song and `d` removes one.
- **Open a playlist by link**: paste a playlist link or its ID.

## Where the music comes from

RexMusic uses the web API of NetEase Cloud Music. Without signing in you get the charts, public
playlists, search, lyrics, and every song that is free to stream. Songs that need a subscription show
dimmed, and the player skips them and says so. This API is not official or documented, so it can change.

## Signing in

Choose **Sign in**, the last item of the first menu. RexMusic draws a QR code. Open the NetEase Cloud
Music app on your phone, scan the code, and confirm there. The pane needs about 55 columns by 30 rows to
show the code, so use a tab of its own if the pane is small.

Signed in, the first menu starts with **Daily recommendations** and **My playlists**, and the songs your
subscription covers play. **Sign out** replaces Sign in at the end of the menu.

The session cookie that the service returns is saved in `<state>/cookies.txt`, readable only by you.
Signing out ends the session and deletes the file. The like key (`f`) still keeps its list on your
machine and does not change the account's liked songs.

If you prefer not to scan, save the `Cookie` header of a signed-in browser session in a file and name
it in the settings. RexMusic then uses that file and hides Sign in and Sign out.

```lua
rex.plugin{ name = "rexmusic", module = "rexmusic", settings = {
  cookie_file = "/path/to/cookie.txt",
} }
```

## Settings

All of them are optional.

| Setting | Default | What it is |
| --- | --- | --- |
| `cookie_file` | none | A file that holds the `Cookie` header of a signed-in session |
| `state` | `~/.local/state/rexmusic` | The directory for the saved state and the engine |
| `api` | `https://music.163.com` | The address of the music service |
| `engine` | built from `engine/engine.swift` | The command that starts the audio engine |

## How it works

The pane is drawn by a Lua block plugin. A pane can't keep a child process alive between callbacks, so
the sound comes from a separate process: `engine/engine.swift`, about 200 lines around the system's
`AVPlayer`. It also turns the sign-in link into a QR code. The plugin compiles it into the state directory the first time it is needed, and compiles it
again when the source changes. The two sides talk through three files in `<state>/engine/`:

- `q/`: the plugin adds one file per command, such as play, pause, or seek. The engine handles them
  in order.
- `status`: the engine writes what is playing and where it is, twice a second.
- `alive`: the plugin touches it every two seconds while a song is playing or paused.

The engine exits by itself 20 seconds after the plugin stops touching `alive`, so it never outlives Rex
by more than that. If the engine dies, the player starts it again and continues where the song stopped.

The queue, the play mode, the volume, the liked songs, the saved playlists, and the last 200 songs you
played are saved in `<state>/state.json`.

## What it sends, and where

- Requests to the music service for the lists, the search you type, lyrics, and the address of each
  song you play. They carry a browser user agent and, once you sign in, your session cookie.
- The audio engine fetches the song from the address the service returns.

Nothing else leaves your machine. Liked songs, saved playlists, and the play history stay in the state
file.

## Scripting

Every control is also a method of the block, so a script or a key binding can use it.

```sh
rex block call -b BLOCK status
rex block call -b BLOCK search '{"text":"jay chou","kind":"songs"}'
rex block call -b BLOCK select '{"index":1}'
rex block call -b BLOCK open
rex block call -b BLOCK volume '{"value":40}'
```

The methods are `status`, `toggle`, `next`, `previous`, `stop`, `volume`, `seek`, `mode`, `like`,
`search`, `playlist`, `select`, `open`, `back`, and `view`.

## Test

```sh
./test.sh          # everything
./test.sh core     # one file from tests/
```

Each test starts its own Rex server, a fake music service on localhost, and a silent engine. The tests
don't use your Rex server or the network, and they make no sound. They need `jq`, `python3`, and
`swiftc`.

`sh tests/manual/live.sh` runs one pass against the real music service, with the volume at zero.

## Limitations

- macOS only, because the engine uses `AVPlayer`.
- Signing in is by QR code only. Liking a song does not change the account's liked songs.
- The media keys and the system's Now Playing widget don't control it. Bind keys in Rex instead.
- After Rex quits, the music can keep playing for up to 20 seconds.
