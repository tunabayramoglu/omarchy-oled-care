# OLED Care for Omarchy

Less burn-in risk for OLED screens, laptop or monitor, on [Omarchy](https://omarchy.org): a pixel shift that slowly moves your windows, and a bar that gets out of the way. One shell plugin, with a bar button to switch both.

![The OLED Care button on the bar](screenshots/bar.png)

## What you'll see

- The bar disappears while you have windows open. Move the pointer to that edge of the screen and it comes back.
- Every few minutes your windows move by a hair. You will rarely notice.
- **Fullscreen and floating windows don't move**, so a game or video left fullscreen is not protected by the shift.

## What it does

- **Pixel shift.** Every 200 seconds every tiled window moves by one logical pixel (two physical pixels at scale 2), stepping around a 3×3 spiral and back: the pattern ASUS's OLED shifter (MyASUS) uses on Windows. Windows move by shifting Hyprland's outer gaps, so nothing is resized, nothing is painted black, and clicks land where you see them.
- **Bar auto-hide.** The bar hides while the current workspace (or an open scratchpad) has windows and comes back on an empty one, so its icons don't sit on the same pixels all day. Tiled windows grow into the bar's space while it is hidden, as with `omarchy toggle bar`.
- **Hover reveal.** Touch the screen edge the bar lives on and the bar comes back; it hides again half a second after the pointer leaves it, but not while one of the bar's popups or panels is open.
- **Bar button.** A 3×3 grid that fades along the shift's spiral. Click: pixel shift on/off. Right-click: auto-hide on/off. The grid dims while pixel shift is off, and the tooltip says when windows can't move. Each switch shows a notification.

Turning a feature off, or removing the plugin, puts everything back: the gaps return to what they were and the bar is shown.

## Install

```bash
omarchy plugin add https://github.com/tunabayramoglu/omarchy-oled-care.git --enable
omarchy restart shell
```

The restart loads the plugin's background service. `plugin add` asks which bar section the button goes in (with `--yes`, the right section); move it later with `omarchy bar put tunabayramoglu.oled-care --section <section>`. Keep the button on the bar: the hover reveal learns from it whether a popup is open.

It uses `hyprctl`, `jq`, `flock` (util-linux) and `fc-list` (fontconfig), all present on a standard Omarchy install.

Pixel shift needs Hyprland's outer gaps to be at least 1 (Omarchy's default is 10). With gaps turned off windows stay put, and the button's tooltip says so.

## Commands

```bash
omarchy-shell oled-care toggleShift       # pixel shift on/off
omarchy-shell oled-care toggleAutoHide    # bar auto-hide on/off
omarchy-shell oled-care shift on|off
omarchy-shell oled-care autoHide on|off
omarchy-shell oled-care interval 200      # seconds between steps, kept across restarts
omarchy-shell oled-care status            # JSON
omarchy-shell oled-care diagnose          # state and recent errors, for bug reports
```

`shift` and `autoHide` also take `true`/`false`, `yes`/`no` and `1`/`0`. The same commands answer as `omarchy-shell tunabayramoglu.oled-care …`.

A key to peek at the hidden bar, in `~/.config/hypr/bindings.lua`. The bar stays until the next workspace or window change:

```lua
o.bind("SUPER + ALT + B", "Peek bar", "omarchy toggle bar")
```

## Toggle menu rows (optional)

To switch both features from the Omarchy menu (Trigger › Toggle), add these rows to `~/.config/omarchy/extensions/omarchy-menu.jsonc`:

