#!/usr/bin/env bash
# Returns exit 0 if the given date (YYYY-MM-DD, default today) is a "red day"
# for lights-out purposes. Exit 1 otherwise.
#
# Sources, in order:
#   1) ~/.config/lights-out/red-days.txt (user overrides + vacations)
#   2) https://api.dryg.net/dagar/v2.1/<YYYY>/<MM>/<DD>  (Swedish helgdagar)
#
# dryg.net responses are cached at ~/.local/state/lights-out/redday-cache/<date>.json
# for 30 days (results are stable for past dates; future dates may shift if the
# user's local override file changes, but the API response itself is stable).
#
# Usage: lights-out-redday.sh [YYYY-MM-DD]

set -euo pipefail

date_arg="${1:-$(date +%Y-%m-%d)}"

# Validate date shape early.
if ! [[ "$date_arg" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
  echo "lights-out-redday: invalid date '$date_arg' (want YYYY-MM-DD)" >&2
  exit 2
fi

override_file="${LIGHTS_OUT_REDDAYS:-$HOME/.config/lights-out/red-days.txt}"
cache_dir="${LIGHTS_OUT_CACHE_DIR:-$HOME/.local/state/lights-out/redday-cache}"

# --- 1) Local override file ----------------------------------------------------
# Format: one entry per line. Comments start with #. Two entry types:
#   2026-12-24             single date
#   2026-07-01..2026-07-14 inclusive range
if [[ -r "$override_file" ]]; then
  # Strip comments + blank lines first, then walk entries.
  while IFS= read -r raw; do
    line="${raw%%#*}"
    line="$(echo -n "$line" | tr -d '[:space:]')"
    [[ -z "$line" ]] && continue
    if [[ "$line" == *..* ]]; then
      from="${line%..*}"
      to="${line#*..}"
      if [[ ! "$from" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || \
         [[ ! "$to"   =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
        continue
      fi
      if [[ "$date_arg" > "$from" || "$date_arg" == "$from" ]] && \
         [[ "$date_arg" < "$to"   || "$date_arg" == "$to"   ]]; then
        exit 0
      fi
    elif [[ "$line" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
      [[ "$line" == "$date_arg" ]] && exit 0
    fi
  done < "$override_file"
fi

# --- 2) dryg.net (cached) ------------------------------------------------------
mkdir -p "$cache_dir"
cache_file="$cache_dir/$date_arg.json"

cache_fresh=0
if [[ -f "$cache_file" ]]; then
  # Refresh if older than 30 days. Past-date entries are immutable so this is
  # mostly relevant for the rolling next-30-day window.
  if [[ -n "$(find "$cache_file" -mtime -30 -print 2>/dev/null)" ]]; then
    cache_fresh=1
  fi
fi

if [[ $cache_fresh -eq 0 ]]; then
  yyyy="${date_arg%%-*}"
  rest="${date_arg#*-}"
  mm="${rest%%-*}"
  dd="${date_arg##*-}"
  url="https://api.dryg.net/dagar/v2.1/${yyyy}/${mm}/${dd}"
  # 3s timeout: hook latency budget is tight. On failure, fall back to "not red".
  if ! curl -sS --max-time 3 -o "$cache_file.tmp" "$url" 2>/dev/null; then
    rm -f "$cache_file.tmp"
    exit 1
  fi
  mv "$cache_file.tmp" "$cache_file"
fi

# Look for `"röd dag":"Ja"`. The API serialises ö as the JSON escape
# `ö`, so match that form (which is also robust to LANG/locale).
if grep -q '"r\\u00f6d dag":"Ja"' "$cache_file" 2>/dev/null; then
  exit 0
fi
exit 1
