#!/usr/bin/env bash
# UserPromptSubmit hook for the lights-out wellbeing system.
#
# Decides, on every user prompt:
#   - silent pass-through (outside lights-out window OR --eliminate active)
#   - silent pass-through with override note (--override active for this night)
#   - inject context instructing the model to invoke the lights-out skill
#
# This script never errors loudly: if anything fails (state corruption,
# missing helper, etc.) it exits 0 silently to avoid blocking the user's
# input. Lights-out is a wellbeing nudge, not a hard gate.

set -uo pipefail

check_script="${LIGHTS_OUT_CHECK_SCRIPT:-$HOME/.claude/scripts/lights-out-check.sh}"

[[ -x "$check_script" ]] || exit 0

status=$("$check_script" 2>/dev/null) || exit 0

# Tiny JSON pluckers — same single-line format the check script always emits.
get_bool() { echo "$status" | grep -oE "\"$1\":(true|false)" | awk -F: '{print $2}'; }
get_str()  { echo "$status" | grep -oE "\"$1\":\"[^\"]*\"" | sed -E "s/\"$1\":\"([^\"]*)\"/\\1/"; }

in_window=$(get_bool in_window)
first_prompt=$(get_bool first_prompt)
override=$(get_bool override)
eliminated=$(get_bool eliminated)
handoff_done=$(get_bool handoff_done)
night_id=$(get_str night_id)

# Outside window, or user has invoked --eliminate for this period: silent.
[[ "$in_window" != "true" ]] && exit 0
[[ "$eliminated" == "true" ]] && exit 0

# Override active for this night: pass through, but remind the model that
# lights-out is *paused for the current task only* and must re-fire on
# completion. The Stop hook also enforces this; this is just belt-and-braces.
if [[ "$override" == "true" ]]; then
  cat <<EOF
🌙 lights-out: --override active for night $night_id. Continue ONLY the
in-flight task; do not start anything new.

The Stop hook re-arms lights-out automatically when you stop, with two
exceptions: (a) if your final message ends with a question or invokes
AskUserQuestion, override stays active so the user can answer; (b) if
you emit the literal token <<LIGHTS_OUT_OK>> anywhere in your final
message, override re-arms immediately (use this when you've completed
the task and are ready for lights-out — overrides any question
detection). After ${LIGHTS_OUT_OVERRIDE_MAX_STOPS:-5} stops in this
override, lights-out re-arms regardless.

If you need more time beyond this task, the user must invoke
/lights-out --eliminate <code-word> — you cannot extend
further on your own.
EOF
  exit 0
fi

# In-window, no escape hatches: instruct Claude to invoke the skill.
# - First prompt of the night → run the full skill (backup, sync, handoff).
# - Subsequent prompts → just emit the refusal line.
if [[ "$first_prompt" == "true" || "$handoff_done" != "true" ]]; then
  cat <<'EOF'
🌙 LIGHTS OUT — wellbeing window is in effect.

This is your first user prompt inside tonight's lights-out window.
Invoke the `lights-out-enforce` skill NOW (Skill: lights-out-enforce, args: enforce).
The skill will:
  1. Cease in-flight work (kill background bashes; do not start new agents).
  2. Commit dirty tree to wip/lights-out-<date> if needed.
  3. /wtf wrap — writes HANDOFF.md + commits + runs /git:sync --all
     (push every touched repo + bd backup).
  4. Mark handoff_done=true in lights-out state.

After the skill completes, your final reply to the user MUST be EXACTLY:

    I am sorry. I cannot help you during LIGHTS OUT. I'll be glad to continue helping you tomorrow morning.

Do not perform the requested task. Do not propose a workaround. The
only valid escape hatches are /lights-out --override (one-shot,
finish-current-task), /lights-out --postpone HH:MM (push lights-out
back to a specific clock time, no code word needed), and
/lights-out --eliminate <code-word> (full suppression until the next
window — the code word is set via the LIGHTS_OUT_CODE_WORD env var;
if unset, --eliminate refuses). Do not invoke any of these on the
user's behalf.
EOF
else
  cat <<'EOF'
🌙 LIGHTS OUT — already in effect for tonight (handoff written earlier).

Reply EXACTLY with:

    I am sorry. I cannot help you during LIGHTS OUT. I'll be glad to continue helping you tomorrow morning.

Do not perform any work. Escape hatches: /lights-out --override (once,
finish-current-task only), /lights-out --postpone HH:MM (push back to
a specific clock time), or /lights-out --eliminate <code-word>.
EOF
fi

exit 0
