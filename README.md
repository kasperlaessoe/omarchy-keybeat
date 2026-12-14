# Key & Beat for Omarchy

An Omarchy bar widget that hears what your speakers play and shows its
**key and tempo**, flashing on the beat (wider on the one). Click it for the
**meter** (4/4, 3/4, 6/8…) with the beat of the bar, a **polyrhythm** (3:2,
three beats against two of another layer) with both layers' beats, the
chord being played now, the notes sounding, this song's key timeline, and
your **last songs with their key changes**. A ↗ marks a song that lifted into a new key.

```
♫ G · 104
```

It reads the playing song from Spotify (or any MPRIS player), so the history
says which song changed key and when: `G at 0:00 → A at 2:41`.

## Install

The analysis runs in [keybeat](https://github.com/kasperlaessoe/keybeat), a
small Rust program. Install it, then the plugin:

```sh
cargo install --locked --git https://github.com/kasperlaessoe/keybeat
omarchy plugin add https://github.com/kasperlaessoe/omarchy-keybeat --enable
```

## Use

- **Click**: the card with key, chord, BPM, meter, the notes sounding now
  (the key's notes in colour), and recent songs. A meter with a question
  mark is a likely guess the music hasn't made certain yet. In a
  polyrhythm the underline becomes two rows, the beat's and the other
  layer's below it, each lighting its own beats across the cycle.
- **Right click**: start or stop listening.
- `omarchy-shell kasper.keybeat listen | stop | toggleListening` from a
  keybinding.

By default it listens whenever a media player is playing and stops 45 s
after you pause. Nothing runs while it's off, and nothing is recorded or
sent anywhere: it analyses the audio output locally, using about half a
percent of one CPU core.

## Settings

Set with `omarchy bar set kasper.keybeat <key> <value>`:

| Key | Default | |
|---|---|---|
| `listenWhilePlaying` | `true` | Listen whenever a media player plays |
| `barKey` | `now` | `now` follows modulations; `overall` is the whole song's key, steadier for classical music |
| `showChord` | `false` | Show the current chord in the bar too |
| `showMeter` | `false` | Show the meter (and a polyrhythm, 3:2) in the bar too, once it's certain |
| `pulse` | `true` | Flash on the beat, wider on the first beat of the bar |
| `beatOffset` | `0` | Milliseconds added to the output's own delay, which is read from PipeWire (~190 ms for Bluetooth headphones). Raise it if the flash comes early, lower it if late |
| `historySize` | `10` | Songs to remember |

The widget follows Omarchy's theme and language (English and Danish so far).

## License

MIT
