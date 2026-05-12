#!/usr/bin/env bash
# Pure-decision helper. Prints a single-line JSON status to stdout describing
# whether lights-out applies right now, what the current "night id" is, and
# whether any --override / --eliminate escape hatch is in effect.
#
# Output JSON keys (always present):
#   in_window      : true|false   — is wall clock inside today's lights-out window?
#   night_id       : "YYYY-MM-DD"|null — date the current/most-recent window started
#   window_start   : "HH:MM"      — when tonight's window begins (22:00 or 00:00)
#   first_prompt   : true|false   — true iff in_window AND state.night_id != night_id
#                                   (i.e. this is the first prompt of this night)
#   override       : true|false   — --override is active for this night
#   eliminated     : true|false   — --eliminate suppresses lights-out right now
#   handoff_done   : true|false   — full skill (backup/sync/HANDOFF) already ran tonight
#
# Window definition:
#   Default:  22:00 → 05:00 next day
#   Extended: 00:00 → 05:00 only — when "tonight is a long night":
#             today is Fri or Sat, OR tomorrow is a red day
#             (Sun-night-before-Mon-holiday gets the extended bedtime).
#
# A "night" is keyed by the date its window *starts*. So 03:00 Saturday
# belongs to night_id=Friday's date.

set -euo pipefail

state_file="${LIGHTS_OUT_STATE:-$HOME/.local/state/lights-out/state.json}"
redday_script="${LIGHTS_OUT_REDDAY_SCRIPT:-$HOME/.claude/scripts/lights-out-redday.sh}"

# Optional override for testing: LIGHTS_OUT_NOW="2026-05-09 23:30" pins the
# clock to that local time. Production use leaves it unset and reads the
# real wall clock.
if [[ -n "${LIGHTS_OUT_NOW:-}" ]]; then
  now_epoch=$(date -d "$LIGHTS_OUT_NOW" +%s)
  date_cmd() { date -d "@$now_epoch" "$@"; }
  date_rel() { date -d "$LIGHTS_OUT_NOW $1" "$2"; }
else
  now_epoch=$(date +%s)
  date_cmd() { date "$@"; }
  date_rel() { date -d "$1" "$2"; }
fi

today=$(date_cmd +%Y-%m-%d)
yesterday=$(date_rel 'yesterday' +%Y-%m-%d)
tomorrow=$(date_rel 'tomorrow' +%Y-%m-%d)
hour=$(date_cmd +%H)
hour=$((10#$hour))   # strip leading zero
minute=$(date_cmd +%M)
minute=$((10#$minute))
dow=$(date_cmd +%u)  # 1=Mon ... 7=Sun

# --- Determine tonight's window-start time -------------------------------------
# "Tonight" = the upcoming or in-progress window for which now is relevant.
# Two cases for window assignment:
#   (a) hour >= 22: we're in the evening half of today's window. Night-id = today.
#   (b) hour <  22: we're either in the morning tail of yesterday's window
#                   (hour < 05 / extended), or fully outside any window.
is_redday() { "$redday_script" "$1" >/dev/null 2>&1; }

# Compute window_start for "today's night" (the night that starts today).
todays_long=false
# Long if: today is Fri (5), today is Sat (6), or tomorrow is a red day
if [[ $dow -eq 5 || $dow -eq 6 ]] || is_redday "$tomorrow"; then
  todays_long=true
fi
todays_window_start="22:00"
$todays_long && todays_window_start="00:00"

# Compute window_start for "yesterday's night" (the night that started yesterday).
ydow=$(date -d "$yesterday" +%u)  # ok: $yesterday is already an absolute date
y_long=false
if [[ $ydow -eq 5 || $ydow -eq 6 ]] || is_redday "$today"; then
  y_long=true
fi
y_window_start="22:00"
$y_long && y_window_start="00:00"

# --- Are we in a window right now? ---------------------------------------------
in_window=false
night_id="null"
window_start="$todays_window_start"

if [[ $hour -ge 22 ]]; then
  # Evening half of today's night, only if today's window starts at 22:00.
  if [[ "$todays_window_start" == "22:00" ]]; then
    in_window=true
    night_id="\"$today\""
  fi
elif [[ $hour -lt 5 ]]; then
  # Morning tail. Belongs to yesterday's night (regardless of whether yesterday
  # was long or short; both end at 05:00 today).
  in_window=true
  night_id="\"$yesterday\""
  window_start="$y_window_start"
fi

# Edge: 00:00–04:59 of today, when today's window is the "long" 00:00 case.
# That hour belongs to yesterday's night per the above (both windows touch),
# which is correct: lights-out runs continuously from yesterday 22:00 →
# today 05:00 on long nights. We don't double-count.

# --- Read state ----------------------------------------------------------------
state_night_id=""
state_handoff_done="false"
state_override="false"
state_eliminated_until=""

if [[ -f "$state_file" ]]; then
  # Lightweight JSON read without jq dependency. Tolerant of missing keys.
  state_night_id=$(grep -oE '"night_id"[[:space:]]*:[[:space:]]*"[^"]*"' "$state_file" | sed -E 's/.*"([^"]*)"$/\1/' || true)
  state_handoff_done=$(grep -oE '"handoff_done"[[:space:]]*:[[:space:]]*(true|false)' "$state_file" | awk -F: '{gsub(/[[:space:]]/,"",$2); print $2}' || echo false)
  state_override=$(grep -oE '"override_active"[[:space:]]*:[[:space:]]*(true|false)' "$state_file" | awk -F: '{gsub(/[[:space:]]/,"",$2); print $2}' || echo false)
  state_eliminated_until=$(grep -oE '"eliminated_until"[[:space:]]*:[[:space:]]*"[^"]*"' "$state_file" | sed -E 's/.*"([^"]*)"$/\1/' || true)
fi
[[ -z "$state_handoff_done" ]] && state_handoff_done=false
[[ -z "$state_override" ]] && state_override=false

# --- Eliminate check -----------------------------------------------------------
eliminated=false
if [[ -n "$state_eliminated_until" ]]; then
  # eliminated_until is an ISO timestamp "YYYY-MM-DDTHH:MM:SS" in local time.
  elim_epoch=$(date -d "$state_eliminated_until" +%s 2>/dev/null || echo 0)
  if [[ $now_epoch -lt $elim_epoch ]]; then
    eliminated=true
  fi
fi

# --- first_prompt --------------------------------------------------------------
first_prompt=false
if $in_window && [[ "$state_night_id" != "${night_id//\"/}" ]]; then
  first_prompt=true
fi

# --- Effective override --------------------------------------------------------
# Override only applies to the *current* night. If state.override_active is true
# but state.night_id doesn't match current night, treat as expired.
override=false
if $in_window && [[ "$state_override" == "true" ]] && \
   [[ "$state_night_id" == "${night_id//\"/}" ]]; then
  override=true
fi

cat <<EOF
{"in_window":$in_window,"night_id":$night_id,"window_start":"$window_start","first_prompt":$first_prompt,"override":$override,"eliminated":$eliminated,"handoff_done":$state_handoff_done}
EOF
