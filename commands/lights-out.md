---
argument-hint: [--override | --postpone HH:MM | --eliminate <CODE_WORD> | --status | --help]
---
Lights-out wellbeing controls. Args: $ARGUMENTS

The `--eliminate` subcommand requires the code word from the `LIGHTS_OUT_CODE_WORD`
environment variable. If unset, `--eliminate` always refuses — by design, since
the whole point of the bypass is friction.

The lights-out routine is normally enforced automatically by hooks (see `~/.claude/hooks/lights-out-prompt.sh` + `~/.claude/hooks/lights-out-stop.sh`). This command exposes the user-controlled escape hatches.

Parse `$ARGUMENTS` and dispatch:

## `--override` (no other args)

Pause lights-out for the **current task only**. After Claude next attempts to stop, the Stop hook fires lights-out automatically — `--override` is single-use per night.

Action:

1. Read state via `~/.claude/scripts/lights-out-check.sh`. If `in_window=false`, reply "lights-out is not currently active — nothing to override" and stop.
2. If `state.override_active` is already `true` for tonight, reply "override already used tonight — only `/lights-out --eliminate <code-word>` can extend further" and stop.
3. Capture a one-line description of the current in-flight task (read from chat context — what was the user's most recent non-`/lights-out` request?).
4. Write to `~/.local/state/lights-out/state.json`:

   ```bash
   state_file="$HOME/.local/state/lights-out/state.json"
   mkdir -p "$(dirname "$state_file")"
   night_id=$(~/.claude/scripts/lights-out-check.sh | python3 -c "import json,sys; print(json.load(sys.stdin)['night_id'] or '')")
   python3 - "$state_file" "$night_id" "<task description here>" <<'PY'
   import json, sys
   p, night, task = sys.argv[1], sys.argv[2], sys.argv[3]
   try:
       with open(p) as f: s = json.load(f)
   except Exception:
       s = {}
   s["night_id"] = night
   s["override_active"] = True
   s["override_task_snapshot"] = task
   s["handoff_done"] = False
   with open(p, "w") as f:
       json.dump(s, f, indent=2)
   PY
   ```
5. Reply with: "Override accepted for night `<night_id>`. Finish: `<task>`. Lights-out re-arms when you stop. If your final message ends with a question to me, override stays active so I can answer; emit `<<LIGHTS_OUT_OK>>` in your final message when truly done." Then proceed to do that task — and *only* that task.

## `--eliminate <CODE_WORD>` (requires a code word)

Suppress lights-out entirely until the next window starts. For real emergencies only.

Action:

1. Read the expected code word from the `LIGHTS_OUT_CODE_WORD` environment variable. If the env var is unset or empty, reply: "lights-out --eliminate is not configured (LIGHTS_OUT_CODE_WORD env var is unset). Set it in your environment before using this command." and stop. Do NOT proceed.
2. Verify `$ARGUMENTS` contains a code word matching `$LIGHTS_OUT_CODE_WORD` (case-insensitive). If absent or wrong, reply: "lights-out --eliminate requires the code word. If this is a real emergency, retype the command with the word appended." Do NOT hint at what the word is.
3. Compute next-window-start timestamp:

   ```bash
   # Eliminated until the next window opens. Window opens at 22:00 by default,
   # 00:00 if the day starting then is "long" (Fri/Sat/red-day-eve). Easiest
   # approximation: eliminate until tomorrow at 22:00. If the check script
   # reports today's window starts at 00:00, that means we're past it now —
   # so the next window is tomorrow's window (also computed by the script).
   # For simplicity, set eliminated_until = tomorrow 22:00 local; the check
   # script re-evaluates "long night" on its own and won't open a window
   # earlier than that today (only future days).
   eliminated_until=$(date -d 'tomorrow 22:00' -Iseconds)
   ```
4. Write state:

   ```bash
   state_file="$HOME/.local/state/lights-out/state.json"
   mkdir -p "$(dirname "$state_file")"
   python3 - "$state_file" "$eliminated_until" <<'PY'
   import json, sys
   p, until = sys.argv[1], sys.argv[2]
   try:
       with open(p) as f: s = json.load(f)
   except Exception:
       s = {}
   s["eliminated_until"] = until
   s["override_active"] = False
   # Don't touch handoff_done — if a wrap already happened tonight, leave it
   # marked done so we don't re-wrap if the user re-enters the window after
   # eliminated_until expires by some clock weirdness.
   with open(p, "w") as f:
       json.dump(s, f, indent=2)
   PY
   ```
5. Reply: "Lights-out eliminated until `<eliminated_until>`. Use it well." Continue with whatever the user asks next.

## `--postpone HH:MM`

Push back tonight's lights-out to a specific local clock time. No code word required — this is the low-friction "I need a bit more time" bypass.

Semantics:

- If lights-out has **not yet triggered** (we're outside the window): suppress enforcement until HH:MM. The hook will fire normally at that time if you're still working.
- If lights-out is **already in effect**: suppress (eliminate) it until HH:MM.

Both cases collapse to the same operation: set `eliminated_until` to the next occurrence of HH:MM (today if still in the future, otherwise tomorrow at that time).

Action:

1. Parse HH:MM from `$ARGUMENTS`. Validate it matches `^([01]?\d|2[0-3]):[0-5]\d$`. If missing or malformed, reply: "lights-out --postpone requires a HH:MM clock time, e.g. `--postpone 23:30`." and stop.
2. Compute target timestamp — next occurrence of HH:MM in local time:

   ```bash
   target_hhmm="<HH:MM from args>"
   target_today=$(date -d "today $target_hhmm" +%s)
   now=$(date +%s)
   if [[ $target_today -gt $now ]]; then
     postpone_until=$(date -d "today $target_hhmm" -Iseconds)
   else
     postpone_until=$(date -d "tomorrow $target_hhmm" -Iseconds)
   fi
   ```
3. Write state (reuses the `eliminated_until` mechanism — same suppression path):

   ```bash
   state_file="$HOME/.local/state/lights-out/state.json"
   mkdir -p "$(dirname "$state_file")"
   python3 - "$state_file" "$postpone_until" <<'PY'
   import json, sys
   p, until = sys.argv[1], sys.argv[2]
   try:
       with open(p) as f: s = json.load(f)
   except Exception:
       s = {}
   s["eliminated_until"] = until
   s["override_active"] = False
   # handoff_done is left alone — if wrap already ran tonight, leave it marked.
   with open(p, "w") as f:
       json.dump(s, f, indent=2)
   PY
   ```
4. Reply with a single line: "Lights-out postponed until `<postpone_until>`." Continue with whatever the user asks next.

## `--status`

Print current lights-out state. Read-only; mutate nothing.

```bash
~/.claude/scripts/lights-out-check.sh | python3 -m json.tool
test -f ~/.local/state/lights-out/state.json && \
  cat ~/.local/state/lights-out/state.json | python3 -m json.tool
```

Then summarize in one sentence: when the next window opens, whether override or eliminate is currently active.

## `--help`

Print the full command reference. Reply with this table verbatim (or close to it — keep all rows, all flags, all examples):

```
/lights-out — wellbeing routine controls

Subcommand                       What it does
-------------------------------  --------------------------------------------------------------
(no args)                        Print this help.
--help                           Print this help.
--status                         Read-only: show current window state, override/eliminate status,
                                 next window start. Mutates nothing.
--override                       Pause lights-out for the CURRENT TASK ONLY. Single-use per night.
                                 The Stop hook re-arms lights-out as soon as the in-flight task
                                 completes. After that, only --eliminate can extend further.
--eliminate <CODE_WORD>          Suppress lights-out entirely until the next window opens
                                 (~tomorrow 22:00 local). Real emergencies only. Requires the
                                 personal code word — Claude will never reveal it; you must
                                 type it. Case-insensitive.
--postpone HH:MM                 Push lights-out back to a specific local clock time. If the
                                 window hasn't opened yet, it stays suppressed until HH:MM.
                                 If it's already in effect, lights-out is eliminated through
                                 HH:MM. Resolves to today HH:MM if still future, else tomorrow.
                                 No code word needed.

Background:
  Lights-out window: 22:00–05:00 by default; extended to 00:00–05:00 on Fri/Sat nights and
  the night before any Swedish red day (dryg.net) or any date in
  ~/.config/lights-out/red-days.txt.

  Hooks (UserPromptSubmit + Stop) enforce automatically; this command exists for the manual
  escape hatches and inspection.
```

After printing, stop. Don't perform any other action.

## No args / unknown args

Treat as `--help`. Print the help table above.
