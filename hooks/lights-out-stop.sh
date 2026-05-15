#!/usr/bin/env bash
# Stop hook for lights-out --override re-arm.
#
# When the user invokes /lights-out --override, lights-out is paused but
# *only until the current task wraps*. This hook decides — on every stop —
# whether the task has truly wrapped (re-arm lights-out) or whether
# Claude is just pausing to ask the user something (let stop pass, keep
# override active).
#
# Re-arm decision (in order — first match wins):
#   1. Magic phrase `<<LIGHTS_OUT_OK>>` in the last assistant message
#      → re-arm. Explicit "I'm done" signal Claude can emit.
#   2. Last assistant message ends with `?` or invoked AskUserQuestion
#      → DON'T re-arm. Claude is waiting on user input to continue.
#   3. Stop count for this override has hit the max (5)
#      → re-arm regardless. Safety net against runaway.
#   4. Otherwise (clean stop, no question)
#      → re-arm. Default-good case.
#
# When re-arming, we:
#   - flip state.override_active=false
#   - clear state.override_stop_count + override_task_snapshot
#   - keep state.handoff_done=false so the lights-out skill runs in full
#   - block the stop and instruct Claude to invoke the lights-out skill
#
# Safe-by-default: any failure exits 0 so Claude can stop normally.

set -uo pipefail

state_file="${LIGHTS_OUT_STATE:-$HOME/.local/state/lights-out/state.json}"
check_script="${LIGHTS_OUT_CHECK_SCRIPT:-$HOME/.claude/scripts/lights-out-check.sh}"
max_stops="${LIGHTS_OUT_OVERRIDE_MAX_STOPS:-5}"

[[ -x "$check_script" ]] || exit 0

status=$("$check_script" 2>/dev/null) || exit 0
in_window=$(echo "$status" | grep -oE '"in_window":(true|false)' | awk -F: '{print $2}')
override=$(echo "$status" | grep -oE '"override":(true|false)' | awk -F: '{print $2}')

# Only act when we're inside a window AND override is currently effective.
if [[ "$in_window" != "true" || "$override" != "true" ]]; then
  exit 0
fi

# --- Read the Stop hook payload from stdin -------------------------------------
# Stop hook stdin is a JSON object with at least transcript_path. We need that
# to inspect the last assistant message.
stdin_payload=$(cat)
transcript_path=$(echo "$stdin_payload" | python3 -c "
import json, sys
try:
    print(json.load(sys.stdin).get('transcript_path', ''))
except Exception:
    pass
" 2>/dev/null)

# --- Inspect the last assistant message ----------------------------------------
# Returns one of: MAGIC | QUESTION | NORMAL | UNKNOWN
classify_last=$(python3 - "$transcript_path" <<'PY' 2>/dev/null
import json, sys, os
p = sys.argv[1] if len(sys.argv) > 1 else ""
if not p or not os.path.exists(p):
    print("UNKNOWN"); sys.exit(0)
try:
    with open(p) as f:
        lines = [ln for ln in f if ln.strip()]
except Exception:
    print("UNKNOWN"); sys.exit(0)

# Walk backwards for the last assistant message.
last_assistant = None
for ln in reversed(lines):
    try:
        ev = json.loads(ln)
    except Exception:
        continue
    # Claude Code transcript JSONL: messages have "type":"assistant" and
    # a "message" field with role/content. Schema may evolve, so be lenient.
    if ev.get("type") == "assistant" or (ev.get("message", {}).get("role") == "assistant"):
        last_assistant = ev
        break

if not last_assistant:
    print("UNKNOWN"); sys.exit(0)

msg = last_assistant.get("message", last_assistant)
content = msg.get("content", "")

# Content can be a string or a list of blocks (text / tool_use).
text_parts = []
tool_uses = []
if isinstance(content, str):
    text_parts.append(content)
elif isinstance(content, list):
    for block in content:
        if not isinstance(block, dict):
            continue
        bt = block.get("type")
        if bt == "text":
            text_parts.append(block.get("text", ""))
        elif bt == "tool_use":
            tool_uses.append(block.get("name", ""))

text = "\n".join(text_parts).strip()

if "<<LIGHTS_OUT_OK>>" in text:
    print("MAGIC"); sys.exit(0)

if "AskUserQuestion" in tool_uses:
    print("QUESTION"); sys.exit(0)

# Strip trailing punctuation like ` )` ` ."` and check for a final `?`.
stripped = text.rstrip(" \t\n\r\"')]}.,;:")
if stripped.endswith("?"):
    print("QUESTION"); sys.exit(0)

print("NORMAL")
PY
)
classify_last="${classify_last:-UNKNOWN}"

# --- Increment per-night stop counter ------------------------------------------
mkdir -p "$(dirname "$state_file")"
stop_count=$(python3 - "$state_file" <<'PY' 2>/dev/null
import json, sys
p = sys.argv[1]
import os
if not os.path.exists(p):
    s = {}
else:
    try:
        with open(p) as f: s = json.load(f)
    except Exception:
        s = {}
n = int(s.get("override_stop_count", 0)) + 1
s["override_stop_count"] = n
with open(p, "w") as f:
    json.dump(s, f, indent=2)
print(n)
PY
)
stop_count=${stop_count:-1}

# --- Decision -----------------------------------------------------------------
rearm=true
reason=""
case "$classify_last" in
  MAGIC)
    rearm=true
    reason="explicit <<LIGHTS_OUT_OK>> signal"
    ;;
  QUESTION)
    if [[ $stop_count -ge $max_stops ]]; then
      rearm=true
      reason="max stops ($max_stops) reached during override; forcing re-arm even though Claude was asking a question"
    else
      rearm=false
      reason="last turn ended with a question / AskUserQuestion — keeping override active so user can reply (stop $stop_count/$max_stops)"
    fi
    ;;
  NORMAL|UNKNOWN|*)
    rearm=true
    reason="clean stop (no question detected)"
    ;;
esac

if ! $rearm; then
  # Don't block, don't mutate override state — let Claude stop normally.
  # Optional: surface a hint in the next prompt context (handled by the
  # UserPromptSubmit hook on the user's reply, which sees override still
  # active and re-injects the override-pass-through banner).
  exit 0
fi

# Re-arm: clear override state and instruct Claude to invoke the skill.
python3 - "$state_file" <<'PY' 2>/dev/null || true
import json, sys
p = sys.argv[1]
try:
    with open(p) as f: s = json.load(f)
except Exception:
    s = {}
s["override_active"] = False
s["override_task_snapshot"] = None
s["override_stop_count"] = 0
s["handoff_done"] = False
with open(p, "w") as f:
    json.dump(s, f, indent=2)
PY

cat <<EOF
{"decision":"block","reason":"🌙 lights-out re-arm: $reason. Override has been consumed. Invoke the lights-out-enforce skill NOW (Skill: lights-out-enforce, args: enforce) to write the handoff and close the session. After the skill completes, your final reply MUST be EXACTLY: I am sorry. I cannot help you during LIGHTS OUT. I'll be glad to continue helping you tomorrow morning."}
EOF
exit 0
