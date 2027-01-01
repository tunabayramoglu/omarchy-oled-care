#!/usr/bin/env bash
# Tests the shell scripts inside Service.qml (the pixel-shift step, the window
# check for auto-hide and the cleanup that runs when the plugin stops) against stand-in hyprctl and
# omarchy-toggle-bar commands, in a temporary folder. Nothing on the real
# desktop is read or changed.
#
# usage: tools/test-cleanup.sh        (from the repository root; needs bash, jq, flock, python3)
set -u
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/ctl" "$T/state" "$T/home/.local/state/omarchy/toggles"

# Pull a QML string property out of Service.qml and decode its escapes.
python3 -I - "$T" <<'EOF' || exit 1
import re, sys
t = sys.argv[1]
qml = open("Service.qml").read()
def prop(name):
    m = re.search(r"readonly property string " + name + r": '(.*?)(?<!\\)'\n", qml, re.S)
    if not m: sys.exit(f"no {name} in Service.qml")
    return re.sub(r"\\(.)", lambda e: {"n": "\n", "\\": "\\", "'": "'"}.get(e.group(1), e.group(1)), m.group(1))
open(f"{t}/step.sh", "w").write(prop("lockPreamble") + prop("helpers") + prop("shiftScript"))
open(f"{t}/cleanup.sh", "w").write(prop("helpers") + prop("cleanupScript"))
open(f"{t}/busy.sh", "w").write(prop("busyScript"))
EOF

# hyprctl stand-in. ctl/gaps holds the gaps; ctl/read sets what a readback
# returns: ok, garbage, empty, or after-eval-garbage (fine until a change).
cat > "$T/bin/hyprctl" <<'EOF'
#!/usr/bin/env bash
c=$(dirname "$0")/../ctl
mode=$(cat "$c/read" 2>/dev/null || echo ok)
[[ $mode == after-eval-garbage && -e $c/evaled ]] && mode=garbage
case "$1" in
  -j) cat "$c/batch" 2>/dev/null;;
  getoption)
    case $mode in garbage) echo "error: no socket";; empty) ;; *) echo "{\"css\":\"$(cat "$c/gaps")\"}";; esac;;
  monitors) echo '[{"focused":true,"scale":2}]';;
  eval)
    : > "$c/evaled"
    [[ -e $c/refuse ]] && exit 0
    [[ $2 =~ top\ =\ ([0-9]+),\ right\ =\ ([0-9]+),\ bottom\ =\ ([0-9]+),\ left\ =\ ([0-9]+) ]] &&
      echo "${BASH_REMATCH[*]:1}" > "$c/gaps";;
esac
EOF
cat > "$T/bin/omarchy-toggle-bar" <<'EOF'
#!/usr/bin/env bash
c=$(dirname "$0")/../ctl
[[ -e $c/barstuck ]] && exit 0
f=$HOME/.local/state/omarchy/toggles/bar-off
[[ $1 == on ]] && : > "$f" || rm -f "$f"
EOF
chmod +x "$T/bin/"*

