# ccmux

A tmux-based multiplexer for Claude Code sessions. Plain bash 3.2+ (macOS's stock bash works), no dependencies beyond tmux.

```
── sessions ─────────┬── api · ~/code/api ──────────────┬── files · ~/code/api ─────
 ◆ ccmux  sessions   │                                  │ src/     main.go
                     │  (claude code for the active     │ go.mod   util.go
▌ 1 api            ✕ │   session)                       │ README
    ⠹ running · 12s  │                                  │
                     │                                  │  (yazi / lazygit /  
  2 web            ✕ │                                  │   delta diff / shell,
    ⚠ needs input    │                                  │   rooted at the session
    Bash             │                                  │   directory)
                     │                                  │
 + new session       │                                  │
 ─────────────────── │                                  │
                                                       │
 ccmux ▸ api                                          ⚠ 1 waiting  ● 1 running
```

- **Left**: sessions with live status (`running`, `needs input`, `done`, `idle`, `exited`).
  Waiting sessions flash and show what they're asking for. Click to switch, click ✕ to close.
  Below them, **history**: your recent Claude Code conversations from any directory. Click one
  (or ⏎) to continue it as a new session in its own directory; click ≡ (or `p`) to read it in a popup.
- **Middle**: the active session's Claude Code.
- **Right**: per-session workspace pane: `files` (yazi, or ranger), `git` (lazygit), `diff` (git diff via
  delta), or `shell`. Click the tabs at the top of the right pane to change it.
- Switching swaps both the middle and right panes, so every session keeps its own claude
  process, scrollback, file browser position, etc.
- Hover highlights sessions, the ✕ and the tabs; terminals with pointer-shape support (kitty,
  Ghostty, iTerm2, foot) also show a hand pointer. tmux never tells a pane the mouse left it, so a
  hover clears on focus change, ~1s after leaving through an edge, or after ~5s idle.
- Focusing the right pane gives it Claude's width (and back when Claude gets focus);
  `CCMUX_FOCUS_RESIZE=0` turns that off.
- Notices: tmux status message + status-bar counter + desktop notification (macOS
  `osascript`, Linux `notify-send`) when a background session needs you or finishes.

## Install

```sh
./install.sh          # installs to ~/.local/bin and ~/.local/lib/ccmux (PREFIX=/usr/local ./install.sh for /usr/local)
./install.sh --deps   # also installs tmux yazi fd fzf ripgrep lazygit git-delta (brew/apt/dnf/pacman)
ccmux doctor          # check what's available
```

Requires `tmux` ≥ 3.2 and `claude`. `yazi` (or `ranger`), `lazygit`, `delta` are optional (fallbacks are used).

## Use

```sh
cd ~/code/api && ccmux              # start (first session = current dir) or re-attach
ccmux new ~/code/web -n web         # add a session (from anywhere, also from inside)
ccmux new . -- --resume             # pass flags to claude after --
ccmux ls | switch 2 | next | kill 2 | side diff | full | stop
ccmux history                       # past conversations, newest first
ccmux resume <id>                   # continue one as a session (= ccmux new <its dir> -r <id>)
```

Keys (after your tmux prefix, default `C-b`):

| key | action | key | action |
|---|---|---|---|
| `j` / `k` | next / prev session | `1`–`9` | jump to session N |
| `n` | new session (prompts for dir) | `X` / `R` | kill / rename session |
| `f` `g` `v` `t` | right pane: files / lazygit / diff / shell | `s` `c` `e` | focus sidebar / claude / right |
| `z` | zoom pane | `d` | detach (`ccmux` re-attaches) |
| `F` | right pane tab in full view (again: back) | | |
| `Tab` / `Shift-Tab` | cycle focus sidebar → claude → right | `h` / `l` | focus left / right |
| `?` | help | | |

Without the prefix: `Alt-j` / `Alt-k` next / previous session, `Alt-h` / `Alt-l` focus left /
right, `Alt-1`–`9` jump to session N, `Alt-n` new session, `Alt-z` full view, `Alt-.` / `Alt-,` next / previous tab in the
right pane (in the shell tab this takes over zsh/bash's Alt-. "insert last argument"). Alt-arrows do the same as `Alt-k/j/h/l`
(`CCMUX_ARROW_KEYS=0` leaves them to Claude, which uses them for its diff list and word jumps). These avoid every Alt key Claude Code
uses. On macOS, make Option send Alt (iTerm2: Profiles → Keys → Option key = Esc+; Terminal.app:
"Use Option as Meta key"; Ghostty: `macos-option-as-alt = true`; kitty: `macos_option_as_alt yes`).
`CCMUX_PREFIX=C-Space` changes the prefix inside ccmux.

The sidebar also takes `j/k/⏎ n x r f g v t 1-9` when focused, and the mouse wheel. `j`/`k` move on
from the sessions into the history, where ⏎ continues a conversation and `p` reads it.

The history comes from the transcripts Claude Code keeps in `~/.claude/projects` (or
`$CLAUDE_CONFIG_DIR/projects`). Conversations already open in ccmux and ones where nothing was asked
are left out. One marked `● background` is a Claude Code background session: opening it runs
`claude attach <id>` in a new ccmux session, so you join the running session instead of starting a copy
(once it has ended, the session's `r` resumes it instead). One marked `● active` may still be running in
another terminal: `claude agents --json` lists it (or, on older Claude Code, a `claude` process names it
with `--resume`/`--session-id`), or it was written to in the last two minutes. Resuming that asks first
(`ccmux resume -f` skips it), since two claude processes on one conversation both write to it. The reader shows prompts, replies and one line per tool call (no tool output), starting
at the end; after you quit it, `c` continues the conversation. `CCMUX_HISTORY` sets how many are listed
(default 40, `0` hides the section). Claude Code deletes transcripts after `cleanupPeriodDays` (30 by default).

The `files` tab runs **yazi** when it is installed, else ranger (`CCMUX_FILES=yazi|ranger` picks one).
In yazi, `s` finds files by name with `fd`, `S` searches their contents with `rg`, and `z` jumps with
`fzf`/`zoxide`. Where `fd` is only installed as `fdfind` (Debian/Ubuntu), ccmux links it as `fd` for yazi. The right pane is narrow, so ccmux gives yazi's preview column more room (`CCMUX_YAZI_RATIO`, default
`1,2,4` for parent folder, file list, preview; empty keeps yazi's own, as does a `[mgr]` section in your
`yazi.toml`).

Files opened from yazi, ranger or lazygit's `e` open in your `$VISUAL`/`$EDITOR` inside a large
tmux popup, so you aren't editing in the narrow right pane. Set `CCMUX_EDIT_POPUP=0` to edit in place.
Yazi and ranger only send `text/*` and a few other types to the editor and pass the rest (`.yml`,
`.toml`, `.ts`, `.env`, `Dockerfile`...) to `xdg-open`/`open`, so inside ccmux they run with a config
dir that puts editor rules for those in front of your own config (`~/.config/yazi/yazi.toml`,
`~/.config/ranger/rifle.conf`). The rest of your config is used as is, and outside ccmux nothing
changes. A `yazi.toml` with its own `[open]` table is used unchanged. `CCMUX_EDIT_RULES=0` turns this off.

**Full view**: `Alt-z` (or `prefix F`, or the ⤢ at the right end of the tab bar) opens the right pane's
tab in a large popup over everything, like the editor. It is the same yazi, lazygit, diff or shell, not a
copy: what you do there is still there afterwards. `Alt-z` again (or `prefix d`) puts it back in the right
pane; so does switching session or tab. With room to spare, yazi switches to its own column ratio there
(`CCMUX_YAZI_FULL_RATIO`, default `2,2,5`) and back when the tab returns: a small yazi plugin that ccmux
adds to its yazi config does that, reached with `ya emit-to` (yazi ≥ 25.5).

When claude exits, its pane offers to **r**esume the same conversation (`--resume <id>`),
start a **n**ew one, open a **s**hell, or close the session (**x**).

## How it works

- ccmux runs its own tmux server (`tmux -L ccmux`), so it doesn't touch your normal tmux. Your
  `~/.tmux.conf` is loaded first (prefix, colours), then ccmux's settings.
- Each session lives in a hidden window holding its claude pane and right pane. The main window
  has the sidebar plus two slots; switching is two `swap-pane` calls per side.
- Status comes from Claude Code hooks that ccmux passes with `claude --settings <file>`, so it
  **does not modify your `~/.claude/settings.json`** and your own hooks still run. The events
  used: `SessionStart`, `UserPromptSubmit`, `Pre/PostToolUse` (`AskUserQuestion` and
  `ExitPlanMode` count as needing input), `Notification` (permission prompts) and `Stop`.
- State lives in `~/.local/state/ccmux/` as plain files.

## Config

`~/.config/ccmux/config` (bash, created by the installer, see `ccmux.conf.example`):
`CCMUX_CLAUDE_CMD`, `CCMUX_SIDEBAR_WIDTH`, `CCMUX_RIGHT_WIDTH`, `CCMUX_DEFAULT_MODE`,
`CCMUX_NOTIFY` (`1`/`0`/`always`), `CCMUX_USER_TMUX_CONF`, `CCMUX_EDIT_POPUP`, `CCMUX_FILES`,
`CCMUX_EDIT_RULES`, `CCMUX_YAZI_RATIO`, `CCMUX_YAZI_FULL_RATIO`, `CCMUX_ALT_KEYS`,
`CCMUX_PREFIX`, `CCMUX_POINTER`, `CCMUX_FOCUS_RESIZE`, `CCMUX_HISTORY`.

## Known limitations

- After you approve a permission prompt the session shows `needs input` until the tool finishes
  (Claude Code has no "permission granted" hook); for most tools that is instant.
- Clicking in the sidebar requires tmux mouse mode, which ccmux turns on. To select text in other
  panes with your terminal's native selection, hold Shift (Option in iTerm2/Terminal.app).
- Running ccmux inside another tmux works (nested) but the prefix then goes to the outer one first.

## Code layout

`bin/ccmux` only finds the modules and dispatches commands. The code is in `lib/ccmux/`:

| module | what it owns |
|---|---|
| `core` | config defaults, paths, logging, the tmux wrapper |
| `state` | the files under the state dir (layout documented at the top of the file), ids, the lock |
| `status` | the session states: how they look, transitions, notifications |
| `hook` | Claude Code hook events → status, and which session an event belongs to |
| `layout` | the main window: server start, slots, sizes, focus |
| `session` | new / switch / kill / rename / ls |
| `modes` | right-pane tabs: the registry and the programs behind them |
| `tmuxconf` | the generated tmux.conf (key table) and hooks file |
| `tui`, `sidebar`, `tabs` | input events and hover, and the two TUIs built on them |
| `history` | past conversations: the scan behind the sidebar's history, `resume`, the reader |
| `panes`, `prompts`, `cli` | the claude wrapper and placeholders, tmux prompts, start / stop / doctor / usage |

To add a right-pane tab, add its name and key to `MODES` / `MODE_KEYS` in `modes.sh` and define
`mode_run_<name>`; the bindings, tab bar and sidebar keys follow. Session keys are the `KEYMAP`
table in `tmuxconf.sh`. `CCMUX_DEBUG=1` logs to `debug.log` in the state dir, including every
tmux command that fails.

## Tests

```sh
test/run            # unit + integration (needs tmux, jq, git)
test/run unit       # unit tests only, no tmux
test/run bash32     # both suites under bash 3.2 in Docker
test/run lint       # shellcheck
```

The unit tests source ccmux and call its functions against a temporary state dir. The integration
tests start a real tmux server on a private socket with `test/fake-claude` (a stand-in that fires
the hooks) and check which pane ends up in which window after new / switch / side / kill, and that
text typed into the prompts is never run. Neither touches a ccmux you have running.
`test/manual.sh` has helpers for trying things by hand in the container.
