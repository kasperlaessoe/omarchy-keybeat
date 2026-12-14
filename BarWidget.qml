import QtQuick
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Key & Beat: the key, chord and tempo of what the speakers play.
//
// Display only. The analyser and its state live in Service.qml, shared by
// every copy of the widget (one per bar/monitor).
BarWidget {
  id: root
  moduleName: "kasper.keybeat"

  // The service may register after the widget is built; look again briefly.
  property var svc: null
  property int lookups: 0
  function findService() {
    svc = root.bar && root.bar.shell ? root.bar.shell.serviceFor("kasper.keybeat") : null
    if (!svc && lookups < 40) { lookups++; serviceLookup.restart() }
  }
  onBarChanged: { lookups = 0; findService() }
  Timer { id: serviceLookup; interval: 250; onTriggered: root.findService() }

  readonly property bool listenWhilePlaying: setting("listenWhilePlaying", true) !== false
  readonly property bool showChord: setting("showChord", false) === true
  readonly property bool showMeter: setting("showMeter", false) === true
  // "now" follows modulations; "overall" is the whole song's key (classical).
  readonly property bool barShowsOverall: setting("barKey", "now") === "overall"
  readonly property bool pulseOn: setting("pulse", true) !== false
  readonly property int historySize: Math.max(1, Math.min(50, Math.round(Number(setting("historySize", 10)) || 10)))

  readonly property int beatOffset: Math.max(-500, Math.min(1000, Math.round(Number(setting("beatOffset", 0)) || 0)))

  function pushSettings() { if (svc) svc.configure(listenWhilePlaying, historySize, beatOffset) }
  onBeatOffsetChanged: pushSettings()
  onSvcChanged: pushSettings()
  onListenWhilePlayingChanged: pushSettings()
  onHistorySizeChanged: pushSettings()
  Component.onCompleted: findService()

  // Mirrors of the service's state (plain bindings, so a preview can set them).
  property bool running: svc ? svc.running : false
  property bool silent: svc ? svc.silent : true
  property real bpm: svc ? svc.bpm : 0
  property int keyTonic: svc ? svc.keyTonic : -1
  property bool keyMinor: svc ? svc.keyMinor : false
  property int homeTonic: svc ? svc.homeTonic : -1
  property bool homeMinor: svc ? svc.homeMinor : false
  property int chordTonic: svc ? svc.chordTonic : -1
  property bool chordMinor: svc ? svc.chordMinor : false
  property int meterBeats: svc ? svc.meterBeats : 0
  property bool meterCompound: svc ? svc.meterCompound : false
  property bool meterSure: svc ? svc.meterSure : false
  property int barPosition: svc ? svc.barPosition : 0
  property int polyBeats: svc ? svc.polyBeats : 0
  property int polyAgainst: svc ? svc.polyAgainst : 0
  property int cyclePosition: svc ? svc.cyclePosition : -1
  readonly property bool hasPoly: polyBeats >= 2 && polyAgainst >= 2
  // Pulses in one cycle: both layers land on them (6 for 3:2, 12 for 3:4).
  readonly property int polyPulses: {
    if (!hasPoly) return 0
    var a = polyBeats, b = polyAgainst
    while (b) { var t = b; b = a % b; a = t }
    return polyBeats * polyAgainst / a
  }
  // The other layer's place in the cycle (0-based), -1 while unknown. The
  // analyser sends only the beat; the other layer's ticks are timed from
  // the tempo, between beats.
  property int otherPosition: -1
  property real otherFlash: 0
  property var otherQueue: []
  onHasPolyChanged: { otherQueue = []; otherTimer.stop(); otherPosition = -1 }
  property var chroma: svc ? svc.chroma : [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
  property var track: svc ? svc.track : null
  property var history: svc ? svc.history : []
  readonly property string errorText: !svc ? ""
    : svc.error === "missing" ? strings.t("error.missing").arg(svc.installHint)
    : svc.error === "failed" ? strings.t("error.failed").arg(svc.errorDetail)
    : ""

  property bool popupOpen: false
  function close() { popupOpen = false }
  function toggle() { popupOpen = !popupOpen }
  function toggleListening() { if (svc) svc.toggleListening() }
  function reanalyse() { if (svc) svc.reanalyse() }

  Connections {
    target: root.svc
    function onBeat(bar) {
      if (!root.pulseOn) return
      beatFlash.restart()
      root.scheduleOther()
    }
  }

  // At the beat in place p of the cycle, the other layer ticks at each j
  // with j·R in [p, p + 1), R = beats / against being its period in beats.
  function scheduleOther() {
    otherTimer.stop()
    otherQueue = []
    var p = cyclePosition
    if (!hasPoly || p < 0 || bpm <= 0) { otherPosition = -1; return }
    var r = polyBeats / polyAgainst
    var ms = 60000 / bpm
    var now = Date.now()
    var q = []
    for (var j = Math.ceil(p / r - 1e-6); j * r < p + 1 - 1e-6; j++) {
      var delay = (j * r - p) * ms
      if (delay < 5) tickOther(j % polyAgainst)
      else q.push({ at: now + delay, j: j % polyAgainst })
    }
    otherQueue = q
    if (q.length > 0) { otherTimer.interval = Math.max(1, Math.round(q[0].at - now)); otherTimer.start() }
  }
  function tickOther(j) {
    otherPosition = j
    otherBlink.restart()
  }
  Timer {
    id: otherTimer
    repeat: false
    onTriggered: {
      var now = Date.now()
      var q = root.otherQueue.slice()
      while (q.length > 0 && q[0].at <= now + 5) root.tickOther(q.shift().j)
      root.otherQueue = q
      if (q.length > 0) { interval = Math.max(1, Math.round(q[0].at - now)); start() }
    }
  }
  SequentialAnimation {
    id: otherBlink
    PropertyAction { target: root; property: "otherFlash"; value: 0.95 }
    NumberAnimation { target: root; property: "otherFlash"; to: 0; duration: Style.duration(220); easing.type: Easing.OutCubic }
  }

  // ---- naming ---------------------------------------------------------------

  readonly property var majorNames: ["C", "D♭", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
  readonly property var minorNames: ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "G♯", "A", "B♭", "B"]
  readonly property var noteNames: ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
  readonly property var majorScale: [0, 2, 4, 5, 7, 9, 11]
  readonly property var minorScale: [0, 2, 3, 5, 7, 8, 10]

  function keyShort(tonic, minor) {
    if (tonic < 0) return "–"
    return minor ? minorNames[tonic] + "m" : majorNames[tonic]
  }
  function keyLong(tonic, minor) {
    if (tonic < 0) return "–"
    return strings.t(minor ? "key.minor" : "key.major").arg(minor ? minorNames[tonic] : majorNames[tonic])
  }
  function chordName(tonic, minor) {
    return tonic < 0 ? "–" : noteNames[tonic] + (minor ? "m" : "")
  }
  // Same names as the analyser's Meter::signature().
  function meterName(beats, compound) {
    if (beats < 2) return ""
    if (compound && beats >= 2 && beats <= 4) return Commons.I18n.formatNumber(beats * 3) + "/" + Commons.I18n.formatNumber(8)
    if (!compound && beats === 7) return Commons.I18n.formatNumber(7) + "/" + Commons.I18n.formatNumber(8)
    return Commons.I18n.formatNumber(beats) + "/" + Commons.I18n.formatNumber(4)
  }
  // "3:2": beats against the other layer.
  readonly property string polyText: hasPoly
    ? Commons.I18n.formatNumber(polyBeats) + ":" + Commons.I18n.formatNumber(polyAgainst) : ""
  readonly property string meterText: meterBeats < 2 ? ""
    : meterSure ? meterName(meterBeats, meterCompound)
    : strings.t("meter.unsure").arg(meterName(meterBeats, meterCompound))
  function keysLine(keys) {
    var parts = []
    for (var i = 0; i < keys.length; i++) parts.push(keyShort(keys[i].tonic, keys[i].minor))
    // A wandering piece: the start and where it ended up.
    if (parts.length > 5) parts = parts.slice(0, 2).concat(["…"], parts.slice(-2))
    return parts.join(" → ")
  }
  function entryKey(e) {
    var k = e.home || (e.keys.length > 0 ? e.keys[0] : null)
    return k ? keyShort(k.tonic, k.minor) : "–"
  }
  function clock(seconds) {
    var s = Math.max(0, Math.round(seconds))
    var m = Math.floor(s / 60)
    s = s % 60
    return Commons.I18n.formatNumber(m) + ":" + (s < 10 ? Commons.I18n.formatNumber(0) : "") + Commons.I18n.formatNumber(s)
  }
  function inKey(pc) {
    if (keyTonic < 0) return false
    var scale = keyMinor ? minorScale : majorScale
    return scale.indexOf((pc - keyTonic + 12) % 12) >= 0
  }

  readonly property bool hasKey: running && keyTonic >= 0
  readonly property string barText: {
    if (!root.running) return "\u{F0F74}"
    if (keyTonic < 0 && bpm <= 0) return "\u{F075A} …"
    var parts = [barShowsOverall && homeTonic >= 0 ? keyShort(homeTonic, homeMinor) : keyShort(keyTonic, keyMinor)]
    if (showChord && chordTonic >= 0) parts.push(chordName(chordTonic, chordMinor))
    if (bpm > 0) parts.push(Commons.I18n.formatNumber(Math.round(bpm)))
    if (showMeter && meterSure && meterBeats >= 2) parts.push(meterName(meterBeats, meterCompound))
    if (showMeter && hasPoly) parts.push(polyText)
    return "\u{F075A} " + parts.join(" · ")
  }

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---- bar ---------------------------------------------------------------------

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.barText
    dimmed: !root.running || root.silent
    tooltipText: !root.running ? (root.errorText || strings.t("tooltip.off"))
      : root.hasKey ? strings.t("tooltip.on").arg(root.keyLong(root.keyTonic, root.keyMinor)).arg(Commons.I18n.formatNumber(Math.round(root.bpm)))
      : strings.t("tooltip.waiting")
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.toggleListening()
      else root.toggle()
    }
  }

  // Once the meter is known, the underline is a ticker: a segment per beat
  // of the bar, the current one lit and the downbeat's a little wider. In a
  // polyrhythm, it runs over the cycle instead, in even segments, with the
  // other layer's just below across the same width: three against two.
  readonly property bool polyTicker: running && pulseOn && hasPoly && cyclePosition >= 0
  readonly property bool ticker: polyTicker || (running && pulseOn && meterSure && meterBeats >= 2 && barPosition > 0)
  readonly property int tickerBeats: polyTicker ? polyBeats : meterBeats
  Row {
    id: tickerRow
    readonly property real span: Math.max(Style.space(14) * Math.max(root.tickerBeats, root.polyTicker ? root.polyAgainst : 0), button.labelWidth * 0.8)
    readonly property real unit: (span - spacing * (root.tickerBeats - 1)) / (root.tickerBeats + (root.polyTicker ? 0 : 0.5))
    anchors.horizontalCenter: parent.horizontalCenter
    anchors.bottom: parent.bottom
    anchors.bottomMargin: Style.space(root.polyTicker ? 4 : 3)
    spacing: Style.space(3)
    visible: root.ticker
    Repeater {
      model: root.ticker ? root.tickerBeats : 0
      delegate: Rectangle {
        required property int index
        readonly property bool current: root.polyTicker ? root.cyclePosition === index : root.barPosition === index + 1
        width: tickerRow.unit * (index === 0 && !root.polyTicker ? 1.5 : 1)
        height: Math.max(1, Style.space(2))
        radius: height / 2
        color: current ? Commons.Color.accent : button.foreground
        // beatMark's opacity is the flash level, even while it's hidden.
        opacity: current ? 0.5 + 0.5 * beatMark.opacity : 0.4
      }
    }
  }

  Row {
    id: otherRow
    readonly property real unit: (tickerRow.span - spacing * (root.polyAgainst - 1)) / root.polyAgainst
    anchors.horizontalCenter: parent.horizontalCenter
    anchors.bottom: parent.bottom
    anchors.bottomMargin: Style.space(1)
    spacing: tickerRow.spacing
    visible: root.polyTicker
    Repeater {
      model: root.polyTicker ? root.polyAgainst : 0
      delegate: Rectangle {
        required property int index
        readonly property bool current: root.otherPosition === index
        width: otherRow.unit
        height: Math.max(1, Style.space(2))
        radius: height / 2
        color: current ? Commons.Color.accent : button.foreground
        opacity: current ? 0.5 + 0.5 * root.otherFlash : 0.3
      }
    }
  }

  // Before that, a short underline that flashes on each beat.
  Rectangle {
    id: beatMark
    anchors.horizontalCenter: parent.horizontalCenter
    anchors.bottom: parent.bottom
    anchors.bottomMargin: Style.space(3)
    width: Math.max(Style.space(8), button.labelWidth * 0.5)
    height: Math.max(1, Style.space(2))
    radius: height / 2
    color: Commons.Color.accent
    opacity: 0
    visible: root.running && root.pulseOn && !root.ticker
  }
  SequentialAnimation {
    id: beatFlash
    PropertyAction { target: beatMark; property: "opacity"; value: 0.95 }
    NumberAnimation { target: beatMark; property: "opacity"; to: 0; duration: Style.duration(220); easing.type: Easing.OutCubic }
  }

  // ---- card ---------------------------------------------------------------------

  component PlainText: Text {
    textFormat: Text.PlainText
    color: Commons.Color.popups.text
    font.family: Style.font.family
    font.pixelSize: Style.font.body
    elide: Text.ElideRight
  }

  component SmallButton: Button {
    fontSize: Style.font.bodySmall
    verticalPadding: Style.space(3)
    horizontalPadding: Style.space(8)
    bordered: true
    foreground: Commons.Color.popups.text
    opacity: enabled ? 1 : 0.45
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(380))
    contentHeight: popup.fittedContentHeight(column.implicitHeight, Style.space(760))

    Column {
      id: column
      width: parent.width
      spacing: Style.space(12)

      // Title and state.
      Item {
        width: parent.width
        height: Math.max(titleText.implicitHeight, stateText.implicitHeight)
        PlainText {
          id: titleText
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          text: strings.t("title")
          font.pixelSize: Style.font.subtitle
          font.bold: true
        }
        PlainText {
          id: stateText
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          text: !root.running ? strings.t("status.off") : root.silent ? strings.t("status.waiting") : strings.t("status.listening")
          font.pixelSize: Style.font.caption
          opacity: 0.6
        }
      }

      // Now playing.
      Column {
        visible: root.track !== null && root.track.title !== ""
        width: parent.width
        spacing: Style.space(1)
        PlainText { width: parent.width; text: root.track ? root.track.title : ""; font.bold: true }
        PlainText { width: parent.width; text: root.track ? root.track.artist : ""; font.pixelSize: Style.font.caption; opacity: 0.6 }
      }

      // Key and tempo.
      Item {
        visible: root.running
        width: parent.width
        height: Math.max(keyColumn.implicitHeight, bpmColumn.implicitHeight)

        Column {
          id: keyColumn
          anchors.left: parent.left
          anchors.right: bpmColumn.left
          anchors.rightMargin: Style.space(8)
          spacing: Style.space(2)
          PlainText {
            width: parent.width
            text: root.keyTonic >= 0 ? root.keyLong(root.keyTonic, root.keyMinor) : strings.t("key.none")
            font.pixelSize: Style.font.display
            font.bold: true
          }
          PlainText {
            width: parent.width
            visible: root.homeTonic >= 0
            text: strings.t("key.overall").arg(root.keyLong(root.homeTonic, root.homeMinor))
            font.pixelSize: Style.font.bodySmall
            font.bold: root.homeTonic !== root.keyTonic || root.homeMinor !== root.keyMinor
          }
          PlainText {
            width: parent.width
            text: strings.t("chord.now").arg(root.chordName(root.chordTonic, root.chordMinor))
            font.pixelSize: Style.font.bodySmall
            opacity: 0.75
          }
        }

        Column {
          id: bpmColumn
          anchors.right: parent.right
          spacing: Style.space(2)
          Row {
            anchors.right: parent.right
            spacing: Style.space(6)
            Rectangle {
              id: beatDot
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(8)
              height: width
              radius: width / 2
              color: Commons.Color.accent
              opacity: beatMark.opacity * 0.85 + 0.15
            }
            PlainText {
              text: root.bpm > 0 ? Commons.I18n.formatNumber(Math.round(root.bpm)) : "–"
              font.pixelSize: Style.font.display
              font.bold: true
            }
          }
          PlainText {
            anchors.right: parent.right
            text: strings.t("bpm")
            font.pixelSize: Style.font.bodySmall
            opacity: 0.75
          }
          // The meter, with a dot per beat of the bar and the current one lit.
          Row {
            anchors.right: parent.right
            visible: root.meterBeats >= 2
            spacing: Style.space(6)
            Row {
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(3)
              visible: root.meterSure
              Repeater {
                model: root.meterSure ? root.meterBeats : 0
                delegate: Rectangle {
                  required property int index
                  readonly property bool current: root.barPosition === index + 1
                  anchors.verticalCenter: parent.verticalCenter
                  width: index === 0 ? Style.space(7) : Style.space(5)
                  height: width
                  radius: width / 2
                  color: current ? Commons.Color.accent : Commons.Color.popups.text
                  opacity: current ? 1 : 0.25
                }
              }
            }
            PlainText {
              text: root.meterText
              font.pixelSize: Style.font.bodySmall
              font.bold: root.meterSure
              opacity: root.meterSure ? 1 : 0.6
              elide: Text.ElideNone
            }
          }
          // A polyrhythm on its shared pulse: a slot per pulse of the cycle,
          // a dot where each layer lands and a speck between, the beat's row
          // on top. 3:2 is six pulses: ●·●·●· over ●··●··.
          Row {
            anchors.right: parent.right
            visible: root.hasPoly
            spacing: Style.space(6)
            Column {
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(3)
              Repeater {
                model: root.hasPoly ? [root.polyBeats, root.polyAgainst] : []
                delegate: Row {
                  id: layer
                  required property int modelData
                  required property int index
                  readonly property bool other: index === 1
                  // Pulses per beat of this layer.
                  readonly property int every: root.polyPulses / modelData
                  readonly property int position: other ? root.otherPosition : root.cyclePosition
                  spacing: 0
                  Repeater {
                    model: root.polyPulses
                    delegate: Item {
                      required property int index
                      readonly property bool lands: index % layer.every === 0
                      readonly property bool current: lands && index / layer.every === layer.position
                      width: Style.space(8)
                      height: Style.space(6)
                      Rectangle {
                        anchors.centerIn: parent
                        width: parent.lands ? Style.space(5) : Math.max(2, Style.space(2))
                        height: width
                        radius: width / 2
                        color: parent.current ? Commons.Color.accent : Commons.Color.popups.text
                        opacity: parent.current ? 1 : parent.lands ? 0.3 : 0.15
                      }
                    }
                  }
                }
              }
            }
            PlainText {
              anchors.verticalCenter: parent.verticalCenter
              text: strings.t("poly.against").arg(Commons.I18n.formatNumber(root.polyBeats)).arg(Commons.I18n.formatNumber(root.polyAgainst))
              font.pixelSize: Style.font.bodySmall
              font.bold: true
              elide: Text.ElideNone
            }
          }
        }
      }

      // Chroma: how much of each note is sounding now; the key's notes in colour.
      Row {
        id: chromaRow
        visible: root.running
        width: parent.width
        spacing: Style.space(3)
        readonly property real barWidth: (width - spacing * 11) / 12

        Repeater {
          model: 12
          delegate: Column {
            id: pcItem
            required property int index
            readonly property bool tonic: index === root.keyTonic
            readonly property bool scale: root.inKey(index)
            width: chromaRow.barWidth
            spacing: Style.space(3)

            Item {
              width: parent.width
              height: Style.space(48)
              Rectangle {
                anchors.bottom: parent.bottom
                width: parent.width
                height: Math.max(Style.space(2), parent.height * (root.chroma[pcItem.index] || 0))
                radius: Style.space(2)
                color: pcItem.scale ? Commons.Color.accent : Commons.Color.popups.text
                opacity: pcItem.tonic ? 1 : pcItem.scale ? 0.6 : 0.22
                Behavior on height { NumberAnimation { duration: Style.duration(90); easing.type: Easing.OutCubic } }
              }
            }
            PlainText {
              width: parent.width
              horizontalAlignment: Text.AlignHCenter
              elide: Text.ElideNone
              text: root.noteNames[pcItem.index]
              font.pixelSize: Style.font.caption
              font.bold: pcItem.tonic
              opacity: pcItem.scale ? 1 : 0.5
            }
          }
        }
      }

      // This song's key timeline.
      PlainText {
        visible: root.track !== null && root.track.keys.length > 0
        width: parent.width
        wrapMode: Text.Wrap
        elide: Text.ElideNone
        font.pixelSize: Style.font.bodySmall
        text: {
          if (!root.track) return ""
          var parts = []
          for (var i = 0; i < root.track.keys.length; i++) {
            var k = root.track.keys[i]
            parts.push(strings.t("song.changeAt").arg(root.keyShort(k.tonic, k.minor)).arg(root.clock(k.at)))
          }
          return strings.t("song.keys").arg(parts.join("  →  "))
        }
      }

      Rectangle { width: parent.width; height: 1; color: Commons.Color.popups.text; opacity: 0.12 }

      PlainText {
        width: parent.width
        text: strings.t("recent")
        font.pixelSize: Style.font.subtitle
        font.bold: true
      }

      PlainText {
        visible: root.history.length === 0
        width: parent.width
        wrapMode: Text.Wrap
        elide: Text.ElideNone
        text: strings.t("recent.empty")
        font.pixelSize: Style.font.bodySmall
        opacity: 0.6
      }

      Column {
        width: parent.width
        spacing: Style.space(8)
        Repeater {
          model: root.history
          delegate: Item {
            id: row
            required property var modelData
            readonly property bool changed: modelData.keys.length > 1
            width: column.width
            height: Math.max(songText.implicitHeight, keyText.implicitHeight)

            Column {
              id: songText
              anchors.left: parent.left
              anchors.right: keyText.left
              anchors.rightMargin: Style.space(10)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(1)
              PlainText { width: parent.width; text: row.modelData.title || strings.t("untitled") }
              PlainText {
                width: parent.width
                text: row.modelData.artist
                visible: text !== ""
                font.pixelSize: Style.font.caption
                opacity: 0.6
              }
            }

            Column {
              id: keyText
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(1)
              PlainText {
                anchors.right: parent.right
                text: (row.changed ? "\u{F0535} " : "") + root.entryKey(row.modelData)
                font.bold: true
                color: row.changed ? Commons.Color.accent : Commons.Color.popups.text
                elide: Text.ElideNone
              }
              PlainText {
                anchors.right: parent.right
                text: [
                  row.changed ? root.keysLine(row.modelData.keys) : "",
                  row.modelData.meter ? root.meterName(row.modelData.meter.beats, row.modelData.meter.compound) : "",
                  row.modelData.bpm > 0 ? strings.t("recent.bpm").arg(Commons.I18n.formatNumber(Math.round(row.modelData.bpm))) : ""
                ].filter(function(s) { return s }).join(" · ")
                font.pixelSize: Style.font.caption
                opacity: 0.6
                elide: Text.ElideNone
              }
            }
          }
        }
      }

      PlainText {
        visible: root.errorText !== ""
        width: parent.width
        text: root.errorText
        color: Commons.Color.urgent
        font.pixelSize: Style.font.bodySmall
        wrapMode: Text.Wrap
        elide: Text.ElideNone
        maximumLineCount: 4
      }

      Row {
        spacing: Style.space(6)
        SmallButton {
          text: root.running ? strings.t("button.stop") : strings.t("button.listen")
          iconText: root.running ? "\u{F075B}" : "\u{F075A}"
          onClicked: root.toggleListening()
        }
        SmallButton {
          text: strings.t("button.reset")
          iconText: "\u{F0709}"
          enabled: root.running
          onClicked: root.reanalyse()
        }
      }

      PlainText {
        width: parent.width
        wrapMode: Text.Wrap
        elide: Text.ElideNone
        text: strings.t("footnote")
        font.pixelSize: Style.font.caption
        opacity: 0.5
      }
    }
  }
}
