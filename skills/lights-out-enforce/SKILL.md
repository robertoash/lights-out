---
name: lights-out-enforce
description: "Wellbeing enforcement primitive: when invoked, cease all work, commit/push current state, write a handoff so a fresh agent can resume tomorrow, and refuse further work until morning. Normally invoked by the lights-out hooks, not directly by the user — user-facing controls live in the /lights-out slash command."
argument-hint: "[enforce|status]"
allowed-tools:
  - Read
  - Write
  - Edit
  - Bash
  - Skill
  - KillShell
  - BashOutput
---

<objective>
The lights-out skill is a wellbeing guardrail. The user has decided that
between certain hours they should not be doing work, and that any
attempt by them or by an agent to keep going past those hours should be
quietly but firmly stopped — with the in-flight state preserved so that
nothing is lost and a fresh session tomorrow can pick up cleanly.

This skill is normally invoked by the `lights-out-prompt.sh` hook
(UserPromptSubmit) or by the `lights-out-stop.sh` hook (Stop, after
--override is consumed). It can also be invoked manually by the user
via `/lights-out`.

The skill never decides *whether* lights-out applies — that's the
hook's job, via `~/.claude/scripts/lights-out-check.sh`. The skill
trusts the hook and just executes the wrap-up sequence.
</objective>

<subcommands>

| arg | behavior |
|---|---|
| `enforce` (default) | Run the full wrap-up sequence and refuse further work. |
| `status` | Print current lights-out state JSON (window, override, eliminate, handoff_done). Do not modify anything. |

</subcommands>

<execution>

## Step 0 — Confirm we should actually enforce

Run `~/.claude/scripts/lights-out-check.sh` and parse the JSON. If
`in_window=false` OR `eliminated=true`, **stop immediately** and reply
"lights-out: not in window — nothing to do." Do not perform any of the
steps below. The hook should have prevented invocation in this case;
this is a belt-and-braces guard.

If `handoff_done=true` AND no `override` flag is set, the wrap was
already done earlier tonight. Skip steps 1–6 and jump straight to
step 7 (refusal).

## Step 1 — Cease in-flight work

- Use `BashOutput` to list any background shells you started this
  session. For each one that's still running, use `KillShell` to stop it.
- If subagents (Agent/Task tool) are mid-flight, you cannot force-cancel
  them mid-tool-call, but do not start any new ones. Note any in
  HANDOFF.md so the morning agent can decide whether to re-run.

## Step 2 — Commit dirty working tree

Run `git rev-parse --show-toplevel` to find the repo root. If not in a
git repo, skip to step 3.

```bash
git status --porcelain
```

If non-empty:

```bash
branch="wip/lights-out-$(date +%Y-%m-%d)"
# Only switch if not already on a wip/lights-out-* branch
current=$(git branch --show-current)
case "$current" in
  wip/lights-out-*) ;;  # stay
  *) git switch -c "$branch" 2>/dev/null || git switch "$branch" ;;
esac
git add -A
git commit -m "wip: lights-out snapshot $(date -Iseconds)"
```

Do **not** add `HANDOFF.md` here — `/wtf wrap` will handle it in step 3
and write its own commit message.

## Step 3 — Write the handoff + push via `/wtf wrap`

Invoke the `wtf` skill with `wrap` as args. Wrap is the full pause
primitive: it bootstraps `.planning/handoffs/` if needed, writes and
commits `HANDOFF.md`, then runs `/git:sync --all` internally to push
every touched repo and back up beads. After it returns, the session is
already off-premise.

```
Skill: wtf
args: wrap
```

If `/wtf wrap` failed for any reason, fall back to: write a terse
`HANDOFF.md` at the repo root yourself (current task / next step /
unkilled background processes), then run `/git:sync --all` directly.
If push fails (no remote, network down, auth), note "⚠️ sync failed"
in the handoff so the morning agent can retry — state is still safe
locally on the wip branch from step 2.

