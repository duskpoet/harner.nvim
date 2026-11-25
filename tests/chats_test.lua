local t = dofile(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)) .. "/helper.lua")
local check = t.check
vim.o.columns = 160; vim.o.lines = 50
-- Several chats per nvim: a chat survives :bwipeout / :bdelete of its buffer
-- (also mid-run), <leader>hn keeps the old one, the picker switches, and tool
-- calls act for the chat their bridge names (window, grants, cancel).

-- fake claude: waits a bit so the test can wipe the buffer mid-run
local fake = vim.fn.tempname() .. "-fake-claude"
local events = {
  { type = "stream_event", event = { type = "content_block_delta", index = 0, delta = { type = "text_delta", text = "late answer" } } },
  { type = "result", subtype = "success", is_error = false, duration_api_ms = 1, total_cost_usd = 0.001, result = "x" },
}
local lines = { "#!/bin/sh", "cat >/dev/null", "sleep 0.3" }
for _, e in ipairs(events) do
  lines[#lines + 1] = "echo '" .. vim.json.encode(e):gsub("'", "'\\''") .. "'"
end
vim.fn.writefile(lines, fake)
vim.fn.setfperm(fake, "rwxr-xr-x")

require("harner").setup({ claude_cmd = fake })
require("harner").config.auto.enabled = false
local chat = require("harner.chat")
local tools = require("harner.tools")

-- two files side by side, as origins of two chats
local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
vim.fn.writefile({ "alpha" }, dir .. "/a.txt")
vim.fn.writefile({ "beta" }, dir .. "/b.txt")
vim.cmd("edit " .. dir .. "/a.txt")
local win_a = vim.api.nvim_get_current_win()
vim.cmd("vsplit " .. dir .. "/b.txt")
local win_b = vim.api.nvim_get_current_win()

-- 1. a run keeps writing after its buffer was wiped; reopening restores it
vim.api.nvim_set_current_win(win_a)
check(chat.ask("first question", win_a), "ask sent")
local a = chat.chats[chat.current]
check(a.title == "first question", "title from the first prompt")
local old_buf = a.buf
vim.cmd("bwipeout! " .. old_buf)
check(chat.chats[a.id] == a, "chat kept after :bwipeout")
check(a.buf == nil and a.lines ~= nil, "lines kept while detached")
check(vim.wait(5000, function() return a.run == nil end, 20), "run finished")
check(a.buf ~= nil and vim.api.nvim_buf_is_valid(a.buf), "run output rebuilt a buffer")
local text = table.concat(vim.api.nvim_buf_get_lines(a.buf, 0, -1, false), "\n")
check(text:find("first question", 1, true) and text:find("late answer", 1, true), "transcript intact:\n" .. text)
check(vim.api.nvim_buf_get_name(a.buf):match("harner://chat/" .. a.id .. "$"), "rebuilt buffer reuses the name")
check(a.started, "session started, next send resumes the same session")

-- 2. :bdelete also only detaches; open() shows the same transcript
local sid = a.session_id
vim.cmd("bdelete! " .. a.buf)
vim.wait(50)
check(a.buf == nil, "detached after :bdelete")
chat.open()
vim.cmd("stopinsert")
check(a.session_id == sid and chat.current == a.id, "same chat reopened")
text = table.concat(vim.api.nvim_buf_get_lines(a.buf, 0, -1, false), "\n")
check(text:find("late answer", 1, true) ~= nil, "transcript restored after :bdelete")
check(vim.api.nvim_win_get_buf(vim.api.nvim_get_current_win()) == a.buf, "shown in a window")

-- 3. new chat keeps the old; picker switches back in the same window
chat.new()
vim.cmd("stopinsert")
local b = chat.chats[chat.current]
check(b ~= a and chat.chats[a.id] == a, "<leader>hn keeps the old chat")
local chat_win = vim.api.nvim_get_current_win()
local orig_select = vim.ui.select
local offered
vim.ui.select = function(items, opts, cb)
  offered = vim.tbl_map(opts.format_item, items)
  cb(items[1])
end
chat.pick()
vim.ui.select = orig_select
check(offered and #offered == 2 and offered[1]:find("first question", 1, true), "picker lists both chats: " .. vim.inspect(offered))
check(chat.current == a.id and vim.api.nvim_win_get_buf(chat_win) == a.buf, "picked chat shown in the chat window")
check(#vim.tbl_filter(function(w) return chat.by_buf(vim.api.nvim_win_get_buf(w)) end, vim.api.nvim_list_wins()) == 1, "no extra chat split")

-- 4. tool calls act for the chat their bridge names
a.origin_win, b.origin_win = win_a, win_b
chat.current = b.id
local function first_text(r) return r.content[1].text end
local res = first_text(tools.call("get_current_buffer", {}, a.id))
check(res:find("a.txt", 1, true) ~= nil, "chat A's call reads A's window")
res = first_text(tools.call("get_current_buffer", {}, b.id))
check(res:find("b.txt", 1, true) ~= nil, "chat B's call reads B's window")
check(chat.ctx == nil, "ctx cleared after the call")

-- grants from a confirm land on the calling chat even when answered later
local confirm = require("harner.confirm")
local orig_ask = confirm.ask
local answers = {}
confirm.ask = function(_, cb)
  answers[#answers + 1] = cb
  return function(choice) cb(choice) end
end
local r = tools.call("run_command", { cmd = "echo 'hi'" }, a.id)
check(type(r) == "table" and r.pending, "run_command waits on the confirm")
answers[1]("always")
check(a.grants and a.grants.commands["echo 'hi'"], "grant stored on chat A")
check(not (b.grants and b.grants.commands["echo 'hi'"]), "chat B not granted")

-- cancel_chat only touches its own chat's calls
local ra = tools.call("run_command", { cmd = "echo 'one'" }, a.id)
local rb = tools.call("run_command", { cmd = "echo 'two'" }, b.id)
tools.cancel_chat("cancelled by the user", a.id)
check(not tools.is_pending(ra.pending), "A's call cancelled")
check(tools.is_pending(rb.pending), "B's call still waiting")
tools.cancel_pending("cleanup")
confirm.ask = orig_ask

-- A keeps running after switching to B
vim.wait(3000, function() return not a.run and not b.run end, 20)
chat.show(a, false)
check(chat.ask("background question"), "ask to A sent")
chat.show(b, false)
check(chat.current == b.id, "B current: " .. tostring(chat.current))
check(a.run ~= nil, "A runs")
-- <leader>hx with the current chat idle cancels the one running chat
local function cancelled(c)
  return table.concat(vim.api.nvim_buf_get_lines(c.buf, 0, -1, false), "\n"):find("> cancelled", 1, true) ~= nil
end
chat.cancel()
check(cancelled(a) and not cancelled(b), "idle current: the only running chat (A) is cancelled")
vim.wait(3000, function() return not a.run end, 20)
-- with several running, nothing is guessed
chat.show(a, false)
chat.ask("again")
chat.show(b, false)
chat.ask("and B")
chat.new()
local idle = chat.chats[chat.current]
local notify, warned = vim.notify, nil
vim.notify = function(msg) warned = msg end
chat.cancel()
vim.notify = notify
check(warned and warned:find("several chats", 1, true), "several running: warns")
local function count(c)
  local _, n = table.concat(vim.api.nvim_buf_get_lines(c.buf, 0, -1, false), "\n"):gsub("> cancelled", "")
  return n
end
check(count(a) == 1 and count(b) == 0 and a.run and b.run and not idle.run, "several running: nothing cancelled")
vim.wait(3000, function() return not a.run and not b.run end, 20)

-- show_text takes over an untouched [No Name] window instead of splitting it
-- (which left an empty window next to the text), and splits a real file
vim.cmd("silent! only | enew")
local blank_win = vim.api.nvim_get_current_win()
local blank_buf = vim.api.nvim_get_current_buf()
vim.wo[blank_win].wrap = false
tools.call("show_text", { title = "T", content = "hello" })
check(#vim.api.nvim_tabpage_list_wins(0) == 1, "show_text reuses a blank window")
check(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(blank_win)):find("harner://show/", 1, true), "text shown in it")
-- with no ordinary buffer left the text window stays the target: read tools
-- open nothing, open_file splits it and keeps the text
check(chat.target_win() == blank_win and #vim.api.nvim_tabpage_list_wins(0) == 1, "reused window is the target, no new window")
vim.fn.writefile({ "delta" }, dir .. "/d.txt") -- never shown: b.txt would bring its remembered options
tools.call("open_file", { path = dir .. "/d.txt" })
local file_win = vim.api.nvim_get_current_win()
check(#vim.api.nvim_tabpage_list_wins(0) == 2 and file_win ~= blank_win, "open_file splits the text window")
check(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(blank_win)):find("harner://show/", 1, true), "text still shown")
check(vim.wo[file_win].winbar == "" and not vim.wo[file_win].wrap, "file window without the text's title and wrap")
check(chat.target_win() == file_win, "the file window is the target again")
vim.api.nvim_win_close(file_win, true)
vim.api.nvim_set_current_win(blank_win)
-- a file no window showed before: a.txt would bring its remembered options
vim.cmd("edit " .. dir .. "/c.txt")
check(vim.wo[blank_win].winbar == "", "winbar cleared after the text left: " .. vim.wo[blank_win].winbar)
check(not vim.wo[blank_win].wrap, "wrap restored after the text left")
vim.wait(20) -- the replaced blank buffer is deleted on the next tick
check(not vim.api.nvim_buf_is_valid(blank_buf), "replaced blank buffer not left behind")
-- q gives a reused window its blank buffer back instead of closing it
vim.cmd("enew")
local blank2 = vim.api.nvim_get_current_buf()
tools.call("show_text", { title = "T", content = "hello" })
vim.api.nvim_feedkeys("q", "x", false)
check(vim.api.nvim_win_is_valid(blank_win) and vim.api.nvim_win_get_buf(blank_win) == blank2, "q returns to the blank buffer")
check(vim.wo[blank_win].winbar == "" and chat.target_win() == blank_win, "blank window as before the text")
vim.cmd("edit " .. dir .. "/c.txt")
tools.call("show_text", { title = "T", content = "hello" })
check(#vim.api.nvim_tabpage_list_wins(0) == 2, "show_text splits a file window")
vim.api.nvim_feedkeys("q", "x", false)
check(#vim.api.nvim_tabpage_list_wins(0) == 1, "q closes a split text window")
tools.call("show_text", { title = "T", content = "hello" })
check(vim.api.nvim_win_get_buf(blank_win) == vim.fn.bufnr(dir .. "/c.txt"), "file window untouched")
-- the next show_text replaces the text in the same window instead of splitting again
local text_win = vim.api.nvim_get_current_win()
local old_text = vim.api.nvim_win_get_buf(text_win)
vim.api.nvim_set_current_win(blank_win)
tools.call("show_text", { title = "U", content = "again" })
check(#vim.api.nvim_tabpage_list_wins(0) == 2 and vim.api.nvim_get_current_win() == text_win, "second show_text reuses the text window")
check(vim.api.nvim_buf_get_lines(0, 0, -1, false)[1] == "again" and vim.wo[text_win].winbar:find("U", 1, true), "new text and title shown")
check(not vim.api.nvim_buf_is_valid(old_text), "previous text wiped")
-- once the user put a file there, it is no longer reused
vim.cmd("edit " .. dir .. "/d.txt")
vim.api.nvim_set_current_win(blank_win)
tools.call("show_text", { title = "V", content = "third" })
check(#vim.api.nvim_tabpage_list_wins(0) == 3, "a window the user put a file in is not reused")
vim.cmd("silent! only")
-- a taken-over blank window keeps its blank buffer across reuses
vim.cmd("enew")
local blank3 = vim.api.nvim_get_current_buf()
local bw = vim.api.nvim_get_current_win()
tools.call("show_text", { title = "T", content = "one" })
tools.call("show_text", { title = "T", content = "two" })
vim.wait(20)
check(#vim.api.nvim_tabpage_list_wins(0) == 1 and vim.api.nvim_buf_is_valid(blank3), "reused blank window: blank buffer kept")
check(chat.target_win() == bw, "reused blank window still the target")
vim.api.nvim_feedkeys("q", "x", false)
check(vim.api.nvim_win_get_buf(bw) == blank3, "q after a reuse returns to the blank buffer")
-- per chat: another chat's text does not replace this one's
vim.cmd("edit " .. dir .. "/c.txt")
tools.call("show_text", { title = "A", content = "from a" }, a.id)
local a_win = vim.api.nvim_get_current_win()
tools.call("show_text", { title = "B", content = "from b" }, b.id)
local b_win = vim.api.nvim_get_current_win()
check(a_win ~= b_win and vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(a_win), 0, -1, false)[1] == "from a", "chats keep their own text windows")
tools.call("show_text", { title = "A2", content = "a again" }, a.id)
check(vim.api.nvim_get_current_win() == a_win and #vim.api.nvim_tabpage_list_wins(0) == 3, "a chat reuses its own text window")
tools.call("show_text", { title = "A3", content = "beside", new_window = true }, a.id)
check(#vim.api.nvim_tabpage_list_wins(0) == 4 and vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(a_win), 0, -1, false)[1] == "a again", "new_window keeps the previous text")
vim.cmd("silent! only")

-- window options stay local: chat split, chat swap, popup, show_text and
-- render must not change the global defaults later windows inherit
vim.go.number = true
chat.open()
require("harner.prompt").open()
vim.cmd("close")
chat.new()
local cw = vim.fn.bufwinid(chat.chats[chat.current].buf)
chat.show(a)
check(not vim.wo[cw].number and vim.wo[cw].signcolumn == "no", "chat options set again on swap")
check(vim.wo[cw].conceallevel == 2, "conceal set again on swap")
for name, want in pairs({ signcolumn = "auto", conceallevel = 0, concealcursor = "", number = true, linebreak = false, winbar = "", winfixwidth = false, breakindent = false }) do
	check(vim.go[name] == want, "global " .. name .. " untouched: " .. tostring(vim.go[name]))
end

t.finish()
