# `appitool skills`

Installs the appitool agent skill: a short `SKILL.md` (Agent Skills format) that tells coding agents how to use appitool. It points them to `appitool <command> -h` and to these docs (`llms.txt` and the command pages) instead of repeating them, so even small, fast models use the right commands, options, and safety steps.

## Synopsis

```bash
appitool skills install [options]
```

---

## `appitool skills install`

Writes the skill once and makes it visible to every agent:

| Path | Read by |
|:---|:---|
| `.agents/skills/appitool/SKILL.md` | Agents that use the shared `.agents/skills/` folder, such as Codex and Cursor |
| `.claude/skills/appitool` → `../../.agents/skills/appitool` | Claude Code, which reads only `.claude/skills/`. The link is relative, so it keeps working when the project is committed and cloned. |

If something already exists at `.claude/skills/appitool` (a folder, a file, or a symlink pointing elsewhere), it is never replaced, even with `--force`; the command reports it and Claude Code keeps using it. A link that already points to the skill is kept as is.

The skill text is built into the binary, so it always matches the installed appitool version. The same file is published at [`/skills/appitool/SKILL.md`](https://appitool.appibara.com/skills/appitool/SKILL.md) for copying by hand.

### Options

| Option | Default | Description |
|:---|:---|:---|
| `--project-dir <path>` | current directory | Project folder that gets `.agents/` and `.claude/`. |
| `--global` | `false` | Install for your user instead: `~/.agents/skills/appitool/SKILL.md` and `~/.claude/skills/appitool`. Cannot be combined with `--project-dir`. |
| `--force` | `false` | Overwrite an existing `.agents/skills/appitool/SKILL.md` (for example after updating appitool). Without it, the command fails if the file exists. |

### Examples

```bash
# Add the skill to the current project, then commit it
appitool skills install
git add .agents/skills/appitool .claude/skills/appitool

# Install for every project on this machine
appitool skills install --global

# Refresh the skill after updating appitool
appitool skills install --force
```
