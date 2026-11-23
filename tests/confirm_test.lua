local t = dofile(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)) .. "/helper.lua")
local check = t.check
vim.o.columns = 120; vim.o.lines = 40
-- Offline, in-process: the confirm float (full text, keys), per-chat grants
-- from its `a` key, save_file with several paths, cancel closing an open
-- confirm, and edit_file / open_file reusing windows instead of splitting.
require("harner").setup({ auto = { enabled = false }, write_file = { confirm = true } })
local tools = require("harner.tools")
local confirm = require("harner.confirm")
local function keys(s) vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(s, true, false, true), "x", false) end
local function floats()
  return vim.tbl_filter(function(w) return vim.api.nvim_win_get_config(w).relative ~= "" end, vim.api.nvim_list_wins())
end
local function normal_wins()
  return #vim.tbl_filter(function(w) return vim.api.nvim_win_get_config(w).relative == "" end, vim.api.nvim_list_wins())
end
local function text(res) return res and res.content[1].text end
-- an async call: answer its confirm with `key` and return the result
local function call(name, args, key)
  local r = tools.call(name, args)
  if r.pending == nil then return r end
  if key then keys(key) end
  return tools.poll(r.pending)
end

-- 1. the float shows the whole command, wrapped, and its keys
local long = "Git log --oneline --decorate --graph --all --since='2 weeks ago' -- lua/harner/tools.lua lua/harner/confirm.lua lua/harner/chat.lua"
local got
confirm.ask({ title = "harner: Claude wants to run", body = { ":" .. long }, filetype = "vim", yes = "run", always = "always" }, function(c) got = c end)
local fw = floats()[1]
check(fw ~= nil and vim.api.nvim_get_current_win() == fw, "confirm float opened and has focus")
local fbuf = vim.api.nvim_win_get_buf(fw)
check(vim.api.nvim_buf_get_lines(fbuf, 0, -1, false)[1] == ":" .. long, "float body holds the full command")
local cfg = vim.api.nvim_win_get_config(fw)
check(vim.wo[fw].wrap and vim.api.nvim_win_get_height(fw) >= 2 and cfg.width <= vim.o.columns - 8, "long command wraps inside the screen (height " .. vim.api.nvim_win_get_height(fw) .. ")")
local footer = table.concat(vim.tbl_map(function(c) return c[1] end, cfg.footer or {}))
check(footer:find("y run", 1, true) and footer:find("a always", 1, true) and footer:find("n skip", 1, true), "footer lists the keys: " .. footer)
keys("a")
check(got == "always" and #floats() == 0, "a answers always and closes the float")
confirm.ask({ title = "x", body = { "y" }, yes = "ok" }, function(c) got = c end)
keys("<Esc>")
check(got == "no" and #floats() == 0, "<Esc> declines")
confirm.ask({ title = "x", body = { "y" }, yes = "ok" }, function(c) got = c end)
keys("<CR>")
check(got == "yes", "<CR> approves")

-- minimize: `m` hides the float without answering and leaves a chip; the
-- toggle brings it back, still answerable
got = nil
local base = vim.api.nvim_get_current_win()
local close_min = confirm.ask({ title = "run this?", body = { "y" }, yes = "ok" }, function(c) got = c end)
fw = vim.api.nvim_get_current_win()
check(table.concat(vim.tbl_map(function(c) return c[1] end, vim.api.nvim_win_get_config(fw).footer)):find("m minimize", 1, true), "footer offers m minimize")
keys("m")
vim.wait(50)
check(got == nil and vim.api.nvim_win_is_valid(fw) and vim.api.nvim_win_get_config(fw).hide == true, "m hides the float without answering")
check(vim.api.nvim_get_current_win() == base, "focus is back in the window it came from")
local chips = vim.tbl_filter(function(w) return w ~= fw end, floats())
local chip_text = chips[1] and vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(chips[1]), 0, -1, false)[1] or ""
check(#chips == 1 and chip_text:find("run this?", 1, true) and chip_text:find("<leader>hm restore", 1, true), "chip names the question and the key: " .. chip_text)
check(vim.fn.maparg("<leader>hm", "n") ~= "" and vim.fn.exists(":HarnerMinimize") == 2, "global key and command registered")
vim.cmd("HarnerMinimize")
check(vim.api.nvim_get_current_win() == fw and vim.api.nvim_win_get_config(fw).hide ~= true and #floats() == 1, "toggle restores the float with focus, chip gone")
keys("<CR>")
check(got == "yes" and #floats() == 0, "restored float still answers")
-- answered from elsewhere (cancel) while minimized: chip goes, focus stays put
got = nil
close_min = confirm.ask({ title = "x", body = { "y" }, yes = "ok" }, function(c) got = c end)
check(confirm.toggle() == true, "toggle minimizes from anywhere")
vim.wait(50)
vim.cmd("new")
local elsewhere = vim.api.nvim_get_current_win()
close_min("no")
check(got == "no" and #floats() == 0 and vim.api.nvim_get_current_win() == elsewhere, "closing a minimized float removes the chip and keeps focus")
vim.cmd("close")
check(confirm.toggle() == false, "nothing to toggle once answered")
-- a minimized float closed from outside (:only) declines instead of hanging
got = nil
vim.cmd("new")
confirm.ask({ title = "x", body = { "y" }, yes = "ok" }, function(c) got = c end)
confirm.toggle()
vim.wait(50)
vim.cmd("only")
vim.wait(50)
check(got == "no" and #floats() == 0 and confirm.toggle() == false, ":only on a minimized float declines it")
base = vim.api.nvim_get_current_win()
-- leaving a restored float still declines
got = nil
confirm.ask({ title = "x", body = { "y" }, yes = "ok" }, function(c) got = c end)
confirm.toggle(); confirm.toggle()
vim.api.nvim_set_current_win(base)
vim.wait(50)
check(got == "no" and #floats() == 0, "leaving the float (not minimized) declines")

-- ask_user with choices: the whole question in the float, numbered answers
local q = "Should the cache key include the resolved path or the path as the user typed it? The resolved one survives symlinks but costs a stat per lookup."
local r = tools.call("ask_user", { question = q, choices = { "resolved", "as typed", "no" } })
fw = floats()[1]
local flines = fw and vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(fw), 0, -1, false) or {}
check(flines[1] == q and flines[3] == "1. resolved" and flines[5] == "3. no", "ask_user float shows the full question and numbered choices")
keys("2")
check(text(tools.poll(r.pending)) == "as typed" and #floats() == 0, "digit picks the choice")
r = tools.call("ask_user", { question = q, choices = { "resolved", "as typed", "no" } })
keys("jj<CR>")
check(text(tools.poll(r.pending)) == "no", "<CR> picks the choice under the cursor (even one named 'no')")
r = tools.call("ask_user", { question = q, choices = { "a", "b" } })
keys("q")
local res_q = tools.poll(r.pending)
check(res_q.isError and text(res_q):find("dismissed", 1, true), "q dismisses the question")

-- ask_user without choices: free-text float, answer typed below the rule
r = tools.call("ask_user", { question = "Which branch?\nThe default is main." })
fw = floats()[1]
check(fw ~= nil and vim.api.nvim_get_current_win() == fw, "free-text float opened and has focus")
local ibuf = fw and vim.api.nvim_win_get_buf(fw)
flines = ibuf and vim.api.nvim_buf_get_lines(ibuf, 0, -1, false) or {}
check(flines[1] == "Which branch?" and flines[2] == "The default is main." and #flines == 4, "question above the rule: " .. vim.inspect(flines))
check(vim.api.nvim_win_get_cursor(fw)[1] == 4, "cursor on the answer line")
vim.api.nvim_buf_set_lines(ibuf, 3, 4, false, { "feature/x", "  (rebased)" })
keys("<CR>")
check(text(tools.poll(r.pending)) == "feature/x\n  (rebased)" and #floats() == 0, "<CR> sends the typed lines")
r = tools.call("ask_user", { question = "Anything?" })
keys("q")
res_q = tools.poll(r.pending)
check(res_q.isError and text(res_q):find("dismissed", 1, true), "q dismisses the free-text question")

-- 2. run_command: `a` grants exactly that command for the chat
local r = call("run_command", { cmd = "echo 'granted'" }, "a")
check(text(r) == "granted" and not r.isError, "run_command approved with a: " .. tostring(text(r)))
r = tools.call("run_command", { cmd = "echo 'granted'" })
check(r.pending == nil and #floats() == 0 and text(r) == "granted", "same command runs without asking, result returned directly")
r = tools.call("run_command", { cmd = "echo 'other'" })
check(#floats() == 1, "a different command still asks")
keys("n")
check(tools.poll(r.pending).isError, "declined with n")

-- 3. writes: save_file with several paths confirms once; `a` stops later write prompts
local tmp = vim.fn.tempname() .. "-harner-confirm"
vim.fn.mkdir(tmp, "p")
local files = {}
for i, n in ipairs({ "a.lua", "b.lua", "c.lua", "u.lua" }) do
  files[i] = tmp .. "/" .. n
  vim.fn.writefile({ "local v = " .. i }, files[i])
end
-- the user's own file, with unsaved changes of their own
vim.cmd("edit " .. vim.fn.fnameescape(files[4]))
local user_win, user_buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_lines(user_buf, 0, -1, false, { "-- mine" })
check(normal_wins() == 1, "start with one window")
-- the temp dir is outside cwd, so each edit asks to save it; decline, leaving
-- the edits unsaved for the multi-file save_file below
local function edit(i)
  local res = tools.call("edit_file", { path = files[i], old_str = "local v = " .. i, new_str = "local v = " .. i * 10 })
  if res.pending then
    keys("n")
    res = tools.poll(res.pending)
  end
  return res
end
local e1 = edit(1)
check(not e1.isError and text(e1):find("declined saving", 1, true) and vim.fn.readfile(files[1])[1] == "local v = 1", "edit a.lua, save declined, disk unchanged: " .. text(e1))
check(vim.bo[vim.fn.bufnr(files[1])].modified, "declined save leaves the buffer modified")
local side = vim.api.nvim_get_current_win()
check(normal_wins() == 2 and side ~= user_win and vim.api.nvim_win_get_buf(user_win) == user_buf, "first edit split once, the user's modified buffer stays visible")
check(not edit(2).isError and not edit(3).isError, "edit b.lua and c.lua")
check(normal_wins() == 2 and vim.api.nvim_get_current_win() == side, "later edits reuse the side window (no new splits)")
check(text(tools.call("open_file", { path = files[1], line = 1 })):find("Opened", 1, true) and normal_wins() == 2, "open_file reuses it too")
check(vim.api.nvim_win_get_buf(user_win) == user_buf, "user's window untouched")

local before = #floats()
r = tools.call("save_file", { paths = { files[1], files[2], files[3] } })
local sw = floats()[1]
check(r.pending and #floats() == before + 1, "one confirm for three files")
local body = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(sw), 0, -1, false)
check(#body == 3 and body[1]:find("a.lua$") and body[3]:find("c.lua$"), "confirm lists every file: " .. table.concat(body, " | "))
check(vim.api.nvim_win_get_config(sw).title[1][1]:find("save 3 files", 1, true), "title counts the files")
keys("a")
local res = tools.poll(r.pending)
check(not res.isError and select(2, text(res):gsub("Saved", "")) == 3, "all three saved: " .. text(res))
check(vim.fn.readfile(files[2])[1] == "local v = 20", "b.lua on disk")
r = tools.call("write_file", { path = tmp .. "/new.txt", content = "x\n" })
check(#floats() == 0 and r.pending == nil and not r.isError, "write after `a` does not ask")
res = tools.call("save_file", { paths = { files[1], tmp .. "/nope.lua" } })
check(res.isError and text(res):find("no unsaved changes", 1, true) and text(res):find("not open", 1, true), "per-file notes for clean / unopened files: " .. text(res))

-- 4. a new chat asks again; cancel closes an open confirm and nothing runs
tools.reset_grants()
r = tools.call("write_file", { path = tmp .. "/late.txt", content = "x\n" })
check(#floats() == 1, "after reset, writes ask again")
tools.cancel_pending("cancelled by the user")
check(#floats() == 0, "cancel closed the confirm")
check(text(tools.poll(r.pending)) == "cancelled by the user" and vim.uv.fs_stat(tmp .. "/late.txt") == nil, "cancelled write did not happen")
-- the bridge timing out one call (cancel by id) closes its confirm too
r = tools.call("write_file", { path = tmp .. "/timeout.txt", content = "x\n" })
check(#floats() == 1, "write asks")
tools.cancel_pending("timed out waiting for the user", r.pending)
check(#floats() == 0 and vim.uv.fs_stat(tmp .. "/timeout.txt") == nil, "timeout closed the write confirm, nothing written")
check(text(tools.poll(r.pending)) == "timed out waiting for the user", "the call reports the timeout")

-- 5. without unsaved work of the user's, edits replace the target window
vim.cmd("silent only")
vim.cmd("edit " .. vim.fn.fnameescape(tmp .. "/new.txt"))
for i = 1, 3 do vim.fn.writefile({ "local v = " .. i }, files[i]); vim.cmd("silent! checktime") end
for i = 1, 3 do
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(b) == files[i] then vim.cmd("bwipeout! " .. b) end
  end
end
check(not edit(1).isError and not edit(2).isError, "edits with a clean target")
check(normal_wins() == 1, "no split when nothing of the user's is unsaved")
-- realpath: on macOS the temp dir is behind the /var symlink
check(vim.uv.fs_realpath(vim.api.nvim_buf_get_name(vim.api.nvim_get_current_buf())) == vim.uv.fs_realpath(files[2]), "last edited file shown")
local a = vim.fn.bufnr(files[1])
check(a > 0 and vim.bo[a].modified and vim.bo[a].buflisted, "earlier edited buffer is hidden, still listed and modified")

-- 6. edit_file on a file with the user's own unsaved changes asks: save / drop / skip
local x = tmp .. "/x.lua"
vim.fn.writefile({ "local a = 1", "local b = 2" }, x)
vim.cmd("silent only")
vim.cmd("edit " .. vim.fn.fnameescape(x))
local xbuf = vim.api.nvim_get_current_buf()
local function mine(l) vim.api.nvim_buf_set_lines(xbuf, 0, 1, false, { l }) end
local function edit_x() return tools.call("edit_file", { path = x, old_str = "local b = 2", new_str = "local b = 3" }) end
mine("local a = 10")
r = edit_x()
check(r.pending and #floats() == 1, "edit of a file with the user's changes asks first")
footer = table.concat(vim.tbl_map(function(c) return c[1] end, vim.api.nvim_win_get_config(floats()[1]).footer))
check(footer:find("s save mine", 1, true) and footer:find("d drop mine", 1, true) and footer:find("n skip", 1, true), "footer offers save / drop / skip: " .. footer)
keys("n")
res = tools.poll(r.pending)
check(res.isError and text(res):find("not edited", 1, true), "skip fails the call: " .. text(res))
check(vim.api.nvim_buf_get_lines(xbuf, 0, -1, false)[2] == "local b = 2", "skipped: buffer untouched")
r = edit_x()
keys("s")
-- then the edit's own save confirm (outside cwd): decline, keeping it unsaved
check(#floats() == 1, "after s, the edit's save asks")
keys("n")
res = tools.poll(r.pending)
check(not res.isError and text(res):find("Saved the user's changes first", 1, true), "save then edit: " .. text(res))
check(vim.deep_equal(vim.fn.readfile(x), { "local a = 10", "local b = 2" }), "the user's change is on disk")
check(vim.deep_equal(vim.api.nvim_buf_get_lines(xbuf, 0, -1, false), { "local a = 10", "local b = 3" }) and vim.bo[xbuf].modified, "Claude's edit applied unsaved on top")
r = tools.call("edit_file", { path = x, old_str = "local b = 3", new_str = "local b = 4" })
footer = #floats() == 1 and table.concat(vim.tbl_map(function(c) return c[1] end, vim.api.nvim_win_get_config(floats()[1]).footer)) or ""
check(r.pending and not footer:find("drop mine", 1, true), "a further edit of Claude's own unsaved change only asks to save")
keys("n")
check(not tools.poll(r.pending).isError, "edit applied, save declined")
mine("local a = 99")
r = edit_x()
check(r.pending and #floats() == 1, "the user changing it again makes the next edit ask")
keys("d")
keys("n") -- the edit's save confirm
res = tools.poll(r.pending)
check(not res.isError and text(res):find("Dropped the user's unsaved changes", 1, true), "drop then edit: " .. text(res))
check(vim.deep_equal(vim.api.nvim_buf_get_lines(xbuf, 0, -1, false), { "local a = 10", "local b = 3" }), "the user's change is gone, Claude's edit applied to the file on disk")

-- 7. a buffer Claude edited is protected again once the user changes it
vim.cmd("silent write")
vim.fn.writefile({ "local v = 1" }, files[1])
for _, b in ipairs(vim.api.nvim_list_bufs()) do
  if vim.api.nvim_buf_get_name(b) == files[1] then vim.cmd("bwipeout! " .. b) end
end
vim.cmd("silent only")
check(not edit(1).isError and normal_wins() == 1, "Claude edits a.lua in place")
local mine_buf = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_lines(mine_buf, 0, 0, false, { "-- user note" })
check(not edit(2).isError and normal_wins() == 2, "after the user changed a.lua, the next file gets a split")
check(vim.fn.bufwinnr(mine_buf) > 0, "a.lua with the user's change stays visible")

-- 7b. an approved save runs the save hooks; one that changes the text
-- (format-on-save) is reported
local fmt = tmp .. "/fmt.lua"
vim.fn.writefile({ "local f = 1" }, fmt)
local au = vim.api.nvim_create_autocmd("BufWritePre", {
  pattern = "*fmt.lua",
  callback = function(ev) vim.api.nvim_buf_set_lines(ev.buf, -1, -1, false, { "-- formatted" }) end,
})
r = tools.call("edit_file", { path = fmt, old_str = "local f = 1", new_str = "local f = 2" })
check(r.pending and #floats() == 1, "the edit's save asks (outside cwd)")
keys("y")
r = tools.poll(r.pending)
vim.api.nvim_del_autocmd(au)
check(not r.isError and text(r):find("formatter", 1, true), "saved, hook change reported: " .. text(r))
check(vim.deep_equal(vim.fn.readfile(fmt), { "local f = 2", "-- formatted" }), "edit and hook change on disk")
tools.reset_grants()

-- 7c. the file changed on disk behind a loaded buffer (bash, git): a clean
-- buffer is reloaded before matching, a modified one is not overwritten, and
-- neither prompts (a plain :write would ask y/n and hang here)
local autoread = vim.o.autoread
vim.o.autoread = false
local function touch_ahead(p, lines)
  vim.fn.writefile(lines, p)
  local t = os.time() + 5
  vim.uv.fs_utime(p, t, t)
end
touch_ahead(fmt, { "local f = 3" })
r = tools.call("edit_file", { path = fmt, old_str = "local f = 3", new_str = "local f = 4" })
check(r.pending and #floats() == 1, "stale clean buffer reloaded, the edit matched the file on disk")
keys("y")
r = tools.poll(r.pending)
check(not r.isError and vim.deep_equal(vim.fn.readfile(fmt), { "local f = 4" }), "and was saved: " .. text(r))
r = tools.call("edit_file", { path = fmt, old_str = "local f = 4", new_str = "local f = 4.5" })
check(r.pending == nil and #floats() == 0 and vim.deep_equal(vim.fn.readfile(fmt), { "local f = 4.5" }), "an allowed save covers later edits of the same file: " .. text(r))
tools.reset_grants()
r = tools.call("edit_file", { path = fmt, old_str = "local f = 4.5", new_str = "local f = 5" })
check(r.pending and #floats() == 1, "a new chat asks again")
keys("n") -- decline the save: Claude's edit stays unsaved
tools.poll(r.pending)
touch_ahead(fmt, { "outside" })
r = tools.call("edit_file", { path = fmt, old_str = "local f = 5", new_str = "local f = 6" })
keys("y")
r = tools.poll(r.pending)
check(r.isError and text(r):find("changed on disk", 1, true) and vim.deep_equal(vim.fn.readfile(fmt), { "outside" }), "a file changed under unsaved edits is not overwritten: " .. text(r))
-- the user's own change on top; `d` reloads from disk, after which saving works again
vim.api.nvim_buf_set_lines(vim.fn.bufnr(fmt), 0, -1, false, { "mine" })
r = tools.call("edit_file", { path = fmt, old_str = "outside", new_str = "after drop" })
keys("d") -- the save itself is covered by the grant from the `y` above
r = tools.poll(r.pending)
check(not r.isError and vim.deep_equal(vim.fn.readfile(fmt), { "after drop" }), "drop clears the conflict, the edit is saved: " .. text(r))
vim.o.autoread = autoread
tools.reset_grants()

-- 8. overlapping questions queue: a second float would decline the first on WinLeave
local q1 = tools.call("ask_user", { question = "first?", choices = { "x", "y" } })
local q2 = tools.call("ask_user", { question = "second?", choices = { "x", "y" } })
check(q1.pending and q2.pending and #floats() == 1, "the second question waits, one float")
check(tools.poll(q1.pending) == nil or tools.poll(q1.pending) == vim.NIL, "the first is still open")
keys("1")
check(text(tools.poll(q1.pending)) == "x", "first answered")
check(#floats() == 1, "the second opens once the first closed")
keys("2")
check(text(tools.poll(q2.pending)) == "y" and #floats() == 0, "second answered")
local q3 = tools.call("ask_user", { question = "third?", choices = { "x" } })
local q4 = tools.call("ask_user", { question = "fourth?", choices = { "x" } })
tools.cancel_pending("gone", q4.pending)
check(tools.poll(q4.pending).isError and #floats() == 1, "a queued question can be cancelled")
keys("n")
check(tools.poll(q3.pending).isError and #floats() == 0, "nothing left in the queue")
-- a float that fails to open is declined and does not block the queue
local real_ask = confirm.ask
confirm.ask = function() error("no room") end
local notify = vim.notify
vim.notify = function() end
local bad = tools.call("ask_user", { question = "broken?", choices = { "x" } })
confirm.ask, vim.notify = real_ask, notify
local q5 = tools.call("ask_user", { question = "after?", choices = { "x" } })
check(((bad.pending and tools.poll(bad.pending)) or bad).isError, "failed float declined")
check(q5.pending and #floats() == 1, "the next question still opens")
keys("1")
check(text(tools.poll(q5.pending)) == "x", "and can be answered")

vim.fn.delete(tmp, "rf")
t.finish()