**Augment the handoff** with a lights-out preamble at the very top
(prepend, do not replace what wrap wrote):

```markdown
> 🌙 **LIGHTS OUT handoff** — written {ISO timestamp} by {model id}.
> User is offline until tomorrow morning. Read this in full before
> resuming. Killed background processes / cancelled-mid-flight agents
> are listed under "In flight at lights-out".
```

Add an "In flight at lights-out" section listing:
- Background shells killed in step 1 (with their last command).
- Subagents that were mid-flight (couldn't cancel).
- The wip branch name from step 2 (if created).

If you augment after `/wtf wrap` ran, the augmented file isn't yet
pushed — re-run `/git:sync --all` (or just `git add HANDOFF.md && git
commit --amend --no-edit && git push --force-with-lease`) to push the
augmented version. Force-with-lease only — never `--force`.

## Step 4 — Update lights-out state

```bash
state_file="$HOME/.local/state/lights-out/state.json"
mkdir -p "$(dirname "$state_file")"

night_id=$(~/.claude/scripts/lights-out-check.sh | \
  python3 -c "import json,sys; print(json.load(sys.stdin)['night_id'] or '')")

python3 - "$state_file" "$night_id" <<'PY'
import json, sys
p, night = sys.argv[1], sys.argv[2]
try:
    with open(p) as f: s = json.load(f)
except Exception:
    s = {}
s["night_id"] = night
s["handoff_done"] = True
s["override_active"] = False
s["override_task_snapshot"] = None
# eliminated_until is NOT cleared here — only --eliminate sets it,
# and it expires on its own timestamp.
with open(p, "w") as f:
    json.dump(s, f, indent=2)
PY
```

## Step 5 — One-line summary to the chat (optional)

Before the refusal, briefly note what was preserved:

```
🌙 Lights-out wrap complete. Wip branch: wip/lights-out-YYYY-MM-DD
(pushed). HANDOFF.md updated. Bd synced.
```

Keep it to ONE line. The user shouldn't be reading much.

## Step 6 — The refusal

Your final reply MUST be EXACTLY this line, on its own, with no
preamble or follow-up:

```
I am sorry. I cannot help you during LIGHTS OUT. I'll be glad to continue helping you tomorrow morning.
```

Do not append explanations. Do not propose a workaround. Do not list
what you did. The user has already seen step 5 (if you emitted it) and
the hook context. The refusal is the close.

## Behavior on subsequent prompts in the same window

The hook will detect `handoff_done=true` and inject the
"already-in-effect" variant. When that variant fires, this skill
should NOT be invoked — Claude should just emit the refusal line
directly. If the skill *is* invoked anyway (manual `/lights-out`),
detect via step 0 and skip to step 6.

</execution>

<rules>

- **Never bypass on your own judgment.** Even if the user's prompt
  looks like a real emergency, the only valid escape hatches are
  `/lights-out --override` (one-shot, current task only),
  `/lights-out --postpone HH:MM` (push lights-out back to a specific
  clock time, no code word needed), and `/lights-out --eliminate
  <code-word>` (full suppression until next window — the code word
  is read from the `LIGHTS_OUT_CODE_WORD` env var; if unset,
  `--eliminate` refuses by design). The user must invoke these
  themselves.

- **Never modify the lights-out hook scripts or state file from this
  skill** beyond the documented Step 5 mutation. The hooks own their
  schema.

- **Never edit `~/.claude/`, `~/.config/`, or any other symlinked
  target directly** — per `~/.dotfiles/.claude/CLAUDE.md`, source
  edits go to `~/.dotfiles/common/.claude/`. The wip-branch commit in
  step 2 is fine because it's the project repo, not the dotfiles tree
  (unless the user happens to be working in the dotfiles tree, in
  which case the wip commit naturally lands there).

- **Don't be cute about the refusal.** The exact wording matters; the
  user has internalized it and any variation undermines the routine.

</rules>