S=$T/state F=$T/home/.local/state/omarchy/toggles/bar-off
fails=0
reset() {   # screen gaps, gaps file ("-" for none), shift file, bar hidden by us (1/0)
  rm -rf "$T/ctl" "$S"; mkdir -p "$T/ctl" "$S"; rm -f "$F"
  echo "$1" > "$T/ctl/gaps"
  [[ $2 == - ]] || printf "%b" "$2" > "$S/gaps"
  echo "$3" > "$S/shift"
  if [[ $4 == 1 ]]; then : > "$S/bar-hidden"; : > "$F"; fi
}
cleanup() { PATH="$T/bin:$PATH" HOME="$T/home" bash -c "state=\$1 token=\$2 qbase=\$3 ours=\$4
$(cat "$T/cleanup.sh")" x "$S" tok "${1:-}" "${2:-0}"; }
step() { PATH="$T/bin:$PATH" bash -c "dx=\$1 dy=\$2 base=\$3 applied=\$4 state=\$5 step=\$6 dir=\$7 token=\$8
$(cat "$T/step.sh")" x "$@"; }
check() {   # name, expected, actual
  if [[ $2 == "$3" ]]; then printf '  ok    %s\n' "$1"
  else printf '  FAIL  %s\n        expected: %s\n        got:      %s\n' "$1" "$2" "$3"; fails=$((fails + 1)); fi
}
state() { echo "screen=$(cat "$T/ctl/gaps") record=$({ tr '\n' '/' < "$S/gaps"; } 2>/dev/null) shift=$(cat "$S/shift") result=$(cat "$S/cleanup-result" 2>/dev/null)"; }
bar() { echo "bar=$([[ -e $F ]] && echo hidden || echo shown) marker=$([[ -e $S/bar-hidden ]] && echo kept || echo cleared)"; }

echo "Cleanup (base 10 10 10 10, screen shifted to 11 9 9 11):"
reset "11 9 9 11" "10 10 10 10\n11 9 9 11\n" "2 -2" 0; cleanup
check "restores and clears the record" "screen=10 10 10 10 record=10 10 10 10/10 10 10 10/ shift=0 0 result=ok" "$(state)"
reset "11 9 9 11" "10 10 10 10\n11 9 9 11\n" "2 -2" 0; echo garbage > "$T/ctl/read"; cleanup
check "garbage readback keeps the record" "screen=11 9 9 11 record=10 10 10 10/11 9 9 11/ shift=2 -2 result=gaps-not-restored" "$(state)"
reset "11 9 9 11" "10 10 10 10\n11 9 9 11\n" "2 -2" 0; echo empty > "$T/ctl/read"; cleanup
check "empty readback keeps the record" "screen=11 9 9 11 record=10 10 10 10/11 9 9 11/ shift=2 -2 result=gaps-not-restored" "$(state)"
reset "11 9 9 11" "10 10 10 10\n11 9 9 11\n" "2 -2" 0; : > "$T/ctl/refuse"; cleanup
check "refused restore keeps the record" "screen=11 9 9 11 record=10 10 10 10/11 9 9 11/ shift=2 -2 result=gaps-not-restored" "$(state)"
reset "11 9 9 11" "10 10 10 10\n10 9 10 11\n" "2 0" 0; cleanup
check "stale record (step cut off) still restored" "screen=10 10 10 10 record=10 10 10 10/10 10 10 10/ shift=0 0 result=ok" "$(state)"
reset "5 5 5 5" "10 10 10 10\n11 9 9 11\n" "2 -2" 0; cleanup
check "gaps the user set are left alone" "screen=5 5 5 5 record=10 10 10 10/10 10 10 10/ shift=0 0 result=ok" "$(state)"
reset "11 9 9 11" - "2 -2" 0; cleanup
check "no record: nothing reset" "screen=11 9 9 11 record= shift=2 -2 result=no-gaps-record" "$(state)"
reset "11 9 9 11" "" "2 -2" 0; cleanup
check "empty record file: nothing reset" "screen=11 9 9 11 record= shift=2 -2 result=no-gaps-record" "$(state)"
reset "11 9 9 11" - "2 -2" 0; cleanup "10 10 10 10"
check "no record, base known in memory: restored" "screen=10 10 10 10 record=10 10 10 10/10 10 10 10/ shift=0 0 result=ok" "$(state)"

echo "Cleanup, bar:"
reset "10 10 10 10" "10 10 10 10\n10 10 10 10\n" "0 0" 1; cleanup "" 0
check "bar this plugin hid is shown, marker cleared" "bar=shown marker=cleared" "$(bar)"
reset "10 10 10 10" "10 10 10 10\n10 10 10 10\n" "0 0" 1; : > "$T/ctl/barstuck"; cleanup "" 0
check "bar that won't show keeps the marker" "bar=hidden marker=kept result=ok bar-not-shown" "$(bar) result=$(cat "$S/cleanup-result")"

echo "Cleanup, lock:"
reset "11 9 9 11" "10 10 10 10\n\n" "0 0" 0
( exec 9>"$S/lock"; flock 9; sleep 2; printf "10 10 10 10\n11 9 9 11\n" > "$S/gaps"; echo "11 9 9 11" > "$T/ctl/gaps" ) &
sleep 0.2; cleanup; wait
check "waits for a change holding the lock, then restores it" "screen=10 10 10 10 result=ok" "screen=$(cat "$T/ctl/gaps") result=$(cat "$S/cleanup-result")"
reset "11 9 9 11" "10 10 10 10\n11 9 9 11\n" "2 -2" 0
( exec 9>"$S/lock"; flock 9; sleep 3 ) &
sleep 0.2; PATH="$T/bin:$PATH" HOME="$T/home" bash -c "state=\$1 token=\$2 qbase=\$3 ours=\$4
$(sed 's/flock -w 60 9/flock -w 1 9/' "$T/cleanup.sh")" x "$S" tok "" 0; wait
check "never restores without the lock" "screen=11 9 9 11 record=10 10 10 10/11 9 9 11/ shift=2 -2 result=lock-timeout" "$(state)"

echo "Shift step (base 10 10 10 10, moving to +1 +1):"
reset "10 10 10 10" "10 10 10 10\n10 10 10 10\n" "0 0" 0
check "normal step" "10 10 10 10|11 9 9 11|1 1|ok" "$(step 1 1 "10 10 10 10" "10 10 10 10" "$S" 2 1 tok | paste -sd'|')"
check "  records written" "screen=11 9 9 11 record=10 10 10 10/11 9 9 11/ shift=2 2 result=" "$(state)"
reset "10 10 10 10" "10 10 10 10\n10 10 10 10\n" "0 0" 0; echo garbage > "$T/ctl/read"
check "unreadable gaps before: nothing done" "|||unreadable" "$(step 1 1 "10 10 10 10" "10 10 10 10" "$S" 2 1 tok | paste -sd'|')"
check "  records untouched" "screen=10 10 10 10 record=10 10 10 10/10 10 10 10/ shift=0 0 result=" "$(state)"
reset "10 10 10 10" "10 10 10 10\n10 10 10 10\n" "0 0" 0; echo after-eval-garbage > "$T/ctl/read"
check "unreadable gaps after the change: unknown" "10 10 10 10|11 9 9 11|1 1|unknown" "$(step 1 1 "10 10 10 10" "10 10 10 10" "$S" 2 1 tok | paste -sd'|')"
check "  record keeps the attempt, offset untouched" "screen=11 9 9 11 record=10 10 10 10/11 9 9 11/ shift=0 0 result=" "$(state)"
reset "10 10 10 10" "10 10 10 10\n10 10 10 10\n" "0 0" 0; : > "$T/ctl/refuse"
check "refused change: failed" "10 10 10 10||0 0|failed" "$(step 1 1 "10 10 10 10" "10 10 10 10" "$S" 2 1 tok | paste -sd'|')"
reset "11 9 9 11" "10 10 10 10\n\n" "2 2" 0
check "next start keeps the base under a leftover shift" "10 10 10 10|10 10 10 10|0 0|ok" "$(step 0 0 "10 10 10 10" "" "$S" 0 1 tok | paste -sd'|')"
reset "5 5 5 5" "10 10 10 10\n11 9 9 11\n" "2 -2" 0
check "gaps the user changed become the base" "5 5 5 5|6 4 4 6|1 1|ok" "$(step 1 1 "10 10 10 10" "11 9 9 11" "$S" 2 1 tok | paste -sd'|')"
reset "10 10 10 10" "10 10 10 10\n10 10 10 10\n" "0 0" 0; : > "$S/stopped-tok"
check "a stopped instance's step does nothing" "|screen=10 10 10 10" "$(step 1 1 "10 10 10 10" "10 10 10 10" "$S" 2 1 tok | paste -sd'|')|screen=$(cat "$T/ctl/gaps")"

echo "Windows on screen (auto-hide):"
busy() {   # windows on workspace 2, open special workspace name, windows on it
  printf '[{"focused":true,"activeWorkspace":{"name":"2"},"specialWorkspace":{"name":"%s"}}]\n' "$2" > "$T/ctl/batch"
  printf '[{"name":"2","windows":%s},{"name":"special:scratchpad","windows":%s},{"name":"3","windows":4}]\n' "$1" "$3" >> "$T/ctl/batch"
  PATH="$T/bin:$PATH" bash "$T/busy.sh"
}
reset "10 10 10 10" - "0 0" 0
check "empty workspace" false "$(busy 0 "" 0)"
check "windows on the workspace" true "$(busy 1 "" 0)"
check "scratchpad with a window over an empty workspace" true "$(busy 0 special:scratchpad 1)"
check "scratchpad closed again" false "$(busy 0 "" 1)"
: > "$T/ctl/batch"
check "no answer from Hyprland: nothing printed" "" "$(busy() { :; }; PATH="$T/bin:$PATH" bash "$T/busy.sh" 2>/dev/null)"

echo
if (( fails )); then echo "$fails failed"; exit 1; fi
echo "all passed"
