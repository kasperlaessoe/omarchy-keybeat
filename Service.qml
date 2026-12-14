import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris
import Quickshell.Services.Pipewire
import qs.Commons

// The one analyser behind every Key & Beat widget (one per bar/monitor).
//
// `keybeat` (Rust, github.com/kasperlaessoe/keybeat) captures the default output's monitor
// with pw-record and prints JSON lines: beats, a status about ten times a
// second, and the list of recent songs. This service starts it while a media
// player plays (or when asked), tells it when the track changes (from MPRIS,
// e.g. Spotify), and keeps the latest state for the widgets to draw.
// Nothing runs while it is off.
Item {
  id: root

  property var shell: null

  readonly property string home: Quickshell.env("HOME")
  // `cargo install` puts it in ~/.cargo/bin, which the shell's PATH may lack.
  readonly property string installHint: "cargo install --locked --git https://github.com/kasperlaessoe/keybeat"
  readonly property string launcher: 'for b in "$(command -v keybeat)" "$HOME/.cargo/bin/keybeat" "$HOME/.local/bin/keybeat"; do '
    + '[ -n "$b" ] && [ -x "$b" ] && exec setpriv --pdeathsig TERM "$b" "$@"; done; exit 127'
  readonly property string historyPath: (Quickshell.env("XDG_STATE_HOME") || home + "/.local/state") + "/kasper-keybeat/history.json"

  // Set by the widgets from their bar settings.
  property bool listenWhilePlaying: true
  property int historySize: 10
  property int beatOffset: 0

  function configure(listenWhilePlaying, historySize, beatOffset) {
    root.listenWhilePlaying = listenWhilePlaying
    root.beatOffset = Math.max(-500, Math.min(1000, Math.round(Number(beatOffset) || 0)))
    var n = Math.max(1, Math.min(50, Math.round(Number(historySize) || 10)))
    if (n !== root.historySize) {
      root.historySize = n
      if (analyzer.running) { analyzer.running = false; restart.start() }
    }
  }

  // bar: the beat's place in the bar (1 = downbeat), 0 while the meter is unknown.
  signal beat(int bar)

  // ---- when to listen ---------------------------------------------------

  // Right click or the popup's button: on regardless of playback, or off
  // until playback next stops.
  property bool manualOn: false
  property bool manualOff: false
  property bool recentlyPlaying: false
  readonly property bool listening: manualOn || (!manualOff && listenWhilePlaying && recentlyPlaying)
  readonly property bool running: analyzer.running

  readonly property var players: Mpris.players ? Mpris.players.values : []
  readonly property var player: {
    var best = null
    for (var i = 0; i < players.length; i++) {
      var p = players[i]
      if (!p || !p.isPlaying) continue
      if (!best || isSpotify(p)) best = p
    }
    return best
  }
  readonly property bool anyPlaying: player !== null
  readonly property string trackTitle: player ? clip(player.trackTitle, 200) : ""
  readonly property string trackArtist: player ? clip(player.trackArtist, 200) : ""
  readonly property string playerName: player ? clip(player.identity || player.dbusName || "", 64) : ""
  readonly property string trackId: player && trackTitle ? [playerName, trackArtist, trackTitle].join("|") : ""

  function isSpotify(p) {
    return String(p.identity || "").toLowerCase().indexOf("spotify") >= 0
      || String(p.dbusName || "").toLowerCase().indexOf("spotify") >= 0
  }

  onAnyPlayingChanged: {
    if (anyPlaying) {
      pauseGrace.stop()
      recentlyPlaying = true
    } else {
      pauseGrace.restart()
    }
  }

  // A pause keeps the song's analysis going for a while.
  Timer {
    id: pauseGrace
    interval: 45000
    onTriggered: { root.recentlyPlaying = false; root.manualOff = false }
  }

  function startListening() { manualOff = false; manualOn = true }
  function stopListening() { manualOn = false; manualOff = anyPlaying || recentlyPlaying }
  function toggleListening() { if (analyzer.running || listening) stopListening(); else startListening() }

  // `omarchy-shell kasper.keybeat listen|stop|toggleListening`
  ShellIpc {
    target: "kasper.keybeat"
    function listen(): void { root.startListening() }
    function stop(): void { root.stopListening() }
    function toggleListening(): void { root.toggleListening() }
  }

  // ---- the analyser -------------------------------------------------------

  property bool silent: true
  property real bpm: 0
  property int keyTonic: -1
  property bool keyMinor: false
  property real keyConf: 0
  // The key of the song as a whole, steady through modulations.
  property int homeTonic: -1
  property bool homeMinor: false
  property int chordTonic: -1
  property bool chordMinor: false
  // Beats in a bar (2–7, 0 = not yet known), and whether each beat divides
  // in three (6/8, 9/8, 12/8). meterSure is false for a likely-but-unproven
  // meter, shown with a question mark.
  property int meterBeats: 0
  property bool meterCompound: false
  property bool meterSure: false
  property int barPosition: 0
  // A second layer against the beat: polyBeats beats against polyAgainst of
  // the other layer in one cycle (3:2), 0 when there is none; cyclePosition
  // is the beat's place in the cycle (0-based), -1 while unknown.
  property int polyBeats: 0
  property int polyAgainst: 0
  property int cyclePosition: -1
  property var chroma: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
  property var track: null
  property var history: []
  // "" | "missing" | "failed"; the widget words it.
  property string error: ""
  property string errorDetail: ""
  property string lastStderr: ""
  property string lastSentTrack: ""
  property int quickExits: 0
  property real startedAt: 0

  function syncProcess() {
    var want = listening && quickExits < 5
    if (analyzer.running !== want) analyzer.running = want
  }
  onListeningChanged: { if (listening) { quickExits = 0; error = "" } syncProcess() }
  Component.onCompleted: { recentlyPlaying = anyPlaying; syncProcess() }

  Process {
    id: analyzer
    stdinEnabled: true
    command: ["sh", "-c", root.launcher, "keybeat", "--keep", String(root.historySize)]
    stdout: SplitParser { onRead: function(line) { root.handleLine(line) } }
    stderr: SplitParser { onRead: function(line) { root.lastStderr = root.clip(line, 300) } }
    onRunningChanged: {
      if (running) {
        root.startedAt = Date.now()
        root.lastSentTrack = ""
        trackSettle.restart()
        root.queryLatency()
        root.sendDelay()
      } else {
        root.clearLive()
        historyFile.reload()
      }
    }
    onExited: function(code) {
      if (!root.listening) return
      if (code === 127) {
        root.error = "missing"
        root.quickExits = 5
        return
      }
      root.quickExits = Date.now() - root.startedAt < 5000 ? root.quickExits + 1 : 0
      if (root.quickExits >= 5) {
        root.error = "failed"
        root.errorDetail = root.lastStderr || String(code)
      }
      if (root.quickExits < 5) restart.start()
    }
  }

  Timer { id: restart; interval: 3000; onTriggered: root.syncProcess() }

  // MPRIS metadata arrives a field at a time; let it settle before telling
  // the analyser a new song began.
  Timer { id: trackSettle; interval: 400; onTriggered: root.sendTrack() }
  onTrackIdChanged: trackSettle.restart()

  function field(s) { return String(s).replace(/[\t\r\n]/g, " ") }

  function sendTrack() {
    if (!analyzer.running || !player || !trackId || trackId === lastSentTrack) return
    lastSentTrack = trackId
    var pos = Number(player.position)
    if (!isFinite(pos) || pos < 0) pos = 0
    analyzer.write(["track", field(trackId), pos.toFixed(1), field(playerName), field(trackArtist), field(trackTitle)].join("\t") + "\n")
  }

  // ---- output latency ---------------------------------------------------------
  //
  // The analyser hears the audio as it leaves for the output; a Bluetooth
  // headset plays it ~0.2 s later. PipeWire knows that delay per output, so
  // beats are held back by it (plus the user's offset) to flash in time.

  readonly property var sink: Pipewire.defaultAudioSink
  readonly property int sinkId: sink ? sink.id : -1
  property real outputLatencyMs: 0
  readonly property int beatDelayMs: Math.max(0, Math.round(outputLatencyMs + beatOffset))

  onSinkIdChanged: queryLatency()
  onBeatDelayMsChanged: sendDelay()

  function sendDelay() {
    if (analyzer.running) analyzer.write("delay " + beatDelayMs + "\n")
  }

  function queryLatency() {
    if (!analyzer.running || sinkId < 0) return
    if (latencyProc.running) { latencyAgain = true; return }
    latencyProc.command = ["pw-dump", String(sinkId)]
    latencyProc.running = true
  }
  property bool latencyAgain: false

  function parseLatency(text) {
    var data
    try { data = JSON.parse(text) } catch (e) { return }
    if (!Array.isArray(data)) return
    var ms = 0
    for (var i = 0; i < data.length && i < 8; i++) {
      var o = data[i]
      if (!o || o.id !== sinkId || !o.info || !o.info.params) continue
      var lat = o.info.params.Latency
      if (!Array.isArray(lat)) continue
      for (var j = 0; j < lat.length && j < 4; j++) {
        var l = lat[j]
        if (!l) continue
        var ns = (Number(l.minNs) + Number(l.maxNs)) / 2
        if (isFinite(ns)) ms = Math.max(ms, ns / 1e6)
      }
    }
    outputLatencyMs = Math.max(0, Math.min(1000, ms))
  }

  Process {
    id: latencyProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.parseLatency(text)
    }
    onExited: if (root.latencyAgain) { root.latencyAgain = false; root.queryLatency() }
  }

  function reanalyse() {
    if (analyzer.running) analyzer.write("reset\n")
  }

  function clearLive() {
    silent = true
    bpm = 0
    keyTonic = -1
    chordTonic = -1
    keyConf = 0
    homeTonic = -1
    meterBeats = 0
    meterCompound = false
    meterSure = false
    barPosition = 0
    polyBeats = 0
    polyAgainst = 0
    cyclePosition = -1
    chroma = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    track = null
  }

  // ---- reading its output (untrusted: bounded and checked) ----------------

  function clip(value, max) {
    var s = value === null || value === undefined ? "" : String(value)
    s = s.replace(/[\u0000-\u001f\u007f]/g, " ").trim()
    return s.length > max ? s.slice(0, max - 1) + "…" : s
  }
  function num(v, lo, hi, fallback) {
    var n = Number(v)
    return v !== null && v !== undefined && isFinite(n) ? Math.max(lo, Math.min(hi, n)) : fallback
  }
  function pitch(v) {
    var n = Number(v)
    return v !== null && v !== undefined && isFinite(n) && n >= 0 && n < 12 ? Math.floor(n) : -1
  }
  function beatsIn(v) {
    var n = Number(v)
    return v !== null && v !== undefined && isFinite(n) && n >= 2 && n <= 7 ? Math.floor(n) : 0
  }
  function cleanMeter(v) {
    if (!v || typeof v !== "object" || beatsIn(v.beats) === 0) return null
    return { beats: beatsIn(v.beats), compound: v.compound === true }
  }
  function cleanKeys(list) {
    var out = []
    if (!Array.isArray(list)) return out
    for (var i = 0; i < list.length && out.length < 32; i++) {
      var k = list[i]
      if (!k || pitch(k.tonic) < 0) continue
      out.push({ tonic: pitch(k.tonic), minor: k.minor === true, at: num(k.at, 0, 86400, 0) })
    }
    return out
  }
  function cleanEntry(e) {
    if (!e || typeof e !== "object") return null
    return {
      title: clip(e.title, 200),
      artist: clip(e.artist, 200),
      bpm: num(e.bpm, 0, 400, 0),
      updated: num(e.updated, 0, 1e11, 0),
      keys: cleanKeys(e.keys),
      home: e.home && pitch(e.home.tonic) >= 0 ? { tonic: pitch(e.home.tonic), minor: e.home.minor === true } : null,
      meter: cleanMeter(e.meter)
    }
  }
  function cleanEntries(list) {
    var out = []
    if (!Array.isArray(list)) return out
    for (var i = 0; i < list.length && out.length < 50; i++) {
      var e = cleanEntry(list[i])
      if (e && e.keys.length > 0) out.push(e)
    }
    return out
  }

  function handleLine(line) {
    if (!line || line.length > 20000) return
    var m
    try { m = JSON.parse(line) } catch (e) { return }
    if (!m || typeof m !== "object") return
    if (m.type === "beat") {
      var b = Number(m.bar)
      barPosition = isFinite(b) && b >= 1 && b <= 7 ? Math.floor(b) : 0
      var c = Number(m.cycle)
      cyclePosition = m.cycle !== null && isFinite(c) && c >= 0 && c < polyBeats ? Math.floor(c) : -1
      root.beat(barPosition)
    } else if (m.type === "status") {
      silent = m.silent === true
      bpm = num(m.bpm, 0, 400, 0)
      keyTonic = pitch(m.key)
      keyMinor = m.minor === true
      keyConf = num(m.keyConf, 0, 1, 0)
      homeTonic = pitch(m.home)
      homeMinor = m.homeMinor === true
      chordTonic = pitch(m.chord)
      chordMinor = m.chordMinor === true
      var named = beatsIn(m.meter)
      var guess = named === 0 ? cleanMeter(m.meterGuess) : null
      meterBeats = named || (guess ? guess.beats : 0)
      meterCompound = named ? m.compound === true : (guess ? guess.compound : false)
      meterSure = named !== 0
      var pb = m.poly ? Number(m.poly.beats) : 0
      var pa = m.poly ? Number(m.poly.against) : 0
      var okPoly = isFinite(pb) && isFinite(pa) && pb >= 2 && pb <= 12 && pa >= 2 && pa <= 16 && pb !== pa
      polyBeats = okPoly ? Math.floor(pb) : 0
      polyAgainst = okPoly ? Math.floor(pa) : 0
      if (!okPoly) cyclePosition = -1
      if (Array.isArray(m.chroma) && m.chroma.length === 12) {
        var c = []
        for (var i = 0; i < 12; i++) c.push(num(m.chroma[i], 0, 1, 0))
        chroma = c
      }
      track = m.track ? cleanEntry(m.track) : null
    } else if (m.type === "history") {
      history = cleanEntries(m.entries)
    }
  }

  // The saved list, for when the analyser isn't running.
  FileView {
    id: historyFile
    path: root.historyPath
    watchChanges: true
    printErrors: false
    onLoaded: {
      if (analyzer.running) return
      var data = null
      try { data = JSON.parse(text()) } catch (e) { data = null }
      root.history = data ? root.cleanEntries(data.entries) : []
    }
    onFileChanged: reload()
  }
}
