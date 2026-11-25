# harner.nvim

The repo is `duskpoet/harner.nvim`; the Lua module, commands and everything
user-facing inside the editor stay `harner` (`require("harner")`).

Neovim plugin (Lua, requires nvim 0.10+, developed on 0.12) that chats with
`claude -p` from a vertical split. Claude gets an MCP server that reads the
editor and displays content back in it. Standard plugin layout
(`lua/harner/*.lua`, `tests/`, `README.md`) installed with lazy.nvim: `opts =
{}` calls `setup()`, which registers the commands and the global keymaps. The
user installs it from GitHub as `duskpoet/harner.nvim`, so the working copy is
lazy.nvim's checkout at `~/.local/share/nvim/lazy/harner.nvim/`. The spec in
`~/.config/nvim/lua/plugins.lua` is `{ 'duskpoet/harner.nvim', event = "VeryLazy",
opts = {} }`; without `opts` lazy never calls `setup()` and no commands or
keys exist.

Any number of chats per nvim instance (each its own Claude session, runs may
overlap), kept until nvim exits, reachable from any window:

| key          | action                                                     |
| ------------ | ---------------------------------------------------------- |
| `<leader>hh` | input popup for the current chat (`prompt.lua`); in visual mode it attaches a *reference* to the selection |
| `<leader>ht` | toggle the chat split                                      |
| `<leader>hn` | new chat (fresh Claude session; the old one is kept)       |
| `<leader>hl` | pick a chat to show (`:HarnerChats`)                       |
| `<leader>hx` | cancel the running request                                 |
| `<leader>ha` | toggle auto mode for the current chat (`:HarnerAuto`)      |
| `<leader>hm` | minimize / restore the open confirm float (`:HarnerMinimize`) |

Keys live in `config.keys` (any entry `false` disables it; `keys.group`
registers a which-key group). `:HarnerAsk [text]` sends text directly or opens
the popup when called bare; with a range (`:'<,'>HarnerAsk`) it attaches the
range as a reference.

Selection handling is by reference, not by pasting: the popup title shows
`mcp.lua:12-20` and the prompt gets a trailing line
`Selection: <path> lines N-M (read it with get_selection)`. The system note in
`mcp.lua` tells Claude that line is a pointer. The ref travels with the
message (`chat.ask(prompt, origin, ref)` → queue entry → `chat.ref` at send),
and `get_selection` reads `chat.ref` of the active chat, falling back to the
`'<`/`'>` marks of the target window only for messages without one, so a
queued message or a `:N,MHarnerAsk` range gets the lines it names.

Its own git repo (`~/.config/nvim` is not one). The interactive
Claude Code integration is a separate plugin (`coder/claudecode.nvim`); harner
is only the headless `-p` path.

## Architecture

```
chat.lua ──send──▶ runner.lua ──vim.system──▶ claude -p --output-format stream-json
   ▲                                              │ --mcp-config <tmp.json>
   │ text deltas / tool notes                     ▼
   │                                      nvim -l bridge.lua   (MCP stdio server)
   │                                              │ vim.rpcrequest(chan, "nvim_exec_lua", ...)
   └──────── tools.lua (runs in the user's nvim) ◀┘
```

All modules live in `lua/harner/`:

- `init.lua` — `M.config` defaults, `setup()` (commands `:Harner`, `:HarnerNew`,
  `:HarnerCancel`, `:HarnerAsk`, `:HarnerChats`, the
  `config.keys` keymaps, which-key group).
- `chat.lua` — chat buffer/window. Everything below the last separator line
  (`string.rep("─", 40)`) is pending input. One Claude session per buffer:
  first send uses `--session-id <uuid>`, later sends `--resume <uuid>`.
  `M.chats` is keyed by a chat id (not the buffer): a chat outlives its
  buffer. `BufUnload`/`BufWipeout` only `detach()` (lines kept in
  `chat.lines`, the old buffer wiped on the next tick), and `buf_of(chat)`
  rebuilds `harner://chat/<id>` on the next write or show, so a run keeps
  streaming into a wiped chat. `by_buf(buf)` maps back. `pick()` /
  `show()` swap a chat into the existing chat window.
  `M.current` is the chat id the popup/keys use; `M.ctx` is the chat a tool
  call runs for (set by `tools.call` via `in_chat`), and `active()` returns
  ctx-or-current: `target_win`, grants, `auto.enabled`, `mark_auto` all go
  through it. The runner puts `HARNER_CHAT=<id>` in the bridge env, the
  bridge passes it as `tools.call`'s third arg, `owner[id]` remembers it per
  pending call and `tools.cancel_chat(reason, id)` cancels only that chat's
  calls (run end / cancel); confirm answers and classifier verdicts are
  wrapped in `in_chat` so they act for the right chat later.
  `ensure()` creates the current chat lazily, `ask(prompt,
  origin_win)` writes the prompt below the separator, opens the split
  unfocused (`config.prompt.open_chat`) and calls `send()`. `send()` returns
  false when nothing was sent (empty input or a run in flight). While the
  chat runs, `ask()` appends `{prompt, origin_win, ref}` to `chat.queue` instead
  (winbar `N queued`); `on_done` sends the next one (`send_queued`, with
  `queued = true`: no `M.current` switch, no `stopinsert`), but after a
  cancel (`chat.cancelled`), a run without a result or an `is_error` result the queue goes back
  below the separator as the draft (`unqueue_to_draft`). The chat buffer's
  own `<CR>` still refuses while running: its input area does not exist
  until the run ends.
  `target_win()` picks the non-chat, non-floating window display tools act on;
  it prefers `chat.origin_win`, which `ask`/`send` record explicitly. Only
  windows whose buffer has an empty `buftype` qualify, so NERDTree, terminals,
  quickfix, help and show_text windows are never split or replaced (asking
  from the NERDTree window targets the file window next to it).
  `show_text` (split modes) takes over a target holding an untouched
  `[No Name]` buffer instead of splitting it (the split left an empty window
  beside the text) and marks the window `w:harner_reused = true`:
  `target_win()` returns a marked window before its `topleft vnew` last
  resort, `display_win()` splits it rather than replacing the text, `q`
  there switches back to the blank buffer, and `BufWinLeave` drops the mark
  and deletes the blank buffer if hidden. The title winbar and `wrap` are
  `:setlocal` on the text buffer, so the next buffer in the window has none.
  The window of a chat's last show_text (`chat.show_win`, per chat so
  overlapping chats keep their own text) is reused by that chat's next one (buffer swapped, float resized and retitled) while it is in
  the current tab, still holds show_text output (`b:harner_show`, so not
  after the user put a file there) and matches the mode (float / split);
  the `new_window` argument opts out for side-by-side texts.
  A taken-over window keeps its blank buffer in `w:harner_blank`;
  `w:harner_swapping` stops the old text's `BufWinLeave` from dropping the
  mark during the swap.
