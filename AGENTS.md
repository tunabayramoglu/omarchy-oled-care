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

`diagnose` is missing or fails when the service isn't loaded: `omarchy plugin list | grep oled-care` shows whether it is enabled, and service plugins only load after `omarchy restart shell`.

Also note what the person was doing when it went wrong, the steps to repeat it, and what they expected.

## 2. Keep it private

Before anything leaves the machine, remove user names, home paths (write `~`), host names, email addresses, network names and anything else personal from logs and output. Never attach screenshots of someone's desktop without their consent.

## 3. Ask first

Opening an issue or pull request publishes it. Show the person the title and body and get their OK before you create it.

## 4. Pull request (preferred)

1. Fork and branch: `gh repo fork tunabayramoglu/omarchy-oled-care --clone`, then `git switch -c fix/<short-name>`.
2. Fix it in `Service.qml`, `BarWidget.qml` or the README. Keep the plugin's rules:
   - Every change to the screen goes through the lock (`lockPreamble`).
   - Stopping the plugin must put the gaps and the bar back.
   - Nothing runs while idle.
   - Values reach `bash` only as arguments.
3. Test on the machine:
   ```bash
   omarchy plugin validate .
   cp -r * ~/.config/omarchy/plugins/tunabayramoglu.oled-care/
   omarchy restart shell
   omarchy-shell oled-care diagnose
   ```
   Then repeat the steps that failed. Check that `omarchy plugin disable tunabayramoglu.oled-care` still restores the gaps and shows the bar, and re-enable it afterwards. Disabling takes the button off the bar: put it back with `omarchy bar put` or `omarchy bar move`.
4. Open it: `gh pr create --repo tunabayramoglu/omarchy-oled-care`. Fill in the pull request template with the `diagnose` output and how you tested.

## 5. Issue (when you can't fix it)

```bash
gh issue create --repo tunabayramoglu/omarchy-oled-care --title "<what went wrong>" --body-file report.md
```

Follow `.github/ISSUE_TEMPLATE/bug_report.md`: what happened, steps to reproduce, expected, the `diagnose` JSON, versions, and the relevant log lines.

A local workaround is fine while you wait, but still report the problem so it is fixed upstream. Never edit `/usr/share/omarchy`.
