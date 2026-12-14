# For AI agents

You are probably helping someone who uses OLED Care on Omarchy (Claude Code, Codex, an `omarchy agent` session or similar). If the plugin misbehaves, a command errors, or you find a bug while working on it, report it upstream so it gets fixed for everyone. **A pull request is preferred**; open an issue when you can't fix it.

Repository: https://github.com/tunabayramoglu/omarchy-oled-care

## 1. Collect the details

```bash
omarchy-shell oled-care diagnose          # the plugin's own state and its last 10 errors, as JSON
omarchy version
hyprctl version | head -1
hyprctl getoption general:gaps_out -j | jq -r .css
journalctl --user -b --since "-30min" | grep -i oled-care
ls "${XDG_STATE_HOME:-$HOME/.local/state}/oled-care"
cat "${XDG_STATE_HOME:-$HOME/.local/state}/oled-care/"{gaps,shift,cleanup-result} 2>/dev/null
```

If `diagnose` fails, the plugin is disabled or its QML failed to load: check `omarchy plugin list | grep oled-care` and the journal.

Also note what the person was doing when it went wrong, the steps to repeat it, and what they expected.

## 2. Keep it private

Before anything leaves the machine, remove user names, home paths (write `~`), host names, email addresses, network names and anything else personal from logs and output. Never attach screenshots of someone's desktop without their consent.

## 3. Ask first

Get the person's OK before you:
- create an issue or pull request (it is public: show them the title and body first);
- change their installed plugin, restart the shell, or disable or enable the plugin (each of these briefly puts the gaps and the bar back, and testing replaces the code they run).

## 4. Pull request (preferred)

1. Fork and branch: `gh repo fork tunabayramoglu/omarchy-oled-care --clone`, then `git switch -c fix/<short-name>`.
2. Fix it in `Service.qml`, `BarWidget.qml` or the README. Keep the plugin's rules:
   - Every change to the screen goes through the lock (`lockPreamble`).
   - Stopping the plugin must put the gaps and the bar back.
   - Nothing runs while idle.
   - Values reach `bash` only as arguments.
3. Test on the machine, with the person's OK (see 3 above). Run the script tests first; they touch nothing:
   ```bash
   omarchy plugin validate .
   tools/test-cleanup.sh
   ```
   Then try the fix in the installed plugin, and put the person's install back afterwards. Saving files into the plugin folder reloads the plugin, but the shell keeps the QML it has already compiled: run `omarchy restart shell` after changing a `.qml` file, and again after putting the install back. `diagnose` shows the version from `manifest.json`, not which code is running.
   - **Installed with `omarchy plugin add`** (the folder is a git checkout). Switch it to your branch and back, so `omarchy plugin update` keeps working:
     ```bash
     P=~/.config/omarchy/plugins/tunabayramoglu.oled-care
     git -C "$P" fetch <your-fork-url> <your-branch> && git -C "$P" switch --detach FETCH_HEAD
     # ...test...
     git -C "$P" switch - && git -C "$P" status --short   # must print nothing
     ```
   - **Not a git checkout.** Back it up beside it (folders starting with `.` are not loaded), copy your version over, and restore the backup afterwards:
     ```bash
     P=~/.config/omarchy/plugins/tunabayramoglu.oled-care
     B=~/.config/omarchy/plugins/.tunabayramoglu.oled-care.bak.$(date +%s)
     cp -a "$P" "$B"
     rsync -a --delete --exclude .git ./ "$P"/
     # ...test...
     rsync -a --delete "$B"/ "$P"/ && rm -rf "$B"
     ```
   While testing, run `omarchy-shell oled-care diagnose` and repeat the steps that failed. Also check that `omarchy plugin disable tunabayramoglu.oled-care` restores the gaps and shows the bar. Disabling takes the button off the bar, so note where it was first (`jq .bar.layout ~/.config/omarchy/shell.json`). Then turn it back on in the same spot, for example `omarchy plugin enable tunabayramoglu.oled-care centerBegin --after omarchy.indicators`. Without a placement, it goes to the right section.
4. Open it: `gh pr create --repo tunabayramoglu/omarchy-oled-care`. Fill in the pull request template with the `diagnose` output and how you tested.

## 5. Issue (when you can't fix it)

```bash
gh issue create --repo tunabayramoglu/omarchy-oled-care --title "<what went wrong>" --body-file report.md
```

Follow `.github/ISSUE_TEMPLATE/bug_report.md`: what happened, steps to reproduce, expected, the `diagnose` JSON, versions, and the relevant log lines.

A local workaround is fine while you wait, but still report the problem so it is fixed upstream. Never edit `/usr/share/omarchy`.