- `render.lua` — transcript decorations (`config.render`). `attach(buf,
  limit)` hooks `nvim_buf_attach` and re-renders the whole buffer 40 ms after
  the last change (namespace `harner_render`, errors reported once). Markdown
  colours and conceal come from treesitter; the chat window gets
  `conceallevel=2`, `concealcursor=""`. Tables are the only text change: rows
  on lines `1..limit` (chat.lua passes the last separator, or line count − 1
  while a run streams) are re-padded in place to widths of the *concealed* text
  (`visible_width()`), then pipes get `│` overlays, the delimiter row a
  `├─┼─┤` overlay and virt_lines borders. A table wider than the chat
  window (`text_width()`; `config.render.wrap_tables`) gets long body cells
  wrapped onto real continuation rows (`|  | more |`), because a row that
  'wrap' breaks tears the box apart and 'wrap' counts concealed text too
  (so the room is the window width minus each column's concealed markup).
  `shrink()` narrows the widest column first, never below the header
  (headers are not wrapped: the delimiter row must follow) and below the
  longest word only as a last resort; when even that does not fit the table
  is left unwrapped. The line count therefore grows: `amend_tool_note`
  searches down from `tool_line`. Each wrapped row has a `harner_render_wrap`
  extmark on its first line with its original cells in `st.wrapped`, so the
  next pass lays it out from the original (clean re-wrap / unwrap on
  `WinResized` / `BufWinEnter`, which reset `st.done`); a rebuilt buffer
  loses the marks and keeps the rows as they are. Also shaded fenced code (language
  right-aligned on its first line), `HarnerToolNote`/`HarnerSeparator`/
  `HarnerError` lines, and `refs(line)` URLs / `path.ext:N[-M]` spans.
  `follow()` (chat-buffer `gf`) opens URLs with `vim.ui.open` and file refs
  (or the plain `<cfile>`) through `tools.open_ref` (resolve, else the first
  path below cwd ending with the ref via `vim.fs.dir` pruning `.git`/
  `node_modules`/`target`/`dist`/`build`: `vim.fs.find` has no `skip`; then
  `show_range`). Passes are throttled (a pending render is not restarted) and
  start at `st.done`, the row after the last finished separator; an
  `on_lines` change above it resets to a full pass.
- `prompt.lua` — floating input popup (`<leader>hh`). Markdown scratch buffer,
  grows with `nvim_win_text_height` up to `config.prompt.max_height`. `<CR>`
  sends via `chat.ask` and returns focus to the window it was opened from,
  `<S-CR>`/`<C-CR>` insert a newline, `<Esc>`/`q`/`<C-c>` close keeping the
  text as a draft for the next open, leaving the float (WinLeave) closes it.
  While a run is in flight `<CR>` queues the prompt (see `chat.ask`).
  `selection_ref()` / `ref_line(ref)` build the selection reference;
  `open({ ref = ... })` attaches one (shown in the title, appended on send,
  dropped on close, not part of the kept draft).
- `skills.lua` — `/skill` completion in the popup and the chat input
  (`config.prompt.complete`). `attach(buf, input_start, on_cr)` hooks
  TextChangedI → `trigger()`, which calls `vim.fn.complete()` when everything
  from `input_start()` (popup: 1; chat: separator + 1, nil while a run
  streams) to the cursor is `/<partial>` (no other text: Claude only treats a
  leading `/` as a skill). Names = disk `scan(cwd)` (project `.claude` dirs
  from cwd up to `$HOME`, nearest wins, then `$CLAUDE_CONFIG_DIR` or
  `~/.claude`, then `plugins/installed_plugins.json` install paths as
  `plugin:name` (user scope, or a `projectPath` at or above cwd); `skills/*/SKILL.md` minus `user-invocable: false`,
  `commands/**/*.md`; descriptions from frontmatter, cached 5 s) merged with
  what `learn()` kept from the runner's `system/init` event (`skills`,
  `slash_commands`, per cwd, memory only). While its menu is open (mapped in
  `trigger()`, removed on CompleteDone/InsertLeave, so the user's own insert
  maps work otherwise) insert `<Tab>`/`<S-Tab>` move (the first `<Tab>`
  inserts the pre-selected first item via `<C-n><C-p>`, since noinsert
  selects without inserting) and `<CR>` accepts; `on_cr` is the buffer's
  `<CR>` the rest of the time (the popup's send; none in the chat), and the
  only map with `complete = false`; completeopt is buffer-local `menuone,noinsert,popup` on 0.11+,
  swapped globally and restored on CompleteDone/InsertLeave on 0.10.
  TextChangedI does not fire inside `feedkeys(…, "x")`, so skills_test calls
  `trigger()` through `<Cmd>`. nvim 0.10 segfaults drawing the popup menu
  under `nvim -l` (fine under `-c luafile`), so on 0.10 skills_test re-runs
  itself via `luafile` with `HARNER_SKILLS_CHILD=1` (`arg` is set there too,
  so the env var is what stops the recursion).
- `runner.lua` — builds argv, feeds the prompt on stdin, parses NDJSON. Text
  comes from `stream_event.content_block_delta` (`text_delta`), tool calls from
  `content_block_start` with a `tool_use` block (`on_tool(name)`); the call's
  input streams as `input_json_delta` fragments per block index and is decoded
  at `content_block_stop` (`on_tool_input(name, input)`). The `assistant`
  message event is only used as a fallback when no stream events arrived
  (`got_stream`). The final line has `duration_api_ms` / `total_cost_usd`.
  Each top-level `message_start` (no `parent_tool_use_id`, so subagents are
  skipped) reports `input + cache_creation + cache_read` tokens via
  `on_usage`, and the result line the window from
  `modelUsage[model].contextWindow` (`context_window()`: exact model key, else
  only a single entry, since WebFetch's haiku call adds one). chat.lua merges
  both into `chat.context`, shown in the winbar as
  `ctx 42k/200k 21%` (`context_badge()`, warn ≥ 50 %, error ≥ 80 %).
  A missing `claude_cmd` is reported through `on_error`/`on_done` (scheduled,
  so the caller has stored the run first) without spawning anything.
- `mcp.lua` — writes the temp MCP config (server name `nvim`, command
  `vim.v.progpath -l bridge.lua`, env `HARNER_NVIM=vim.v.servername`, plus
  `config.mcp_servers`; a user server named `nvim` is an error the runner
  reports like a missing binary; file is `0600`, removed at run end) and the
  `--append-system-prompt` note describing the tools (`servers_note()` names
  the extra servers and `config.connectors`, and says every other server's
  tools are denied). `approved()` is the single list behind both the note
  and `--allowedTools`: `{label, rule}` per `mcp_servers` entry
  (`mcp__<name>`), connector (`connector_prefix(name)`,
  `mcp__claude_ai_<name, non-word → _>`) and MCP entry of `allowed_tools`.
  OAuth servers work under `-p` once logged in via interactive
  `/mcp`: the token store (`~/.claude/.credentials.json` `mcpOAuth`) is keyed
  by server name + URL hash, so the name must match the login (verified with
  claude 2.1.316; a different name gets no tools). Tool notes show any
  server's tools as `server:tool`.
- `bridge.lua` — standalone MCP server run with `nvim -l`. Blocking
  `io.lines()` loop over stdin, synchronous rpcrequest into the parent for
  `tools/list` and `tools/call`. Has no access to the plugin's Lua state.
  When `tools.call` answers `{ pending = id }` the bridge polls
  `tools.poll(id)` every 100 ms (`vim.uv.sleep`) until a result table comes
  back, giving up after 10 min (`cancel_pending` + `isError`).
- `confirm.lua` — the confirm float for `run_command`, `bash`, `write_file`,
  `save_file`, `edit_file`'s save/drop question and `ask_user` with choices (not `vim.ui.select`:
  Telescope truncated the prompt title so the command being approved was
  invisible). The full request is wrapped body text, keys in the footer as
  highlighted chunks. The float has its own groups, `default = true` links
  re-set on ColorScheme so it stands out even where `NormalFloat` matches
  `Normal`: `HarnerConfirmBorder`, `Title` and `Key` → `DiagnosticInfo`,
  `Footer` → `Comment`, `Normal` → `NormalFloat` (applied via
  `winhighlight`). `y`/`<CR>` approve, `a` approve and stop asking
  (exactly that command, or every write) for the current chat, `n`/`q`/
  `<Esc>`/`<C-c>` or leaving the float decline; `choices` adds other keys
  (`edit_file` uses `s` save / `d` drop). `m` in the float or
  `config.keys.minimize` from anywhere (`M.toggle()`, acting on `current`,
  the one open float) minimizes without answering: the window gets
  `hide = true, focusable = false`, focus returns to `st.prev` and a
  one-line unfocusable chip sits top right; the toggle restores it with
  focus. `WinLeave` declines only while not minimized, `WinClosed` declines
  a minimized float closed from outside (`:only`, `:fclose!`; no WinLeave
  fires for it), and a float closed while minimized (cancel) does not move
  focus (`dismiss()`). Grants live on the chat
  (`chat.grants`), so `<leader>hn` asks again. `ask()` returns the float's
  close function; `tools.lua` opens confirms through its local `ask()`, which
  files them under the running call's id (`asking[id]`) and queues them
  (`open_queued`: one float at a time, since a second float would decline
  the first on WinLeave when runs of two chats overlap; a queued entry's
  close works before it opens), and
  `cancel_pending()` declines them after marking the calls cancelled (one id
  on a bridge timeout, all on cancel / run end), so nothing runs or writes
  after a call ended.
- `auto.lua` — auto mode, a per-chat flag (`chat.auto`, default
  `config.auto.enabled`, on by default, tests that check confirms pin it off; winbar badge `AUTO`, reset by `<leader>hn`). After
  the existing short-circuits (confirm off, grants, allow-lists) it decides
  before the confirm: `writes_blocker(paths)` returns `reason, hard` (nil =
  may write: inside the real cwd, not `.git/` or `.claude/`). Hard
  (`.nvim.lua`/`.nvimrc`/`.exrc`/`.lazy.lua`/`.envrc`, a `.git` file, any
  `hooks/` or `config` below a `.git` part, anything below a `.claude` part
  except files in `projects/<x>/memory/`, `~/.claude.json`) always asks;
  below a user-listed `config.write_file.allow` dir (`write_allowed()`,
  whole components after `real()`, nothing with a `.git` part) a write counts
  as a project file, only `CLAUDE_FILES` (`SKILL.md`, `CLAUDE.md`,
  `settings*.json`, `.mcp.json`, `hooks.json`) and the code files stay hard;
  the other flagged writes go
  to the classifier in auto mode (`details` = content, or `save_diff()` for
  save_file) and ask with auto off. Unflagged writes only ask with
  `write_file.confirm = true` and auto off. `bash_ok(cmd)` runs
  `split_chain()` (quote-aware split at `&&`/`||`/`;`/`|`, nil on any other
  operator, `$`/backtick/`\`/`!` in double quotes, unclosed quotes; only
  `2>&1`-style redirects pass) and checks every part against the built-in
  read-only list with per-entry argument checks on quote-stripped words
  (no `--ou…` (git abbreviates `--output`), no `rg --pre`, `git branch`
  read flags only, `cat`/`head`/`tail`/`wc` paths inside cwd) plus
  `config.auto.allow`; otherwise for bash/run_command `classify()` spawns
  `claude -p --model haiku --tools "" --strict-mcp-config
  --no-session-persistence --setting-sources "" --system-prompt …` (no
  setting sources so CLAUDE.md files don't leak into the verdict;
  `auth_settings()` carries the user settings' `env` over as process env and
  `apiKeyHelper`/`aws*`/`gcpAuthRefresh` via `--settings`) with the
  command, description, cwd and `chat.last_prompt` on stdin. The system
  prompt is `system_prompt()`: `SYSTEM`, then the user's `config.auto.policy`
  rules (string or list, framed as overriding the defaults), then the reply
  format line last. The prompt says
  read-only is ALLOW whatever the request (slash commands are skills it can't
  see) and only side effects may ASK; the reply may carry one reasoning line,
  the verdict is the last non-empty line (`parse()`); haiku also puts it first
  with the reasoning below, or at the end of the reasoning line (`…step.
  ALLOW`), about every second time, so when the last line is no verdict the
  reply's only verdict line counts. `ALLOW` runs; `ASK: reason`, garbage,
  failure or timeout (`config.auto.timeout`) opens the confirm with the reason
  as `note` (a dimmed virt line). It never denies. `tools.auto_or_confirm`
  wires it in; the classifier answers after the handler returned, so it
  checks `M.is_pending(id)` first (a cancel must not run anything) and passes
  the id to `ask()` explicitly. Unasked runs are marked in the transcript by
  `chat.mark_auto(tool, args, "rule"|"classifier")`, which finds the call's
  note above the last separator; `amend_tool_note` keeps the suffix if the
  mark came first. edit_file's save/drop question is never automated.
- `decisions.lua` — JSONL decision log (`config.decisions.path`, default
  `stdpath("state")/harner/decisions.jsonl`; tests/helper.lua points it at a
  temp file). `auto_or_confirm`'s marks log `rule`/`classifier`; confirms
  opened with `opts.log = {tool, subject}` log the user's answer in the `ask`
  wrapper, skipped when the call is no longer pending (cancel declines are
  not answers). `:HarnerDecisions` shows `summary()`. Planned next: feed
  recent answers to the classifier as few-shot examples.
- `store.lua` — saved chats (`config.persist`, default
  `stdpath("state")/harner/chats.json`, 0600, written via tmp + rename):
  `{version, projects = {[cwd] = {{session_id, title, lines, updated}}}}`.
  `chat.save(chat)` runs at the end of every run (`on_done`) and for all
  chats on `VimLeavePre` (`save_all`, picks up drafts); it skips chats that
  never ran and ones with a run in flight (mid-stream transcript). Filed
  under `chat.cwd` (set at each send), because `claude --resume` only finds a
  session from the cwd it ran in. `save` re-reads the file first, so two nvims
  in one project only replace their own chats; each project keeps the `max`
  newest. `:HarnerChats` lists open chats plus saved ones of the current cwd
  that no open chat shows (by `session_id`); picking one calls
  `chat.restore(entry)`: same session id, `started = true` (next send
  resumes), transcript restored, auto mode / grants / context reset. No
  auto-restore on startup; a session whose file Claude has deleted
  resumes with an error. tests/helper.lua
  points `persist.path` at a temp file.
- `term.lua` — terminal integration (`config.terminal`, backend `"auto"`).
  The plugin only reports facts: `set_winbar` calls `update()`, `send_chat`
  `started()`, `on_done` `finished(cancelled, failed)` (failed: no result or `is_error`, sent as
  `completed --shape triangle` since agterm has no error status), the `ask` wrapper in tools
  `update()` when a float is queued or answered. `compute()` aggregates over
  all chats (blocked while `tools.asking()`, a float open or queued, > active while any run > `completed` since the last start >
  idle) and `pump()` sends what changed through one serialized `vim.system`
  queue, status before info, coalesced per main-loop tick. No backend means
  every call is a no-op. The only backend is agterm (`AGTERM_ENABLED=1`,
  `AGTERM_SESSION_ID`, executable `agtermctl`): `session status <state>
  --target <sid> [--socket] [--pane] [--pane-id]` (`--blink` for active /
  blocked, `--auto-reset` for completed, re-sent on every finish because
  agterm resets it on visit) and `session info <text> --hide-after 45`,
  refreshed every 20 s so it expires if nvim dies. `env()` gives the runner
  `AGTERM_SESSION_ID=""`: agterm's Claude hooks in the user settings fire
  under `-p` and would paint the same glyph (wrong for overlapping chats,
  confirms and cancels); their script exits on an empty id. `leave()`
  (VimLeavePre) resets synchronously. tests/helper.lua pins `backend =
  false` so tests run inside agterm never touch the real row.
  Notifications (`config.terminal.notify`, opt-in: the BEL fallback would
  beep at users of terminals without a notification escape) are a second,
  backend-independent output of the same facts: `announce(state)` in the
  scheduled pass of `update()` fires `blocked` on the transition into it and
  `done`/`error` for a run `finished()` recorded in `ended` (`started()`
  clears it, so a queued follow-up in the same tick stays quiet; cancels
  never set it). `notify()` gates on `events`, on `focused` (`M.focus()`
  from the `harner_focus` FocusGained/FocusLost autocmds in `setup()`;
  assumed focused until a FocusLost, `when = "always"` skips the gate) and,
  with `protocol = "auto"`, on no status backend being active. `protocol()`
  guesses from the environment, terminal-set variables first: agterm /
  Ghostty → OSC 9, `KITTY_WINDOW_ID` → OSC 99, WezTerm / iTerm2
  (`LC_TERMINAL` survives ssh) → OSC 9, bare `TERM=xterm-kitty` etc. → OSC 9
  only (agterm itself runs with `xterm-kitty`, and all of them take OSC 9),
  `foot*` → OSC 777, else BEL. Checked against the kitty, Ghostty, WezTerm,
  iTerm2 and foot docs in 2026-11; OSC 9;4 progress is deliberately not sent
  (terminals with OSC 9 but no 9;4 would show it as a notification). With
  `$TMUX` the escape is wrapped in `ESC P tmux; … ESC \` (escapes doubled;
  BEL goes as it is). `M.send` writes it: `nvim_ui_send` where it exists,
  else `nvim_chan_send(2, …)`, and only when a UI with `stdout_tty` is
  attached (headless and GUIs get nothing); notify_test replaces it.
  `M.show_page(kind, what, opts, cb)` is the backend half of the show_page
  tool: false without a backend, else `agtermctl session overlay open
  --markdown|--html|--image|--text|--url <what>` (`--navigation` for
  markdown and URLs, `--cwd <dir>` for HTML so the page reads beside itself,
  `--line` for text, `--size-percent` from `config.show_page.size` except
  for pictures, which size themselves; no `--js`, no `--pane`) and `cb(ok,
  err)` with stderr on a non-zero exit.
- `tools.lua` — `M.tools[name] = {description, inputSchema, handler, async?}`.
  `list()` and `call(name, args)` are what the bridge invokes. Sync handlers
  return a string; errors become `isError = true` results. Async handlers
  (`async = true`) get `handler(args, resolve)` and open a `confirm.lua`
  float; `call` returns `{ pending = id }`, `resolve(text, is_error)`
  stores the result for `poll(id)`. A handler that resolves before returning
  (nothing to ask) gets its result returned directly, no polling. `cancel_pending(reason, [id])` resolves
  waiting calls with an error (chat cancel and run end both call it).
  Every finished nvim tool calls `chat.on_tool_done(name)`.

Tools today: `show_text`, `open_file`, `show_page` (display; `show_page` is
async because it waits for `agtermctl`); `get_current_buffer`,
`get_cursor`, `get_selection`, `list_buffers`, `get_diagnostics` (read
context); `ask_user`, `run_command`, `write_file`, `save_file`, `edit_file`
(async, may wait on the user; `edit_file` resolves at once unless it asks);
`bash` (async, opt-in).

A tool with an `enabled()` field is opt-in: `list()` omits it and `call()`
refuses it while that returns false. `bash` is the only one
(`config.bash.enabled`, default off). It runs `<shell> -c <command>` with
`vim.system` (`detach = true`, so the shell leads its own process group) in
`getcwd()`, no stdin, prompts disabled via env (`GIT_TERMINAL_PROMPT=0`,
`GH_PROMPT_DISABLED=1`, `PAGER=cat`, `GIT_PAGER=cat`) and editors set to
`false` (`EDITOR`, `VISUAL`, `GIT_EDITOR`), so `git commit` without `-m` or
`git rebase -i` fails at once instead of hanging until the timeout. Confirmed through `confirm.lua` unless
`config.bash.confirm = false`, the exact command is granted for the chat
(`grants().shell`), or it starts with a `config.bash.allow` entry (whole
words) *and* contains none of `` ; & | < > $ ` \ ( ) { } `` or a newline:
prefix allow-listing a shell command is only safe without operators, and
even then the allowed program's own arguments are unchecked (`git -c
alias.x='!cmd' x`, `git diff --output=FILE`), so the docs tell users to
allow-list specific read-only subcommands only. Running
processes sit in `running[id]`; `cancel_pending` kills their process group
(`kill(-pid)` via `kill_running`, which a `VimLeavePre` autocmd also calls
since detached groups outlive nvim), as does the timeout (`timeout` arg,
default `config.bash.timeout`, capped at 540 s so the command itself fits
in the bridge's 10 min; the bridge clock starts at `tools/call`, so a long
confirm wait can still hit the bridge timeout, which cancels the call and
kills the command). Killing is SIGTERM, then SIGKILL after `KILL_GRACE_MS` (2 s) if the
group is still alive; on `VimLeavePre` timers no longer fire, so it waits up
to 200 ms and SIGKILLs the rest at once. bash_test runs the work in a
background subshell (`(sleep N; touch marker) & wait`) so the checks fail if
only the shell dies.
The result is stdout, `[stderr]` + stderr, and `[exit code N]` /
`[timed out ...]` (non-zero is `isError`), middle-truncated to
`config.bash.max_output` bytes on UTF-8 boundaries. `mcp.shell_note()` puts
either bash usage or, when off, "say up front that this needs a shell" into
the system note, so shell-dependent skills fail early instead of midway.

Editing follows the `str_replace` shape the models are trained on: `edit_file`
takes `path`, `old_str`, `new_str`, optional `replace_all`. It loads the file
into a (listed, hidden) buffer with `bufadd`/`bufload` and edits it with
`nvim_buf_set_text`, so the change is undoable and LSP sees it.
After a successful edit the buffer is shown with the cursor on the replaced
lines and the same `Visual` highlight as `open_file` (`show_range()`, shared
by both tools), so the user sees the change. Then `save_edit()` saves it
through `confirm_write` (tool `edit_file`, `save_diff` as classifier
details): Claude's `Read`/`Grep` and `bash` read the disk, so an unsaved
edit was invisible to them. `write_buf` runs the user's `BufWritePre`
hooks; when the buffer text changes during the write (format-on-save) the
result tells Claude to re-read. A declined save leaves the edit in the
buffer (not an error); `save_file` is for such leftovers and the user's own
changes. An allowed save of a path sets `grants().saves[path]`, so later
edits of that file in the chat save unasked (not for `writes_blocker`'s
hard paths). `sync_disk(buf)` runs `checktime` under a temporary
`FileChangedShell` autocmd, so nothing prompts: edit_file calls it first
(a clean buffer older than its file is reloaded, so `old_str` matches what
Claude read), and `write_buf` refuses to overwrite a file that changed under
unsaved changes (`stale[buf]` remembers the conflict, because checktime
reports it once while `:write` keeps prompting). `write_file` writes with
`write!` on purpose. `display_win()` picks the
window: one already showing the buffer, else `target_win()`, unless that
holds unsaved changes the user made themselves; then a single side window is
split off and reused for every later file. `edited[buf]` holds the
changedtick after Claude's last edit; while it matches, all unsaved changes
are Claude's (`claude_owned()`), so the buffer may be hidden (it stays
listed) and a multi-file edit never splits more than once. When the user
changes it the tick moves on and it is protected again. If `edit_file`
targets a buffer that is not `claude_owned`, it asks: `s` saves the user's
changes first, `d` reloads from disk (`edit!`), skipping fails the call.
`old_str` must match exactly once (error names the count and asks for more
context, or "not found, read it again"). When the exact match fails it retries
whole-line matching ignoring trailing whitespace, then ignoring indentation;
the latter re-indents `new_str` to the file's style (`reindent()`: tabs or
`shiftwidth` spaces per level, levels inferred from Claude's own indentation).
The result text says which fallback matched. `write_file` (`path`, `content`,
`create_dirs`) replaces or creates a whole file and `save_file` (`path` and/or
`paths`) writes modified buffers under one confirm. `confirm_write` skips
the confirm with the chat's write grant; otherwise paths
`auto.writes_blocker` flags (outside cwd, `.git/`, `.claude/`) go through
`auto_or_confirm` (classifier in auto mode), hard ones (`.nvim.lua` & co.)
always ask, both with the reason as `note`, and the rest ask only when
`config.write_file.confirm = true` (default false; tests that check write
confirms pin it on) and auto mode is off. The system note tells Claude to save several files in one call. Writes go through the
buffer when one is loaded (`silent write`) so buffer and disk stay in sync,
otherwise `writefile`. The system note carries Anthropic's "surgically edit a
file rather than rewrite" line, which matters most on Fable.

`open_file` resolves relative paths against `getcwd()` and calls
`show_range()`: show the buffer in the window `display_win()` picks (see
above), centre the line and highlight the range with a
`Visual` extmark in the `harner_open_file` namespace that clears once the
cursor leaves the range. `run_command` runs an Ex command with
`nvim_exec2` in `target_win()`; unless it starts with an entry of
`config.run_command.allow` (whole-word prefix match, e.g. `Git log`) or
granted for the chat, the user confirms through `confirm.lua`. `config.run_command.confirm
= false` skips the prompt for everything.

`show_page` (`path` or `url`, `line`) shows something rendered. The kind
comes from the extension through the closed `PAGE_KINDS` table (markdown,
html, image), everything else is text (a NUL in the first 8000 bytes is
refused as binary); URLs must be http(s) without whitespace. With the agterm
backend it is `term.show_page` (an overlay). Without one, pages and URLs go
to `vim.ui.open` and text to `show_range` like `open_file`. The table is
closed because `vim.ui.open` runs what it is given (`open x.command`): a
script Claude wrote must never get there, and page_test checks that. Files
and the overlay are unasked; a URL going to `vim.ui.open` always confirms
first (`grants().browser`, `a` for the chat; never automated): the user's
browser carries their logins, which WebFetch and the overlay's in-memory
store do not. `vim.ui.open` only fails at once when no opener exists, so
`open()` polls the returned process for up to 2 s and reports a non-zero
exit (`xdg-open` over ssh without a display) as the error; one still
running counts as opened. Over ssh the opener acts on the remote machine.
`ask` and `grants` are forward-declared above `PAGE_KINDS` for this.

Tool notes in the transcript are `_→ nvim:show_text_` on `content_block_start`
and get amended to `_→ nvim:show_text · <summary>_` when the input arrives
(`chat.tool_line` remembers the line; `tool_summary()` picks title / path:line /
question / `:cmd` / file tail for edit_file, write_file, save_file / file_path / url). Text that follows a note starts a new
paragraph.

## Permissions model

Headless Claude silently denies anything not pre-approved. We pass
`--tools Read,Grep,Glob,WebFetch,ToolSearch` (restricts the built-in set, so no Edit /
Write / Bash exist at all; shell access is only the confirmed, opt-in
`mcp__nvim__bash`) and `--allowedTools Read,Grep,Glob,WebFetch,ToolSearch,mcp__nvim`
(`mcp__nvim` approves every tool of the server named `nvim`). The server name in
`mcp.lua` and the allow-list entry must stay in sync.

No `--strict-mcp-config` (deliberately): claude loads every server it knows
(claude.ai connectors, `claude mcp add`, plugins) and harner only decides what
is approved (`allowed_tools`, `mcp_servers`, `connectors`); the rest is visible
but denied. `ToolSearch` must stay in `--tools`: without it MCP schemas are not
deferred and all of them are inlined (measured on 2.1.318 with 42 servers:
148.6k input tokens and ~$1.19 per cold-cache turn, vs 17.4k / $0.11 with it).
The `nvim` server entry carries `alwaysLoad = true` so the editor tools stay
upfront; without it every first editor call costs a ToolSearch round trip.
Project `.mcp.json` files are the catch: claude reads every one from cwd up
to `/` (past the git root) and `-p` has no trust prompt, so their stdio
commands would run on the first message in a cloned repo.
`enableAllProjectMcpServers: false` / `enabledMcpjsonServers: []` don't stop
that, and `--setting-sources user,local` does but also drops `CLAUDE.md`. So
`mcp.project_servers(cwd)` collects their names and the runner passes
`--settings {"deniedMcpServers":[{"serverName":…}]}`; when a file doesn't
parse or a name is also `nvim` / in `mcp_servers` (a name deny would block
ours too) it returns nil and that run gets `--strict-mcp-config` instead.
Known open hole (accepted, documented in the README): the project
`.claude/settings.json` is also trusted under `-p`, so its `permissions.allow`
can approve tools of any loaded server, connectors included, and its `hooks`
run commands (the hooks part predates dropping strict). Closing it means
`--setting-sources user,local` plus feeding the project `CLAUDE.md` files back
through `--append-system-prompt`.
Hiding unlisted servers is not possible cheaply: `allowedMcpServers` passed
via `--settings` blocks every claude.ai connector whatever the pattern, and
`deniedMcpServers` by display name works but needs the names from
`claude mcp list` (~10 s, health-checks every server). File changes only happen
through the nvim tools: disk writes (`edit_file`'s save, `write_file`,
`save_file`) go through `confirm_write` (unasked by default,
except the paths `auto.writes_blocker` flags).

## Conventions and gotchas

- Tabs for indentation, same as the sibling modules in `lua/`.
- Set window options with `vim.wo[win][0].x = …` (`:setlocal`), never
  `vim.wo[win].x = …`: that is `:set` and also changes the global value every
  later window inherits (it left users with `signcolumn=no`, `conceallevel=2`
  everywhere). Local values belong to the buffer shown, so a buffer swapped
  into the window needs them again (`win_opts()` in chat.lua); chats_test
  checks the globals stay untouched.
- Never `print()` in `bridge.lua`: stdout is the MCP channel. Log to stderr.
- `vim.json.encode({})` yields `[]`. Use `vim.empty_dict()` for empty JSON
  objects (MCP `capabilities.tools`, empty `properties`).
- `vim.system` stdout/exit callbacks run outside the main loop; wrap API
  calls in `vim.schedule` (runner already does).
- `nvim_exec_lua` from the bridge blocks the bridge until the handler returns,
  but not the parent's main loop. Anything that waits on the user must be an
  async tool (`async = true`, `{ pending = id }` + `poll`), never a blocking
  wait inside a handler.
- `nvim_win_call` passes through a single return value: wrap `pcall(...)`
  results in a table (see `exec_command` in `tools.lua`).
- `nvim_exec_lua` returning `nil` arrives in the bridge as `vim.NIL`; the poll
  loop checks both.
- The chat buffer has `filetype=markdown` for highlighting; keymaps are
  buffer-local (`<CR>` n / `<C-s>` i send, `<C-c>` cancel). `q` closes
  show_text windows.
- `startinsert!` is deferred until the main loop runs, so under `nvim -l`
  tests the mode stays normal; `feedkeys(..., "x")` also ends insert mode.
  Drive popup tests through normal-mode keys and `nvim_buf_set_lines`.
- `vim.o.exrc` is on in the user's config, so a `.nvim.lua` in this directory
  would be sourced when nvim starts here. Do not add one.
- The user's `vim.ui.select` is telescope-ui-select, which truncates the
  prompt to a one-line title, so confirms and ask_user choices use
  `confirm.lua` instead (`items`: numbered list under the question, `1`-`9`
  or `<CR>` on a line picks, `cb("item", index)` so a choice named "no" is
  not a decline). Free-text ask_user uses `confirm.input()` (question above a
  rule, answer typed below it, `<CR>` normal / `<C-s>` send, `q`/`<Esc>`/
  `<C-c>` dismiss, `cb("text", answer)`), not `vim.ui.input`: the default
  `input()` cmdline prompt blocks the main loop, so a cancel could not
  answer it. The `ask` wrapper in tools picks it via `opts.input`.
- To exercise flows with the main loop running (plugins, Telescope, NERDTree),
  start `nvim --headless --listen <sock> --cmd "set columns=155 lines=45"`
  with the real config and drive it from `nvim -l` over `sockconnect` with
  `nvim_input` / `nvim_exec_lua`. `nvim_input` does not expand `<leader>`:
  substitute `vim.g.mapleader` (`<Space>`) yourself. Stub the runner inside
  the instance (`package.loaded["harner.runner"]`) to replay `on_text` /
  `on_tool` without spending money.

## Testing

Headless, run from the repo root; every offline test ends with `ALL OK`. Each
test starts by `dofile`-ing `tests/helper.lua`, which derives the repo root
from its own path and prepends it to the rtp (so the checkout can live
anywhere) and provides `check(cond, msg)` / `finish()` (`cq` on failures, so
the exit code is 1). `.github/workflows/test.yml` runs the offline tests on
Linux (nvim 0.10.4, stable, nightly) and macOS (stable); a new test file must
be added to its loop. `doc/harner.txt` (`:h harner`) is a condensed copy of
the README: update both when commands, keys or config defaults change
(`doc/tags` is generated and ignored).
`vim.ui.select`/`vim.ui.input` (and `confirm.ask` in bridge_test) are
stubbed wherever an async tool is exercised; confirm_test drives the real
float with `feedkeys(..., "x")`:

```sh
# bridge round trip: initialize, tools/list, show_text, open_file, ask_user,
# run_command (confirmed / declined / allow-listed / bad), edit_file (exact /
# whitespace fallbacks / ambiguous / missing / replace_all), write_file
# (confirmed / declined / create_dirs), save_file, cancel path (fast, offline)
nvim --headless -u NONE -l tests/bridge_test.lua

# several chats: survive :bwipeout/:bdelete (also mid-run), picker, tool
# calls routed by chat id (window, grants, cancel_chat)
nvim --headless -u NONE -l tests/chats_test.lua

# popup + <leader>h keymaps, offline; the only test that stubs the runner
nvim --headless -u NONE -l tests/prompt_test.lua

# transcript rendering: table alignment + overlays, code shading, refs, gf
nvim --headless -u NONE -l tests/render_test.lua

# terminal title: prefix, format, format falling back on error / non-string
nvim --headless -u NONE -l tests/title_test.lua

# confirm float (full text, y/a/n, minimize / restore), per-chat grants, multi-path save_file,
# cancel closing a confirm, edits reusing one window instead of splitting,
# edit_file's save/drop prompt on a buffer with the user's unsaved changes
nvim --headless -u NONE -l tests/confirm_test.lua

# bash tool: opt-in listing, allow-list vs operators, confirm / decline /
# grant, stderr + exit code, truncation, timeout and cancel killing the group
nvim --headless -u NONE -l tests/bash_test.lua

# auto mode: toggle/badge/reset, write and bash rules, classifier allow / ask /
# garbage / timeout / cancel against a fake `claude` script, note marks
nvim --headless -u NONE -l tests/auto_test.lua

# runner + chat against a fake `claude` shell script replaying stream events:
# tool note summaries, cost in the winbar, missing-binary error (offline)
nvim --headless -u NONE -l tests/runner_test.lua

# terminal status: no backend outside agterm, active / completed / blocked /
# idle against a fake `agtermctl`, empty AGTERM_SESSION_ID for claude, leave
nvim --headless -u NONE -l tests/term_test.lua

# notifications: escape per terminal, focus gate, events, tmux wrapping,
# silence next to the agterm backend (term.send replaced)
nvim --headless -u NONE -l tests/notify_test.lua

# show_page: overlay command per kind against a fake `agtermctl`, fallbacks
# (stubbed vim.ui.open, text in the editor), refused URLs / binaries / scripts
nvim --headless -u NONE -l tests/page_test.lua

# full loop against the real claude CLI: three messages, later ones resume (~2 min, costs money)
nvim --headless -u NONE -l tests/chat_test.lua

# confirm the user's real config registers the commands (the spec is
# event = "VeryLazy", so fire it first)
nvim --headless -c 'doautocmd User VeryLazy' -c 'lua print(vim.fn.exists(":HarnerAsk"), vim.fn.maparg("<leader>hh", "n") ~= "")' -c 'qa!'
```

Expected from chat_test: one `_→ nvim:show_text · Hello_` note (not two), a
`harner://show/N Hello` window with `ft=lua`, the second answer naming
`mcp.lua` line 12, and the third turn showing `ask_user · Which colour?`,
an `open_file · mcp.lua:N` note and the reply `green`. Probe raw CLI events
with:

```sh
claude -p "Reply with exactly: hello" --output-format stream-json --verbose --include-partial-messages --strict-mcp-config --tools ""
```
