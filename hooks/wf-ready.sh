#!/bin/bash
#
# wf-ready — marks the terminal tab of a session that is waiting for you.
#
# Registered on Stop (Claude finished its turn) and Notification (Claude needs a
# permission or has been idle). It rings the terminal bell on the session's own
# terminal, which bounces or badges the Dock icon if the terminal is set to.
#
# Hooks run without a controlling terminal, so /dev/tty is not there: the device
# is taken from the nearest ancestor process that has one (claude itself).
#
# In Terminal.app it also puts a coloured mark at the start of the tab title,
# blinking while the tab is out of sight.
#
# Settings: "ready" in ~/.claude/workflow/config.json (README → Ready tabs):
#   {"enabled": true, "tab_mark": true, "mark": "🟢", "mark_off": "⚪", "blink_secs": 900}
# Environment variables override it for one shell: WF_READY=off,
# WF_READY_TITLE=off, WF_READY_MARK, WF_READY_MARK_OFF, WF_READY_BLINK_SECS.
#
# Fail-open: it never prints and always exits 0.

cat >/dev/null 2>&1   # drain the hook's JSON input

CFG="${WF_HOME:-$HOME/.claude/workflow}/config.json"
cfg() {   # cfg <key> <default>: "ready".<key> from the global config
  local v=""
  command -v jq >/dev/null 2>&1 && [ -f "$CFG" ] &&
    v="$(jq -r --arg k "$1" '.ready[$k] | if . == null then empty else tostring end' "$CFG" 2>/dev/null)"
  printf '%s' "${v:-$2}"
}
onoff() { [ "$1" = "false" ] || [ "$1" = "off" ] && echo off || echo on; }

[ "${WF_READY:-$(onoff "$(cfg enabled true)")}" = "off" ] && exit 0

pid=$PPID
for _ in 1 2 3 4 5 6; do
  [ -n "$pid" ] && [ "$pid" -gt 1 ] 2>/dev/null || break
  tty="$(ps -o tty= -p "$pid" 2>/dev/null | tr -d ' ')"
  case "$tty" in
    ''|'?'|'??') pid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')" ;;
    *) dev="/dev/$tty"; break ;;
  esac
done
[ -n "${dev:-}" ] && [ -w "$dev" ] || exit 0

printf '\a' > "$dev" 2>/dev/null

# The bell alone leaves no lasting mark in Terminal.app, and Claude Code's own
# idle mark (✳) is hard to tell apart from its spinner. Swap it for a coloured
# one that blinks while the tab is out of sight and stays still once you look
# at it. Claude Code sets the title itself when the turn ends, so this waits a
# moment first. The next prompt starts the spinner, which overwrites the mark:
# the loop sees a title that is not its own and stops.
[ "${WF_READY_TITLE:-$(onoff "$(cfg tab_mark true)")}" = "off" ] && exit 0
[ "$(uname)" = "Darwin" ] && [ "${TERM_PROGRAM:-}" = "Apple_Terminal" ] || exit 0
command -v osascript >/dev/null 2>&1 || exit 0
ON="${WF_READY_MARK:-$(cfg mark 🟢)}"
OFF="${WF_READY_MARK_OFF:-$(cfg mark_off ⚪)}"
BLINK_SECS="${WF_READY_BLINK_SECS:-$(cfg blink_secs 900)}"   # 0 = steady mark, no blinking
case "$BLINK_SECS" in ''|*[!0-9]*) BLINK_SECS=900 ;; esac

# Prints "<seen>|<title>" for the tab on $dev; seen=1 when it is the selected
# tab of the front window and Terminal is the frontmost app.
tab_state() {
  osascript -e "tell application \"Terminal\"
    set fm to frontmost
    repeat with w in windows
      repeat with t in tabs of w
        if tty of t is \"$dev\" then
          set seen to (fm and (index of w is 1) and (selected of t))
          if seen then return \"1|\" & custom title of t
          return \"0|\" & custom title of t
        end if
      end repeat
    end repeat
  end tell" 2>/dev/null
}
set_title() { printf '\033]0;%s\007' "$1" > "$dev" 2>/dev/null; }

# One blinker per tab: a new turn's end replaces the previous one. The pid is
# killed only if it is still a wf-ready process: a blinker that ended long ago
# may have left its pid to something else.
PIDF="${TMPDIR:-/tmp}/wf-ready-${dev##*/}.pid"
old="$(cat "$PIDF" 2>/dev/null)"
case "$old" in
  ''|*[!0-9]*) ;;
  *) ps -o command= -p "$old" 2>/dev/null | grep -q 'wf-ready' && kill "$old" 2>/dev/null ;;
esac

(
  sleep 1
  st="$(tab_state)"; [ -n "$st" ] || exit 0
  # Drop Claude Code's leading status glyph (✳, ◐, ...) before adding ours.
  base="$(printf '%s' "${st#*|}" | LC_ALL=en_US.UTF-8 sed -E 's/^[^[:alnum:]]+ //')"
  t_on="$ON $base"; t_off="$OFF $base"
  set_title "$t_on"
  [ "${st%%|*}" = "1" ] && exit 0          # already in front: steady mark
  lit=1; end=$(( $(date +%s) + BLINK_SECS ))
  while [ "$(date +%s)" -lt "$end" ]; do
    sleep 0.7
    st="$(tab_state)"; [ -n "$st" ] || exit 0
    cur="${st#*|}"
    [ "$cur" = "$t_on" ] || [ "$cur" = "$t_off" ] || exit 0   # Claude took over
    if [ "${st%%|*}" = "1" ]; then set_title "$t_on"; exit 0; fi
    if [ $lit = 1 ]; then set_title "$t_off"; lit=0; else set_title "$t_on"; lit=1; fi
  done
  set_title "$t_on"
) </dev/null >/dev/null 2>&1 &
echo $! > "$PIDF"
exit 0
