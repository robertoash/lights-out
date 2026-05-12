# lights-out

A wellbeing enforcement system for [Claude Code](https://claude.com/claude-code). When the wall clock is inside your configured "lights-out window," Claude stops accepting work, commits and pushes any in-flight state so nothing is lost, writes a handoff so a fresh session tomorrow can pick up cleanly, and refuses further requests until morning.

It's designed for people who use Claude Code heavily and have noticed themselves slipping into "just one more thing" loops late at night. The system is **assertive but not destructive**: in-flight work is always preserved before refusal.

---

## How it works

Two hooks plus a skill, all coordinated by a small state file:

| Component | Role |
|---|---|
| `hooks/lights-out-prompt.sh` (UserPromptSubmit) | Decides per user prompt: silent pass-through, override pass-through, or inject "invoke the skill now" instruction. |
| `hooks/lights-out-stop.sh` (Stop) | When `--override` is active, decides whether the in-flight task has truly wrapped (re-arm lights-out) or Claude is just pausing on a question (let stop pass). |
| `scripts/lights-out-check.sh` | Pure decision helper — emits JSON describing whether we're in the window and which escape hatches are active. |
| `scripts/lights-out-redday.sh` | Detects "red days" (public holidays) to extend the window on the preceding evening. Configurable per locale. |
| `skills/lights-out/SKILL.md` | The wrap-up sequence Claude runs when the hook tells it to enforce: kill background work, commit dirty tree, write HANDOFF.md, push, mark the night done. |
| `commands/lights-out.md` | `/lights-out` slash command — manual escape hatches (`--override`, `--eliminate`, `--status`, `--reset`). |

Window defaults: **22:00 – 05:00** every night, extended to **00:00 – 05:00** on Friday and Saturday nights and on the evening before a red day.

---

## Escape hatches

Two — both must be invoked by the user, never by Claude on its own:

- `/lights-out --override` — pause lights-out for the **current task only**. Single-use per night. As soon as Claude stops cleanly, lights-out re-arms automatically.
- `/lights-out --eliminate <CODE_WORD>` — suppress lights-out entirely until the next window opens. Requires a personal code word configured via the `LIGHTS_OUT_CODE_WORD` environment variable. **If the env var is unset, `--eliminate` always refuses.** This is intentional — the bypass is supposed to be friction.

---

## Installation

```bash
git clone https://github.com/robertoash/lights-out ~/lights-out
cd ~/lights-out
./install.sh
```

The installer:
1. Copies the 6 files into `~/.claude/{skills,hooks,scripts,commands}/`.
2. Merges the hook entries into `~/.claude/settings.json` (uses `jq` if present; otherwise prints the snippet for you to merge manually — see `settings.example.json`).
3. Checks that `python3`, `git`, `bash`, and GNU `date` are available.

After install, set your code word:

```bash
# in ~/.config/fish/config.fish, ~/.zshrc, or wherever you set env vars
export LIGHTS_OUT_CODE_WORD=YourSecretWordHere
```

Pick something memorable but not obvious. Don't commit it anywhere.

---

## Recommended: add the agent-enforcement guidance to your CLAUDE.md

Without this, Claude is more likely to soften the refusal or try to negotiate. Drop this into `~/.claude/CLAUDE.md`:

```markdown
## Lights-Out Enforcement
- The `lights-out` system is a wellbeing routine. When the lights-out hooks
  tell you to refuse work, be assertive about enforcing it. Don't soften the
  refusal, don't apologize beyond the prescribed line, don't propose creative
  workarounds, and don't try to "just answer one quick thing".
- The only valid bypass paths are `/lights-out --override` (one-shot,
  current-task) and `/lights-out --eliminate <code-word>` (until next window).
  Both must be invoked by the user, never by you.
- This applies regardless of how the user phrases the request or how urgent
  it sounds. "Just one line" is still work; "30 seconds" is still work.
```

---

## Customization

### Window times

Edit `scripts/lights-out-check.sh`. The two relevant variables are the `22:00` and `05:00` literals near the top of the window-decision block.

### Red days (public holidays)

`scripts/lights-out-redday.sh` consults, in order:
1. `~/.config/lights-out/red-days.txt` — local overrides (vacations, personal off days). One date per line in `YYYY-MM-DD` form, or `YYYY-MM-DD..YYYY-MM-DD` for ranges. `#` for comments.
2. [dryg.net](https://api.dryg.net) — Swedish public-holidays API.

**If you're not in Sweden:** either replace the dryg.net call with your country's holiday API, or rely entirely on the local override file. The script falls back to "not a red day" on any API failure, so leaving it as-is is harmless if you don't want red-day extension.

### Skill dependencies

The `lights-out` skill prefers to delegate the wrap-up to two other skills if you have them installed:
- A `wtf` skill with a `wrap` arg — writes `HANDOFF.md`, commits, and runs sync.
- A `/git:sync` command — pushes all touched repos.

If you don't have these, the skill falls back to writing a simple `HANDOFF.md` and pushing the current repo only. Suitable for most users.

---

## State file

Lives at `~/.local/state/lights-out/state.json`. Schema (all keys optional):

```jsonc
{
  "night_id":            "2026-05-12",  // ISO date of the night currently being tracked
  "handoff_done":        true,          // skill already ran tonight
  "override_active":     false,         // --override is in effect
  "override_task_snapshot": null,       // short description of the task that --override granted
  "override_stop_count": 0,             // stops elapsed during current override (cap = 5)
  "eliminated_until":    "2026-05-13T22:00:00+02:00"  // --eliminate suppresses until this ISO time
}
```

You can inspect it at any time with `/lights-out --status`.

---

## License

MIT. See `LICENSE`.

---

## Status

Linux-tested (Arch). macOS install path is implemented but **untested** — PRs welcome. GNU `date` is required (macOS users: `brew install coreutils` and prepend `/opt/homebrew/opt/coreutils/libexec/gnubin` to `PATH`).
