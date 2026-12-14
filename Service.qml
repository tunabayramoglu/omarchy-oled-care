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
// autohide-off), so menu rows can test them. Everything is undone when the
// plugin stops: gaps go back, the bar comes back.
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
    // saved applied gaps, whether the OledCareIcon font is installed (1/0).
    command: ["bash", "-c",
      'd=$1; [[ -f $d/shift-off ]] && echo 0 || echo 1; [[ -f $d/autohide-off ]] && echo 0 || echo 1; ' +
      'cat "$d/interval" 2>/dev/null || echo; sed -n 1p "$d/gaps" 2>/dev/null || echo; sed -n 2p "$d/gaps" 2>/dev/null || echo; ' +
      'fc-list ":charset=10e0d0" family 2>/dev/null | grep -q OledCareIcon && echo 1 || echo 0',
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

  property var pendingShift: null
  function applyShift(x, y) {
    if (shiftProc.running) { pendingShift = [x, y]; return }
    dx = x; dy = y
    shiftProc.command = ["bash", "-c", shiftScript, "oled-care",
      String(x), String(y), baseGaps, appliedGaps, stateDir]
    shiftProc.running = true
  }

  // Reads the gaps, adopts them as the new base if someone else changed them
  // (a config reload, the gaps toggle), sets base+offset when every outer gap
  // is at least 1, and records the offset and gaps. Prints base, then applied
  // (empty when windows couldn't move).
  readonly property string shiftScript: '
    dx=$1 dy=$2 base=$3 applied=$4 state=$5
    cur=$(hyprctl getoption general:gaps_out -j 2>/dev/null | jq -r ".css // empty")
    [[ $cur =~ ^[0-9]+( [0-9]+){3}$ ]] || { echo "$base"; echo; exit 0; }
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
    echo "$base"; echo "$new"'

  Process {
    id: shiftProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var l = text.split("\n")
        root.baseGaps = l[0] || ""
        root.appliedGaps = l[1] || ""
        root.windowShiftAvailable = root.appliedGaps !== ""
      }
    }
    onExited: {
      if (root.pendingShift) {
        var p = root.pendingShift
        root.pendingShift = null
        root.applyShift(p[0], p[1])
      }
    }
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
  property bool hidByUs: false

  readonly property bool wantHidden: loaded && autoHideOn && workspaceBusy && !revealed

  onWantHiddenChanged: updateBar()
  onBarHiddenChanged: if (!barHidden && !wantHidden) hidByUs = false

  function updateBar() {
    if (!loaded || !bar) return
    if (wantHidden && !barHidden) { hidByUs = true; Quickshell.execDetached(["omarchy", "toggle", "bar", "on"]) }
    else if (!wantHidden && barHidden && hidByUs) { hidByUs = false; Quickshell.execDetached(["omarchy", "toggle", "bar", "off"]) }
  }
  function refreshWorkspace() { if (!wsProbe.running) wsProbe.running = true; else wsDebounce.restart() }

  readonly property var workspaceEvents: ["workspace", "workspacev2", "focusedmon", "focusedmonv2",
    "openwindow", "closewindow", "movewindow", "movewindowv2", "changefloatingmode", "fullscreen"]
  Connections {
    target: Hyprland
    function onRawEvent(event) {
      if (root.workspaceEvents.indexOf(event.name) !== -1) {
        // A workspace change ends a hover reveal, as the bar was revealed for the old one.
        if (event.name.indexOf("workspace") === 0 || event.name.indexOf("focusedmon") === 0) root.revealed = false
        wsDebounce.restart()
      }
    }
  }
  Timer { id: wsDebounce; interval: 60; onTriggered: root.refreshWorkspace() }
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

  function popupOpen() {
    if (shell && shell.openPanelIds) for (var k in shell.openPanelIds) if (shell.openPanelIds[k]) return true
    var slots = bar && bar.moduleSlots ? bar.moduleSlots : []
    for (var i = 0; i < slots.length; i++) {
      var item = slots[i] && slots[i].activeItem
      if (item && item.opened === true) return true
    }
    return false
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
      visible: root.barHidden && root.hidByUs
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
      Quickshell.execDetached(["bash", "-c", restoreScript, "oled-care", baseGaps, appliedGaps, stateDir])
    if (hidByUs) Quickshell.execDetached(["omarchy", "toggle", "bar", "off"])
  }
  readonly property string restoreScript: '
    base=$1 applied=$2 state=$3
    cur=$(hyprctl getoption general:gaps_out -j 2>/dev/null | jq -r ".css // empty")
    if [[ $cur == "$applied" ]]; then
      read -r t r b l <<<"$base"
      hyprctl eval "hl.config({ general = { gaps_out = { top = $t, right = $r, bottom = $b, left = $l } } })" >/dev/null
    fi
    echo "0 0" > "$state/shift"
    printf "%s\n%s\n" "$base" "$base" > "$state/gaps"'

  // ---- IPC: omarchy-shell oled-care <method> -------------------------------
  ShellIpc {
    target: "oled-care"

    function status(): string {
      return JSON.stringify({ shift: root.shiftOn, autoHide: root.autoHideOn, interval: root.interval,
        offset: [root.dx, root.dy], windowShift: root.windowShiftAvailable, barHidden: root.barHidden })
    }
    function toggleShift(): string { root.setShift(!root.shiftOn); return root.shiftOn ? "on" : "off" }
    function toggleAutoHide(): string { root.setAutoHide(!root.autoHideOn); return root.autoHideOn ? "on" : "off" }
    function shift(on: string): string { root.setShift(on === "on"); return root.shiftOn ? "on" : "off" }
    function autoHide(on: string): string { root.setAutoHide(on === "on"); return root.autoHideOn ? "on" : "off" }
    function interval(seconds: int): string { return root.setInterval(seconds) ? String(root.interval) : "invalid: 1-86400" }
  }
}