```jsonc
"trigger.toggle.oled-shift-on": {"icon":"\uDBF8\uDCD0","iconFont":"OledCareIcon","label":"Pixel Shift On","description":"OLED care: nudge windows one pixel every 200 s","when":"[[ -f ${XDG_STATE_HOME:-$HOME/.local/state}/oled-care/shift-off ]]","action":"omarchy-shell oled-care toggleShift"},
"trigger.toggle.oled-shift-off": {"icon":"\uDBF8\uDCD0","iconFont":"OledCareIcon","label":"Pixel Shift Off","description":"OLED care: stop nudging windows","when":"[[ ! -f ${XDG_STATE_HOME:-$HOME/.local/state}/oled-care/shift-off ]]","action":"omarchy-shell oled-care toggleShift"},
"trigger.toggle.bar-autohide-on": {"icon":"\uDB81\uDF1D","label":"Bar Auto-Hide On","description":"OLED care: hide the bar while windows are open","when":"[[ -f ${XDG_STATE_HOME:-$HOME/.local/state}/oled-care/autohide-off ]]","action":"omarchy-shell oled-care toggleAutoHide"},
"trigger.toggle.bar-autohide-off": {"icon":"\uDB81\uDF1D","label":"Bar Auto-Hide Off","description":"OLED care: keep the bar always visible","when":"[[ ! -f ${XDG_STATE_HOME:-$HOME/.local/state}/oled-care/autohide-off ]]","action":"omarchy-shell oled-care toggleAutoHide"},
```

The pixel-shift rows use the same grid icon as the bar button. It comes from a one-glyph colour font in this plugin, which needs installing once (then `omarchy restart shell`):

```bash
install -Dm644 ~/.config/omarchy/plugins/tunabayramoglu.oled-care/fonts/OledCareIcon.ttf ~/.local/share/fonts/OledCareIcon.ttf
fc-cache -f ~/.local/share/fonts
```

The glyph is drawn in the menu's own text colour, so it follows your theme. `tools/make-icon-font.py` rebuilds it (needs `fontTools`).

## For wallpaper plugins

The current offset, in physical pixels, is written as `dx dy` to `$XDG_STATE_HOME/oled-care/shift` at each step (`0 0` when off or when gaps are 0). It uses the focused monitor's scale, rounded to a whole number (1.25 gives 1, 1.5 gives 2). A wallpaper plugin can watch that file and move the wallpaper with the windows. Omarchy's stock wallpaper doesn't move.

## Limits

- Floating and fullscreen windows don't move; only tiled windows sit inside the gaps. Workspace-specific gap rules aren't shifted.
- A Hyprland config reload puts the configured gaps back; the shift picks them up again within a moment.
- The bar is hidden with `omarchy toggle bar`. If you hide the bar yourself the plugin leaves it hidden; it only shows a bar it hid, including after a crash or reboot.
- With several monitors, auto-hide follows the focused monitor's workspace and hides or shows the bar on all of them, as `omarchy toggle bar` does.
- While the bar is hidden, a 1-pixel strip along the bar's edge of each monitor catches the pointer (and its clicks) to reveal it. Edges shared with another monitor get no strip.
- `omarchy restart shell`, and saving any file under a local plugin folder (which reloads plugins), briefly put the gaps and the bar back before the plugin takes over again.
- If Hyprland refuses the gap change, windows stay put and the button's tooltip says so.
- If you set the gaps yourself to values one pixel off the original in the same pattern a shift uses (say `11 10 9 10` from `10 10 10 10`), the plugin takes them for one of its own shifts and puts the original gaps back.
- Needs an Omarchy with Hyprland's Lua config (Hyprland 0.57 or newer).
- Tested on one 2880×1620 OLED panel at scale 2 with the bar on top. The hover reveal follows the bar to any edge and works per monitor, but other setups are less tested; issues welcome.

## Problems

`omarchy-shell oled-care diagnose` prints the plugin's state and its last errors, which also go to the shell's log (`journalctl --user -b | grep oled-care`). Please [open an issue](https://github.com/tunabayramoglu/omarchy-oled-care/issues) with that output, or better, a pull request with the fix. AI agents: see [AGENTS.md](AGENTS.md). `tools/test-cleanup.sh` tests the scripts that change the gaps and the bar, without touching the desktop.

## Uninstall

```bash
omarchy plugin remove tunabayramoglu.oled-care
```

The gaps and the bar go back to normal as the plugin unloads. Its state (the two switch files, the interval, the gaps, the spiral position and the shift offset) stays in `$XDG_STATE_HOME/oled-care/`; delete that folder to start fresh.

## Credit

The shift timing and pattern follow the behaviour of ASUS's OLED care tools, studied from how they behave. No ASUS code or files are included, and this project has no connection to ASUS.

## License

MIT
