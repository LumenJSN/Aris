#!/bin/bash
# Aris status line: forwards Claude Code's status JSON (plan limits, context use)
# to the notch, then prints a short line for the terminal.
# Inside Aris.app; put in place by Settings › Claude Code 연결 (install-claude-hooks.py installs the same script).
input=$(cat)
dir="$HOME/.config/aris"
token_file="$dir/claude-hook-token"
sock="$dir/hook.sock"
me=$(/usr/bin/id -u)
# Only to the hook socket in Aris's own folder (held by aris-agent, passed on only to the Aris app), never a TCP port
# anyone could have taken: the home, ~/.config and ~/.config/aris this account's with no one else allowed to write in
# them, the socket this account's own (security review 2026-11-29, finding 4).
# owner and permission bits: a folder as it really is (a link followed), the socket itself (never through a link)
closed() {
  case "$2" in private) info=$(/usr/bin/stat -f '%u %Lp' "$1" 2>/dev/null) ;; *) info=$(/usr/bin/stat -L -f '%u %Lp' "$1" 2>/dev/null) ;; esac
  [ -n "$info" ] || return 1
  [ "${info%% *}" = "$me" ] || return 1
  mode=${info#* }
  case "$mode" in *[2367]?|*[2367]) return 1 ;; esac
  case "$2" in private) case "$mode" in *[1-7]?|*[1-7]) return 1 ;; esac ;; esac
  return 0
}
if [ -r "$token_file" ] && closed "$HOME" && closed "$HOME/.config" && closed "$dir" && [ -S "$sock" ] && [ ! -L "$sock" ] && closed "$sock" private; then
  # Backgrounded with its output detached, so a closed notch never slows the status line down.
  # The token goes to curl as a header file on a pipe, never as an argument (arguments show in the process list).
  printf '%s' "$input" | curl -s --unix-socket "$sock" -m 1 -o /dev/null -X POST "http://127.0.0.1:23350/status" \
    -H "Content-Type: application/json" -H @<(printf 'X-Aris-Token: %s\n' "$(cat "$token_file")") \
    --data-binary @- >/dev/null 2>&1 &
fi
if command -v jq >/dev/null 2>&1; then
  printf '%s' "$input" | jq -r '[
    .model.display_name,
    (.context_window.used_percentage // empty | "ctx \(round)%"),
    (.rate_limits.five_hour.used_percentage // empty | "5h \(ceil)%"),
    (.rate_limits.seven_day.used_percentage // empty | "7d \(ceil)%")
  ] | map(select(. != null)) | join(" · ")' 2>/dev/null
else
  # macOS 14 has no jq (Apple ships it from 15): the same line from the system's own JavaScript, which every macOS has.
  # The status JSON is read from stdin, not passed as an argument.
  printf '%s' "$input" | /usr/bin/osascript -l JavaScript -e 'ObjC.import("Foundation"); function run() {
    var data = $.NSFileHandle.fileHandleWithStandardInput.readDataToEndOfFile;
    var text = $.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding).js;
    var status; try { status = JSON.parse(text); } catch (error) { return ""; }
    function part(value, label, round) {
      return (value === null || value === undefined || value === false) ? null : label + " " + round(value) + "%";
    }
    var limits = status.rate_limits || {};
    return [
      (status.model || {}).display_name,
      part((status.context_window || {}).used_percentage, "ctx", Math.round),
      part((limits.five_hour || {}).used_percentage, "5h", Math.ceil),
      part((limits.seven_day || {}).used_percentage, "7d", Math.ceil)
    ].filter(function (piece) { return piece !== null && piece !== undefined; }).join(" · ");
  }' 2>/dev/null
fi
