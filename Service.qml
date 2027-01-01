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
// (an open scratchpad counts), and shows it on an empty one. Touching the screen edge the bar lives on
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

  // Every change to the screen (gaps, bar) runs under one lock file in the
  // state folder, so changes never overlap, and the cleanup when the plugin
  // stops waits for any change still running. The cleanup also marks this
  // instance stopped, so a change of this instance still waiting for the
  // lock gives up instead of landing after the cleanup.
  readonly property string token: Date.now().toString(36) + Math.random().toString(36).slice(2, 10)
  readonly property string lockPreamble: '
    mkdir -p "$state" || exit 0
    exec 9>"$state/lock"
    flock -w 15 9 || exit 0
    [[ -e $state/stopped-$token ]] && exit 0
'
  // ---- Errors ----------------------------------------------------------------
  // The last few problems, for `omarchy-shell oled-care diagnose`, and in the
  // shell's log (journalctl --user -b | grep oled-care).
  property var errors: []
  function noteError(what) {
    var line = new Date().toISOString() + " " + what
    console.warn("oled-care: " + what)
    errors = errors.concat([line]).slice(-10)
  }

  // Shell helpers shared by the scripts below. put writes a state file
  // atomically (a temporary file renamed over it), so a crash mid-write never
  // leaves an empty record.
  readonly property string helpers: '
    put() { local f=$state/$1; shift; printf "$@" > "$f.tmp.$$" && mv -f "$f.tmp.$$" "$f"; }
    gaps() { hyprctl getoption general:gaps_out -j 2>/dev/null | jq -r ".css // empty" 2>/dev/null; }
    valid() { [[ $1 =~ ^[0-9]+( [0-9]+){3}$ ]]; }
    # Whether gaps $1 are base $2 moved by a shift: each side off by at most
    # one, top+bottom and left+right unchanged.
    shifted() {
      local t r b l T R B L; read -r t r b l <<<"$1"; read -r T R B L <<<"$2"
      (( t + b == T + B && l + r == L + R && (t - T) * (t - T) <= 1 && (l - L) * (l - L) <= 1 ))
    }
