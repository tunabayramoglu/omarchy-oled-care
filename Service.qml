import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import qs.Commons

// OLED Care: pixel shift, bar auto-hide and hover reveal, in the shell.
//
// Pixel shift follows the behaviour of ASUS's OLED shifter (MyASUS): every
// 200 s it takes one step on a 3x3 grid of radius 1, walking a spiral forward
// and then back. Here a step moves every tiled window by one logical pixel,
// by moving Hyprland's outer gaps (top/left grow while bottom/right shrink by
// the same amount, so no window changes size and nothing is drawn black).
// The current offset, in physical pixels, is written to
// $XDG_STATE_HOME/oled-care/shift ("dx dy") for wallpaper plugins to follow.
//
// Bar auto-hide hides the Omarchy bar while the focused workspace has windows,
// and shows it on an empty one. Touching the screen edge the bar lives on
// shows it until the pointer moves away.
//
// The two switches are files in $XDG_STATE_HOME/oled-care (shift-off,
// autohide-off), so menu rows can test them. The same folder keeps the
// interval, the gaps, the spiral position and whether the plugin hid the bar,
// so a crash or restart picks up where it left off. Everything is undone when
// the plugin stops: gaps go back, the bar comes back.
Item {
  id: root

  // Injected by omarchy-shell.
  property var shell: null
  property var manifest: null

  readonly property string stateDir: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/oled-care"

  // ---- Switches -------------------------------------------------------------
  property bool loaded: false
  property bool shiftOn: true
  property bool autoHideOn: true
  property int interval: 200          // seconds between steps (ASUS default)
  property string notifyIcon: "\u{F003B}"   // md-apps; the OledCareIcon glyph once its font is found

  function setFlag(name, present) {
    Quickshell.execDetached(["bash", "-c", present
      ? 'mkdir -p "$1" && touch "$1/$2"' : 'rm -f "$1/$2"', "oled-care", stateDir, name])
  }
  function notify(text) {
    Quickshell.execDetached(["omarchy-notification-send", "-g", notifyIcon, text])
  }

  function setShift(on) {
    if (shiftOn === on) return
    shiftOn = on
    setFlag("shift-off", !on)
    notify(on ? strings.t("notify.shiftOn") : strings.t("notify.shiftOff"))
    stepNow()
  }
  function setAutoHide(on) {
    if (autoHideOn === on) return
    autoHideOn = on
    setFlag("autohide-off", !on)
    notify(on ? strings.t("notify.autoHideOn") : strings.t("notify.autoHideOff"))
    revealed = false
    refreshWorkspace()
    updateBar()
  }
  function setInterval(seconds) {
    var s = Math.round(Number(seconds))
    if (!(s >= 1 && s <= 86400)) return false
    interval = s
    Quickshell.execDetached(["bash", "-c", 'mkdir -p "$1" && printf "%s\\n" "$2" > "$1/interval"', "oled-care", stateDir, String(s)])
    return true
  }

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  Process {
    id: loadState
    running: true
    // Prints: shift on (1/0), auto-hide on (1/0), interval, saved base gaps,
    // saved applied gaps, whether the OledCareIcon font is installed (1/0),
    // whether this plugin had hidden the bar (1/0), spiral "step direction".
    command: ["bash", "-c",
      'd=$1; [[ -f $d/shift-off ]] && echo 0 || echo 1; [[ -f $d/autohide-off ]] && echo 0 || echo 1; ' +
      'cat "$d/interval" 2>/dev/null || echo; sed -n 1p "$d/gaps" 2>/dev/null || echo; sed -n 2p "$d/gaps" 2>/dev/null || echo; ' +
      'fc-list ":charset=10e0d0" family 2>/dev/null | grep -q OledCareIcon && echo 1 || echo 0; ' +
      '[[ -f $d/bar-hidden ]] && echo 1 || echo 0; cat "$d/spiral" 2>/dev/null || echo',
      "oled-care", root.stateDir]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var l = text.split("\n")
        root.shiftOn = l[0] !== "0"
        root.autoHideOn = l[1] !== "0"
        var iv = parseInt(l[2]); if (iv >= 1 && iv <= 86400) root.interval = iv
        // Gaps a previous run left shifted (a crash, a killed shell): the next
        // step sees them still as it left them and puts the base back.
        if (/^\d+ \d+ \d+ \d+$/.test(l[3] || "")) root.baseGaps = l[3]
        if (/^\d+ \d+ \d+ \d+$/.test(l[4] || "")) root.appliedGaps = l[4]
        if (l[5] === "1") root.notifyIcon = "\u{10E0D0}"
        // A bar this plugin hid before it stopped uncleanly (a crash, a killed
        // shell): Omarchy keeps it hidden across restarts, so it is still ours
        // to show again.
        root.hidByUs = l[6] === "1"
        var sp = (l[7] || "").split(" ")
        var st = parseInt(sp[0]), dir = parseInt(sp[1])
        if (st >= 0 && st < root.spiral.length && (dir === 1 || dir === -1)) { root.step = st; root.direction = dir }
        root.loaded = true
        root.stepNow()
        root.refreshWorkspace()
      }
    }
  }

  // ---- Pixel shift ----------------------------------------------------------
  // Spiral from the centre, clockwise, as ASUS orders its nine positions.
  readonly property var spiral: [[0,0],[1,0],[1,1],[0,1],[-1,1],[-1,0],[-1,-1],[0,-1],[1,-1]]
  property int step: 0
  property int direction: 1
  property int dx: 0
  property int dy: 0
  property string baseGaps: ""      // "top right bottom left" when unshifted
  property string appliedGaps: ""   // what the last step set
  property bool windowShiftAvailable: true   // false while any outer gap is 0

  function stepNow() {
    if (!loaded) return
    var p = shiftOn ? spiral[step] : [0, 0]
    applyShift(p[0], p[1])
  }
  function advance() {
    if (step + direction >= spiral.length || step + direction < 0) direction = -direction
    step += direction
    stepNow()
  }

  // One step runs at a time. A step asked for while one runs waits until that
  // one has both exited and handed back its gaps, so it starts from them.
  property var pendingShift: null
  property bool shiftBusy: false
  property bool shiftOutputDone: false
  property bool shiftExitDone: false
  function applyShift(x, y) {
    if (shiftBusy) { pendingShift = [x, y]; return }
    shiftBusy = true
    shiftOutputDone = false
    shiftExitDone = false
    shiftProc.command = ["bash", "-c", shiftScript, "oled-care",
      String(x), String(y), baseGaps, appliedGaps, stateDir, String(step), String(direction)]
    shiftProc.running = true
  }
  function shiftPartDone() {
    if (!shiftOutputDone || !shiftExitDone) return
    shiftBusy = false
    if (pendingShift) {
      var p = pendingShift
      pendingShift = null
      applyShift(p[0], p[1])
    }
  }

  // Reads the gaps, adopts them as the new base if someone else changed them
  // (a config reload, the gaps toggle), sets base+offset when every outer gap
  // is at least 1, and records the offset and gaps. Prints base, then applied
  // (empty when windows couldn't move), then the offset that took effect.
  readonly property string shiftScript: '
    dx=$1 dy=$2 base=$3 applied=$4 state=$5 step=$6 dir=$7
    cur=$(hyprctl getoption general:gaps_out -j 2>/dev/null | jq -r ".css // empty")
    [[ $cur =~ ^[0-9]+( [0-9]+){3}$ ]] || { echo "$base"; echo; echo 0 0; exit 0; }
    if [[ -z $base || $cur != "$applied" ]]; then base=$cur; fi
    read -r t r b l <<<"$base"
    new=""
    if (( t >= 1 && r >= 1 && b >= 1 && l >= 1 )); then
      new="$((t + dy)) $((r - dx)) $((b - dy)) $((l + dx))"
      read -r nt nr nb nl <<<"$new"
      [[ $new == "$cur" ]] || hyprctl eval "hl.config({ general = { gaps_out = { top = $nt, right = $nr, bottom = $nb, left = $nl } } })" >/dev/null
    fi
    s=$(hyprctl monitors -j 2>/dev/null | jq -r "[.[]|select(.focused)][0].scale // 1 | round")
    [[ $s =~ ^[0-9]+$ ]] || s=1
    [[ -n $new ]] || { dx=0; dy=0; }
    mkdir -p "$state"
    printf "%s %s\n" $((dx * s)) $((dy * s)) > "$state/shift"
    printf "%s\n%s\n" "$base" "$new" > "$state/gaps"
    printf "%s %s\n" "$step" "$dir" > "$state/spiral"
    echo "$base"; echo "$new"; echo "$dx $dy"'

  Process {
    id: shiftProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var l = text.split("\n")
        root.baseGaps = l[0] || ""
        root.appliedGaps = l[1] || ""
        root.windowShiftAvailable = root.appliedGaps !== ""
        var o = (l[2] || "0 0").split(" ")
        root.dx = parseInt(o[0]) || 0
        root.dy = parseInt(o[1]) || 0
        root.shiftOutputDone = true
        root.shiftPartDone()
      }
    }
    onExited: { root.shiftExitDone = true; root.shiftPartDone() }
  }

  Timer {
    interval: root.interval * 1000
    repeat: true
    running: root.loaded && root.shiftOn
    onTriggered: root.advance()
  }

  // ---- Bar auto-hide --------------------------------------------------------
  readonly property var bar: shell ? shell.bar : null
  readonly property bool barHidden: bar ? bar.barHidden === true : false
  readonly property int barSize: bar && bar.barSize ? bar.barSize : 32
  readonly property string barEdge: bar && bar.position ? String(bar.position) : "top"

  property bool workspaceBusy: false   // the focused workspace has windows
  property bool revealed: false        // shown by touching the edge
  // Whether the bar is hidden because this plugin hid it. Kept in a file too,
  // as Omarchy keeps the bar hidden across a shell restart.
  property bool hidByUs: false
  onHidByUsChanged: if (loaded) setFlag("bar-hidden", hidByUs)

  readonly property bool wantHidden: loaded && autoHideOn && workspaceBusy && !revealed

  // The bar state this plugin's last toggle is waiting for (null: none). The
  // toggle goes through a few processes and a file watch, so barHidden trails
  // it; until it lands, updateBar waits rather than toggle again.
  property var expectHidden: null
  Timer { id: expectTimeout; interval: 3000; onTriggered: { root.expectHidden = null; root.updateBar() } }

  function setBar(hide) {
    hidByUs = hide
    expectHidden = hide
    expectTimeout.restart()
    Quickshell.execDetached(["omarchy-toggle-bar", hide ? "on" : "off"])
  }

  onWantHiddenChanged: updateBar()
  onBarHiddenChanged: {
    if (expectHidden !== null && barHidden === expectHidden) {
      // Our own toggle landed: catch up with anything that changed meanwhile.
      expectHidden = null
      expectTimeout.stop()
      updateBar()
    } else if (settled) {
      // Someone else toggled the bar (the user, a peek key). Leave their choice
      // alone: a bar they hid stays hidden, and a bar they showed hides again
      // at the next workspace or window change.
      expectHidden = null
      expectTimeout.stop()
      hidByUs = false
    }
  }

  // The bar settles its own hidden state as the shell starts: changes before
  // then are not the user's.
  property bool settled: false
  Timer { running: root.loaded; interval: 2000; onTriggered: root.settled = true }

  function updateBar() {
    if (!loaded || !bar || expectHidden !== null) return
    if (wantHidden && !barHidden) setBar(true)
    else if (!wantHidden && barHidden && hidByUs) setBar(false)
  }
  function refreshWorkspace() { if (!wsProbe.running) wsProbe.running = true; else wsDebounce.restart() }

  readonly property var workspaceEvents: ["workspace", "workspacev2", "focusedmon", "focusedmonv2",
    "openwindow", "closewindow", "movewindow", "movewindowv2", "changefloatingmode", "fullscreen"]
  Connections {
    target: Hyprland
    function onRawEvent(event) {
      // A config reload puts the configured gaps back: shift from them again.
      if (event.name === "configreloaded") { reloadDebounce.restart(); return }
      if (root.workspaceEvents.indexOf(event.name) !== -1) {
        // A workspace change ends a hover reveal, as the bar was revealed for the old one.
        if (event.name.indexOf("workspace") === 0 || event.name.indexOf("focusedmon") === 0) root.revealed = false
        wsDebounce.restart()
      }
    }
  }
  Timer { id: wsDebounce; interval: 60; onTriggered: root.refreshWorkspace() }
  Timer { id: reloadDebounce; interval: 300; onTriggered: root.stepNow() }
  Process {
    id: wsProbe
    command: ["hyprctl", "activeworkspace", "-j"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try { root.workspaceBusy = JSON.parse(text).windows > 0 } catch (e) {}
        root.updateBar()
      }
    }
  }

  // ---- Hover reveal ---------------------------------------------------------
  property int awayPolls: 0

  // A plugin's service can't see the bar's popups, but a bar widget's bar
  // object tells whether any popup or panel is open from that bar. The bar
  // button hands its bar objects in here (one per monitor's bar).
  property var widgetBars: []
  function addWidgetBar(b) { if (b && widgetBars.indexOf(b) === -1) widgetBars = widgetBars.concat([b]) }
  function removeWidgetBar(b) { widgetBars = widgetBars.filter(function(x) { return x !== b }) }
  function popupOpen() {
    for (var i = 0; i < widgetBars.length; i++) if (widgetBars[i] && widgetBars[i].activePopout) return true
    return false
  }

  // Whether the bar's edge of this screen is an outer edge of the desktop, so
  // the pointer crossing to a neighbouring monitor doesn't touch the strip.
  function outerEdge(s) {
    var screens = Quickshell.screens
    for (var i = 0; i < screens.length; i++) {
      var t = screens[i]
      if (t === s) continue
      var xOverlap = t.x < s.x + s.width && s.x < t.x + t.width
      var yOverlap = t.y < s.y + s.height && s.y < t.y + t.height
      if (barEdge === "top" && xOverlap && t.y + t.height === s.y) return false
      if (barEdge === "bottom" && xOverlap && t.y === s.y + s.height) return false
      if (barEdge === "left" && yOverlap && t.x + t.width === s.x) return false
      if (barEdge === "right" && yOverlap && t.x === s.x + s.width) return false
    }
    return true
  }

  // Distance in logical pixels from the pointer to the bar's edge of the
  // screen it is on.
  function edgeDistance(x, y) {
    var screens = Quickshell.screens
    for (var i = 0; i < screens.length; i++) {
      var s = screens[i]
      if (x < s.x || x >= s.x + s.width || y < s.y || y >= s.y + s.height) continue
      if (barEdge === "bottom") return s.y + s.height - 1 - y
      if (barEdge === "left") return x - s.x
      if (barEdge === "right") return s.x + s.width - 1 - x
      return y - s.y
    }
    return 0
  }

  Process {
    id: cursorProbe
    command: ["hyprctl", "cursorpos", "-j"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var p
        try { p = JSON.parse(text) } catch (e) { return }
        if (root.edgeDistance(p.x, p.y) > root.barSize + 6 && !root.popupOpen()) root.awayPolls++
        else root.awayPolls = 0
        if (root.awayPolls >= 2) { root.awayPolls = 0; root.revealed = false }
      }
    }
  }
  // About 0.5 s from leaving the bar to it hiding: two polls 250 ms apart.
  Timer {
    interval: 250
    repeat: true
    running: root.revealed && !root.barHidden
    onTriggered: if (!cursorProbe.running) cursorProbe.running = true
  }

  Variants {
    model: Quickshell.screens

    PanelWindow {
      required property var modelData
      screen: modelData
      visible: root.barHidden && root.hidByUs && root.outerEdge(modelData)
      anchors {
        top: root.barEdge !== "bottom"
        bottom: root.barEdge !== "top"
        left: root.barEdge !== "right"
        right: root.barEdge !== "left"
      }
      implicitHeight: 1
      implicitWidth: 1
      color: "transparent"
      exclusionMode: ExclusionMode.Ignore
      WlrLayershell.namespace: "oled-care-reveal"
      WlrLayershell.layer: WlrLayer.Top   // fullscreen windows cover it
      WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

      MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        onEntered: { root.awayPolls = 0; root.revealed = true }
      }
    }
  }

  // ---- Stop: undo everything ----------------------------------------------
  Component.onDestruction: {
    if (baseGaps !== "" && appliedGaps !== "")
      Quickshell.execDetached(["bash", "-c", restoreScript, "oled-care", baseGaps, appliedGaps, stateDir, shiftBusy ? "1" : "0"])
    if (hidByUs) Quickshell.execDetached(["bash", "-c", 'rm -f "$1/bar-hidden"; omarchy-toggle-bar off', "oled-care", stateDir])
  }
  // When a step was still running, waits for it and takes the gaps it set
  // from the gaps file, so its late change doesn't outlive the restore.
  readonly property string restoreScript: '
    base=$1 applied=$2 state=$3 busy=$4
    if [[ $busy == 1 ]]; then
      sleep 1
      { read -r fbase; read -r fapplied; } < "$state/gaps" 2>/dev/null
      [[ $fbase =~ ^[0-9]+( [0-9]+){3}$ ]] && base=$fbase
      [[ $fapplied =~ ^[0-9]+( [0-9]+){3}$ ]] && applied=$fapplied
    fi
    cur=$(hyprctl getoption general:gaps_out -j 2>/dev/null | jq -r ".css // empty")
    if [[ $cur == "$applied" ]]; then
      read -r t r b l <<<"$base"
      hyprctl eval "hl.config({ general = { gaps_out = { top = $t, right = $r, bottom = $b, left = $l } } })" >/dev/null
    fi
    echo "0 0" > "$state/shift"
    printf "%s\n%s\n" "$base" "$base" > "$state/gaps"'

  // ---- IPC: omarchy-shell oled-care <method> -------------------------------
  // Answers as oled-care, and as tunabayramoglu.oled-care in case another
  // plugin ever takes the short name.
  function parseSwitch(v) {
    var t = String(v).toLowerCase()
    if (["on", "true", "1", "yes"].indexOf(t) !== -1) return true
    if (["off", "false", "0", "no"].indexOf(t) !== -1) return false
    return null
  }
  Instantiator {
    model: ["oled-care", "tunabayramoglu.oled-care"]
    delegate: ShellIpc {
      target: modelData

      function status(): string {
        return JSON.stringify({ shift: root.shiftOn, autoHide: root.autoHideOn, interval: root.interval,
          offset: [root.dx, root.dy], windowShift: root.windowShiftAvailable, barHidden: root.barHidden })
      }
      function toggleShift(): string { root.setShift(!root.shiftOn); return root.shiftOn ? "on" : "off" }
      function toggleAutoHide(): string { root.setAutoHide(!root.autoHideOn); return root.autoHideOn ? "on" : "off" }
      function shift(on: string): string {
        var v = root.parseSwitch(on); if (v === null) return "invalid: on|off"
        root.setShift(v); return root.shiftOn ? "on" : "off"
      }
      function autoHide(on: string): string {
        var v = root.parseSwitch(on); if (v === null) return "invalid: on|off"
        root.setAutoHide(v); return root.autoHideOn ? "on" : "off"
      }
      function interval(seconds: int): string { return root.setInterval(seconds) ? String(root.interval) : "invalid: 1-86400" }
    }
  }
}
