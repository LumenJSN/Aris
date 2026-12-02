#!/bin/sh
# Aris: hands one Codex or Gemini CLI hook event (JSON on stdin) to the notch, like Claude's hooks.
# Usage (from the agent's hook config): agent-hook.sh codex|gemini
# Never blocks the agent and prints nothing (an empty answer means "carry on"). The token is read here from
# ~/.config/aris/claude-hook-token and handed to curl on a here-document, so it never shows up in the process list.
# It speaks only to the hook socket in Aris's own folder (~/.config/aris/hook.sock, held by aris-agent, passed on only
# to the Aris app), never to a TCP port anyone could have taken: the home, ~/.config and ~/.config/aris must be this
# account's with no one else allowed to write in them, and the socket this account's own (security review 2026-11-29,
# finding 4). An older copy read its token from agent-hook-headers, which aris-agent now removes.
agent="$1"
dir="$HOME/.config/aris"
token_file="$dir/claude-hook-token"
sock="$dir/hook.sock"
me=$(/usr/bin/id -u)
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
closed "$HOME" && closed "$HOME/.config" && closed "$dir" || exit 0
[ -S "$sock" ] && [ ! -L "$sock" ] && closed "$sock" private || exit 0
[ -r "$token_file" ] || exit 0
token=$(cat "$token_file")
payload=$(cat)
[ -n "$payload" ] && [ -n "$token" ] || exit 0
printf '%s' "$payload" | curl -s --unix-socket "$sock" -o /dev/null --connect-timeout 0.3 -m 1 \
  -H @/dev/fd/3 -H "Content-Type: application/json" -H "X-Agent: $agent" \
  -H "X-Term-Program: ${TERM_PROGRAM:-}" -H "X-Warp-Focus: ${WARP_FOCUS_URL:-}" \
  -H "X-Iterm-Session: ${ITERM_SESSION_ID:-}" -H "X-Tmux-Pane: ${TMUX_PANE:-}" -H "X-Bundle-Id: ${__CFBundleIdentifier:-}" \
  --data-binary @- http://127.0.0.1:23350/hook >/dev/null 2>&1 3<<HEADERS
X-Aris-Token: $token
HEADERS
exit 0