'

  readonly property string stateDir: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/oled-care"

  // ---- Switches -------------------------------------------------------------
  property bool loaded: false
  property bool shiftOn: true
  property bool autoHideOn: true
  property int interval: 200          // seconds between steps (ASUS default)
  property string notifyIcon: "\u{F003B}"   // md-apps; the OledCareIcon glyph once its font is found

  // The switch files mirror shiftOn and autoHideOn. One writer at a time,
  // always writing the latest values, so quick toggles can't land out of
  // order. (The bar-hidden marker is recovery state: it is written under the
  // lock, with the bar change itself, in setBar.)
  property bool flagsDirty: false
  function writeFlags() {
    if (!loaded) return
    if (flagProc.running) { flagsDirty = true; return }
    flagsDirty = false
    flagProc.command = ["bash", "-c",
      'mkdir -p "$1" && cd "$1" || exit; ' +
      'for f in shift-off:$2 autohide-off:$3; do ' +
      '[[ ${f#*:} == 1 ]] && touch "${f%%:*}" || rm -f "${f%%:*}"; done',
      "oled-care", stateDir, shiftOn ? "0" : "1", autoHideOn ? "0" : "1"]
    flagProc.running = true
  }
  Process { id: flagProc; onExited: if (root.flagsDirty) root.writeFlags() }
  function notify(text) {
    Quickshell.execDetached(["omarchy-notification-send", "-g", notifyIcon, text])
  }

  function setShift(on) {
    if (shiftOn === on) return
    shiftOn = on
    writeFlags()
    notify(on ? strings.t("notify.shiftOn") : strings.t("notify.shiftOff"))
    stepNow()
  }
  function setAutoHide(on) {
    if (autoHideOn === on) return
    autoHideOn = on
    writeFlags()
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
    // The records are read under the lock, so a cleanup of a previous
    // instance still running (a plugin reload) finishes first. The cleanup
    // result is reported once, then set aside.
    command: ["bash", "-c",
      'd=$1; mkdir -p "$d"; font=0; fc-list ":charset=10e0d0" family 2>/dev/null | grep -q OledCareIcon && font=1; ' +
      'exec 9>"$d/lock"; flock -w 60 9; ' +
      'find "$d" -maxdepth 1 -name "stopped-*" -mmin +5 -delete 2>/dev/null; [[ -f $d/shift-off ]] && echo 0 || echo 1; [[ -f $d/autohide-off ]] && echo 0 || echo 1; ' +
      '{ cat "$d/interval" || echo; } 2>/dev/null; { sed -n 1p "$d/gaps" || echo; } 2>/dev/null; { sed -n 2p "$d/gaps" || echo; } 2>/dev/null; ' +
      'echo $font; [[ -f $d/bar-hidden ]] && echo 1 || echo 0; { cat "$d/spiral" || echo; } 2>/dev/null; ' +
      '{ cat "$d/cleanup-result" || echo; } 2>/dev/null; mv -f "$d/cleanup-result" "$d/cleanup-result.reported" 2>/dev/null; true',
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
        var cleanup = (l[8] || "").trim()
        if (cleanup !== "" && cleanup !== "ok") root.noteError("the last stop could not finish cleaning up: " + cleanup)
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
  property bool windowShiftAvailable: true   // false while windows can't move
  property string shiftProblem: ""           // "noGaps" (an outer gap is 0) or "failed" (Hyprland refused)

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
    shiftProc.command = ["bash", "-c", 'dx=$1 dy=$2 base=$3 applied=$4 state=$5 step=$6 dir=$7 token=$8\n' + lockPreamble + helpers + shiftScript, "oled-care",
      String(x), String(y), baseGaps, appliedGaps, stateDir, String(step), String(direction), token]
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
  // is at least 1, reads them back to check Hyprland took them, and records
  // the offset and gaps. Prints base, then applied (empty when windows
  // couldn't move), the offset that took effect, and the result: ok, noGaps,
  // failed (Hyprland kept other gaps), unreadable (no readable gaps before
  // the change: nothing done) or unknown (no readable gaps after it: the
  // records keep the attempted change).
  // The gaps file is written before the change, so a step cut off halfway
  // still leaves a record the cleanup can restore from.
  readonly property string shiftScript: '
    cur=$(gaps)
    valid "$cur" || { echo; echo; echo; echo unreadable; exit 0; }
    # Adopt gaps someone else set as the new base, but not gaps that are the
    # base moved by a shift (a step or cleanup that did not finish).
    if [[ -z $base ]] || { [[ $cur != "$applied" ]] && ! shifted "$cur" "$base"; }; then base=$cur; fi
    read -r t r b l <<<"$base"
    new="" result=noGaps
    if (( t >= 1 && r >= 1 && b >= 1 && l >= 1 )); then
      new="$((t + dy)) $((r - dx)) $((b - dy)) $((l + dx))" result=ok
      read -r nt nr nb nl <<<"$new"
      if [[ $new != "$cur" ]]; then
        put gaps "%s\n%s\n" "$base" "$new"
        hyprctl eval "hl.config({ general = { gaps_out = { top = $nt, right = $nr, bottom = $nb, left = $nl } } })" >/dev/null 2>&1
        now=""
        for try in 1 2 3; do now=$(gaps); valid "$now" && break; sleep 0.2; done
        if ! valid "$now"; then
          # The change may or may not have landed: keep the records as
          # written before it, and leave the offset and spiral files alone.
          echo "$base"; echo "$new"; echo "$dx $dy"; echo unknown; exit 0
        fi
        [[ $now == "$new" ]] || { new="" result=failed; }
      fi
    fi
    s=$(hyprctl monitors -j 2>/dev/null | jq -r "[.[]|select(.focused)][0].scale // 1 | round" 2>/dev/null)
    [[ $s =~ ^[0-9]+$ ]] || s=1
    [[ -n $new ]] || { dx=0; dy=0; }
    put shift "%s %s\n" $((dx * s)) $((dy * s))
    put gaps "%s\n%s\n" "$base" "$new"
    put spiral "%s %s\n" "$step" "$dir"
    echo "$base"; echo "$new"; echo "$dx $dy"; echo "$result"'

  Process {
    id: shiftProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        // Nothing printed: the step gave up (lock timeout, instance stopping)
        // and changed nothing, so keep what we know.
        if (text.trim() === "") { root.shiftOutputDone = true; root.shiftPartDone(); return }
        var l = text.split("\n")
        if (l[3] === "unreadable") {
          // Nothing was changed: keep what we know.
          root.noteError("could not read gaps_out from Hyprland; step skipped")
          root.shiftOutputDone = true; root.shiftPartDone(); return
        }
        root.baseGaps = l[0] || ""
        root.appliedGaps = l[1] || ""
        if (l[3] === "unknown") {
          // The change may have landed: the records match the attempt, and
          // the offset stays as it was until a readback confirms it.
          root.noteError("could not read gaps_out back after a change; records kept")
          root.shiftOutputDone = true; root.shiftPartDone(); return
        }
        root.windowShiftAvailable = root.appliedGaps !== ""
        root.shiftProblem = l[3] === "noGaps" || l[3] === "failed" ? l[3] : ""
        if (l[3] === "failed") root.noteError("Hyprland did not take the gap change (gaps_out stayed different from " + (l[0] || "?") + " + offset)")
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

  readonly property bool wantHidden: loaded && autoHideOn && workspaceBusy && !revealed

  // The bar state this plugin's last toggle is waiting for (null: none). The
  // toggle goes through a few processes and a file watch, so barHidden trails
  // it; until it lands, updateBar waits rather than toggle again.
  property var expectHidden: null
  Timer {
    id: expectTimeout
    interval: 3000
    onTriggered: {
      root.noteError("bar toggle (" + (root.expectHidden ? "hide" : "show") + ") did not take effect within 3 s")
      root.expectHidden = null
      root.updateBar()
    }
  }

  function setBar(hide) {
    hidByUs = hide
    expectHidden = hide
    expectTimeout.restart()
    // The bar-hidden marker is set before hiding and cleared after showing,
    // in the same locked step, so it always covers a bar this plugin hid.
    Quickshell.execDetached(["bash", "-c", 'state=$1 token=$2\n' + lockPreamble +
      'if [[ $3 == on ]]; then : > "$state/bar-hidden"; omarchy-toggle-bar on 9>&-; ' +
      'else omarchy-toggle-bar off 9>&-; rm -f "$state/bar-hidden"; fi',
      "oled-care", stateDir, token, hide ? "on" : "off"])
  }
  // The user took the bar over: it is no longer ours to restore.
  function dropBarMarker() {
    Quickshell.execDetached(["bash", "-c", 'state=$1 token=$2\n' + lockPreamble + 'rm -f "$state/bar-hidden"',
      "oled-care", stateDir, token])
  }

  onWantHiddenChanged: updateBar()
  onBarHiddenChanged: {
    // The shell disconnects the bar while unloading the plugin: that is not
    // the user showing the bar.
    if (!bar) return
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
      if (hidByUs) { hidByUs = false; dropBarMarker() }
    }
  }

  // The bar settles its own hidden state as the shell starts: changes before
  // then are not the user's.
  property bool settled: false
  Timer {
    running: root.loaded
    interval: 2000
    onTriggered: {
      root.settled = true
      // On a plugin reload the previous instance's cleanup can run after this
      // one started, showing the bar and clearing the marker under it. Bring
      // the marker in line with the bar now, and the bar with the rule.
      if (root.hidByUs && !root.barHidden && root.expectHidden === null) root.hidByUs = false
      if (root.expectHidden === null) root.syncBarMarker()   // a toggle in flight sets it itself
      root.updateBar()
    }
  }
  function syncBarMarker() {
    Quickshell.execDetached(["bash", "-c", 'state=$1 token=$2\n' + lockPreamble +
      'if [[ $3 == 1 ]]; then : > "$state/bar-hidden"; else rm -f "$state/bar-hidden"; fi',
      "oled-care", stateDir, token, hidByUs && barHidden ? "1" : "0"])
  }

  function updateBar() {
    if (!loaded || !bar || expectHidden !== null) return
    if (wantHidden && !barHidden) setBar(true)
    else if (!wantHidden && barHidden && hidByUs) setBar(false)
  }
  function refreshWorkspace() { if (!autoHideOn) return; if (!wsProbe.running) wsProbe.running = true; else wsDebounce.restart() }

  readonly property var workspaceEvents: ["workspace", "workspacev2", "focusedmon", "focusedmonv2",
    "openwindow", "closewindow", "movewindow", "movewindowv2", "changefloatingmode", "fullscreen",
    "activespecial", "activespecialv2"]
  Connections {
    target: Hyprland
    function onRawEvent(event) {
      // A config reload puts the configured gaps back: shift from them again.
      if (event.name === "configreloaded") { reloadDebounce.restart(); return }
      // With auto-hide off nothing here needs the workspace: spawn nothing.
      if (root.autoHideOn && root.workspaceEvents.indexOf(event.name) !== -1) {
        // A workspace change ends a hover reveal, as the bar was revealed for the old one.
        if (/^(workspace|focusedmon|activespecial)/.test(event.name)) root.revealed = false
        wsDebounce.restart()
      }
    }
  }
  Timer { id: wsDebounce; interval: 60; onTriggered: root.refreshWorkspace() }
  Timer { id: reloadDebounce; interval: 300; onTriggered: root.stepNow() }
  // Prints true when the focused monitor shows a window: on its workspace, or
  // on a scratchpad (special workspace) open over it, which activeworkspace
  // does not report.
  readonly property string busyScript: '
    hyprctl -j --batch "monitors;workspaces" | jq -s \'
      .[1] as $ws | [.[0][] | select(.focused) | .activeWorkspace.name, .specialWorkspace.name] as $shown
      | any($ws[]; .windows > 0 and (.name as $n | $shown | index($n) != null))\''
  Process {
    id: wsProbe
    command: ["bash", "-c", root.busyScript]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var busy = text.trim()
        if (busy === "true" || busy === "false") root.workspaceBusy = busy === "true"
        else root.noteError("could not read the workspaces from hyprctl")
        root.updateBar()
      }
    }
  }

  // ---- Hover reveal ---------------------------------------------------------
  property int awayPolls: 0

  // A plugin's service can't see the bar's popups, but a bar widget's bar
  // object tells whether any popup or panel is open on the bar. The bar
  // button hands its bar object in here.
  property var widgetBars: []
  // Every monitor's button shares one bar object, so it is listed once per
  // button and a button going away takes only its own entry.
  function addWidgetBar(b) { if (b) widgetBars = widgetBars.concat([b]) }
  function removeWidgetBar(b) {
    var i = widgetBars.indexOf(b)
    if (i !== -1) { var l = widgetBars.slice(); l.splice(i, 1); widgetBars = l }
  }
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

  // How far, in logical pixels, the pointer is beyond the bar on the screen
  // it is on (0 or less: on the bar). Uses that screen's own bar thickness,
  // which a notch can make larger than the configured size.
  function beyondBar(x, y) {
    var screens = Quickshell.screens
    for (var i = 0; i < screens.length; i++) {
      var s = screens[i]
      if (x < s.x || x >= s.x + s.width || y < s.y || y >= s.y + s.height) continue
      var size = bar && typeof bar.barSizeFor === "function" ? bar.barSizeFor(s.name) : barSize
      var d = barEdge === "bottom" ? s.y + s.height - 1 - y
        : barEdge === "left" ? x - s.x
        : barEdge === "right" ? s.x + s.width - 1 - x
        : y - s.y
      return d - size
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
        try { p = JSON.parse(text) } catch (e) { root.noteError("could not read hyprctl cursorpos: " + e); return }
        if (root.beyondBar(p.x, p.y) > 6 && !root.popupOpen()) root.awayPolls++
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
  // One detached cleanup under the same lock as every change: it starts once
  // a change still running has finished, and this instance's changes still
  // waiting for the lock are dropped. It checks its own work and retries.
  Component.onDestruction: {
    // The bar is ours to show if this plugin hid it, or a toggle of ours
    // hadn't landed yet.
    var ours = hidByUs || expectHidden !== null
    Quickshell.execDetached(["bash", "-c", 'state=$1 token=$2 qbase=$3 ours=$4\n' + helpers + cleanupScript, "oled-care", stateDir, token, baseGaps, ours ? "1" : "0"])
  }
  // Restoration state (the gaps file, the bar-hidden marker) is cleared only
  // once the restore is confirmed; if the lock can't be had or a restore
  // doesn't take, it stays for the next start to recover from.
  readonly property string cleanupScript: '
    mkdir -p "$state" || exit 0
    : > "$state/stopped-$token"
    exec 9>"$state/lock"
    # Changes hold the lock for well under a second; wait up to a minute,
    # and never restore without it.
    flock -w 60 9 || { put cleanup-result "lock-timeout\\n"; exit 0; }
    result=ok
    base="" applied=""
    [[ -f $state/gaps ]] && { read -r base; read -r applied; } < "$state/gaps"
    valid "$base" || base=$qbase
    if valid "$base"; then
      read -r t r b l <<<"$base"
      done=0
      # Up to three restores, each read back; the fourth pass only reads.
      for try in 1 2 3 4; do
        cur=$(gaps)
        # No readable answer from Hyprland proves nothing: try again, and keep
        # the record if it never answers.
        if ! valid "$cur"; then sleep 0.3; continue; fi
        if [[ $cur == "$base" ]]; then done=1; break; fi
        # Leave gaps someone else set; undo only what a shift did.
        if [[ $cur != "$applied" ]] && ! shifted "$cur" "$base"; then done=1; break; fi
        (( try < 4 )) || break
        hyprctl eval "hl.config({ general = { gaps_out = { top = $t, right = $r, bottom = $b, left = $l } } })" >/dev/null 2>&1
        sleep 0.2
      done
      if [[ $done == 1 ]]; then
        put gaps "%s\n%s\n" "$base" "$base"
        put shift "0 0\n"
      else
        result=gaps-not-restored
      fi
    else
      # No record of the original gaps: nothing can be restored or verified,
      # so nothing is reset either.
      result=no-gaps-record
    fi
    if [[ $ours == 1 || -e $state/bar-hidden ]]; then
      : > "$state/bar-hidden"
      for try in 1 2 3; do
        omarchy-toggle-bar off 9>&- >/dev/null 2>&1
        sleep 0.3
        if ! [[ -e $HOME/.local/state/omarchy/toggles/bar-off ]]; then rm -f "$state/bar-hidden"; break; fi
      done
      [[ -e $state/bar-hidden ]] && result="$result bar-not-shown"
    fi
    put cleanup-result "%s\n" "${result# }"'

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
          offset: [root.dx, root.dy], windowShift: root.windowShiftAvailable, problem: root.shiftProblem, barHidden: root.barHidden })
      }
      // Everything an issue report needs from inside the plugin, as JSON.
      function diagnose(): string {
        return JSON.stringify({
          plugin: root.manifest && root.manifest.id ? root.manifest.id : "tunabayramoglu.oled-care",
          version: root.manifest && root.manifest.version ? root.manifest.version : "",
          loaded: root.loaded, shift: root.shiftOn, autoHide: root.autoHideOn, interval: root.interval,
          step: root.step, direction: root.direction, offset: [root.dx, root.dy],
          baseGaps: root.baseGaps, appliedGaps: root.appliedGaps, problem: root.shiftProblem,
          bar: { edge: root.barEdge, size: root.barSize, hidden: root.barHidden, hidByUs: root.hidByUs,
            pendingToggle: root.expectHidden, revealed: root.revealed, workspaceBusy: root.workspaceBusy,
            buttonsOnBar: root.widgetBars.length, popupOpen: root.popupOpen() },
          screens: Quickshell.screens.map(function(s) { return s.name + " " + s.width + "x" + s.height + "+" + s.x + "+" + s.y }),
          errors: root.errors
        }, null, 2)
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
