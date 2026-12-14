local process = require '@lune/process'
local stdio = require '@lune/stdio'
local task = require '@lune/task'

-- ANSI escape codes
local c = {
	reset = '\27[0m',
	bold = '\27[1m',
	unbold = '\027[22m',
	dim = '\27[2m',
	red = '\27[31m',
	green = '\27[32m',
	yellow = '\27[33m',
	blue = '\27[34m',
	purple = '\27[35m',
}

-- helpers
local function split_backtrace(tb: string): { string }
	local lines = {}
	for line in tb:gmatch '[^\n]+' do
		local trimmed = line:match '^%s*(.-)%s*$'
		if trimmed and trimmed ~= '' and trimmed ~= 'stack traceback:' then table.insert(lines, trimmed) end
	end
	return lines
end

-- vars
local thread_ctx: { [thread]: ctx } = setmetatable({} :: any, { __mode = 'k' })
local prev_ctx: ctx = { thread = coroutine.running(), depth = 0, pending_gap = false, gapped = false }
-- registered too: bundled builds inline requires, so this load thread is the one that logs and spawns
thread_ctx[prev_ctx.thread] = prev_ctx
type ctx = { thread: thread, depth: number, pending_gap: boolean, gapped: boolean, lines: { string }? }

-- functions
local function ensure_ctx(): ctx
	local thread = coroutine.running()
	if prev_ctx.thread == thread then return prev_ctx end

	local ctx = thread_ctx[thread] or { thread = thread, depth = prev_ctx.depth, pending_gap = false, gapped = false }
	prev_ctx = ctx

	thread_ctx[thread] = ctx
	return ctx
end

-- a spawned thread that prompts goes live and owns the terminal until it ends; output of others waits in `held`
local holder: ctx? = nil
local held: { string } = {}

-- spawned threads buffer their lines until they finish, so concurrent output stays grouped
local function write(ctx: ctx, line: string)
	if ctx.lines then
		table.insert(ctx.lines, line)
	elseif holder and holder ~= ctx then
		table.insert(held, line)
	else
		print(line)
	end
end

local function current_prefix(): string
	local ctx = ensure_ctx()
	return '    ' .. string.rep('│   ', ctx.depth)
end
local function str(msg: string)
	local ctx = ensure_ctx()
	local prefix = current_prefix()

	if ctx.pending_gap then
		ctx.pending_gap = false
		write(ctx, prefix)
	end

	ctx.gapped = false
	write(ctx, prefix .. msg:gsub('\n', `{c.reset}\n{prefix}`) .. c.reset)
end

local function gap()
	local ctx = ensure_ctx()
	if ctx.gapped then return end
	ctx.pending_gap = true
end

local function push_ctx(header: string)
	local ctx = ensure_ctx()

	str(header)
	str '╷'
	ctx.gapped = true
	ctx.depth += 1
end
local function pop_ctx(footer: string)
	local ctx = ensure_ctx()
	ctx.pending_gap = false
	ctx.gapped = false
	str ''
	ctx.depth -= 1
	str(`╰── {footer}`)
end

-- shorthands
local function warn(msg: string)
	str(`{c.yellow}⚠ {msg}{c.reset}`)
end

local function push_backtrace(tb: string)
	for _, line in split_backtrace(tb) do
		str(line)
	end
end

local function push_err(msg: string, backtrace: string?)
	str(`{c.red}✗  {c.bold}{msg}`)
	if backtrace then push_backtrace(backtrace) end
end

local function throw(msg: string)
	push_err(msg, debug.traceback('', 2))
	return process.exit(1)
end

local function clear_line()
	local ctx = ensure_ctx()
	if ctx.lines then
		table.remove(ctx.lines)
	elseif holder and holder ~= ctx then
		table.remove(held)
	else
		stdio.write '\27[1A\r\27[2K'
	end
end

-- spawned threads can prompt at once (e.g. missing api key scopes), so prompts queue and run one at a time
local prompting = false
local prompt_queue: { thread } = {}
local terminal = { prompt = stdio.prompt :: (...any) -> any } -- swappable in tests, stdio is readonly

local function wake_prompter()
	local waiter = table.remove(prompt_queue, 1)
	if waiter then task.spawn(waiter) end
end

local function prompt(kind: any, raw_message: any, default_or_options: any): any
	local ctx = ensure_ctx()
	while prompting or (holder and holder ~= ctx) do
		table.insert(prompt_queue, coroutine.running())
		coroutine.yield()
	end
	prompting = true

	-- a spawned thread's buffered lines are the prompt's context: show them, then stay live until it ends
	if ctx.lines then
		for _, line in ctx.lines do
			print(line)
		end
		ctx.lines = nil
		holder = ctx
	end

	-- lune prepends a 2-char marker to the message and each option, so drop 2 chars to keep the tree aligned
	local prefix = string.sub(current_prefix(), 3)

	local message = if type(raw_message) == 'string' then prefix .. raw_message else raw_message
	local options = default_or_options
	if type(default_or_options) == 'table' then
		options = {}
		for i, option in default_or_options do
			options[i] = prefix .. option
		end
	end

	local ok, result = pcall(terminal.prompt, kind, message, options)
	if ok and type(raw_message) == 'string' then stdio.write '\27[1A\r\27[2K' end

	prompting = false
	if not holder then wake_prompter() end

	if not ok then error(result, 0) end
	return result
end

-- closes scopes the failed call left open, so following logs keep their depth
local function try_result(fun: any, ...): ...any
	local ctx = ensure_ctx()
	local depth = ctx.depth
	local result: any = table.pack(xpcall(fun, function(err)
		-- `error(msg, 0)` failures (api errors) are expected: message only; positioned ones are bugs: keep the trace
		local msg = tostring(err)
		push_err(msg, if msg:match '^[^\n]-:%d+:' then debug.traceback('', 2) else nil)
	end, ...))
	if not result[1] then
		while ctx.depth > depth do
			pop_ctx(`{c.red}failed{c.reset}`)
		end
	end
	return table.unpack(result, 1, result.n)
end

-- runs `fun` in a new thread whose logs flush to the caller's output at once when it ends; returns a joiner
local function spawn<A...>(fun: (A...) -> ...any, ...: A...): () -> ()
	local parent = ensure_ctx()
	local done, waiters: { thread } = false, {}

	local thread = coroutine.create(function(...)
		local ctx = ensure_ctx()
		try_result(fun, ...)

		-- scopes left open (a caught error skipped their pop) still close, so the block doesnt dangle
		while ctx.depth > parent.depth do
			pop_ctx(`{c.dim}ended`)
		end

		if holder == ctx then
			holder = nil
			for _, line in held do
				print(line)
			end
			table.clear(held)
			wake_prompter()
		end
		local lines = ctx.lines or {} :: { string }
		-- the parent's pending gap goes before the first child output, as its own next line would
		if parent.pending_gap and #lines > 0 then
			parent.pending_gap = false
			write(parent, '    ' .. string.rep('│   ', parent.depth))
		end
		for _, line in lines do
			write(parent, line)
		end
		if #lines > 0 then parent.gapped = false end
		done = true
		for _, waiter in waiters do
			task.spawn(waiter)
		end
	end)
	thread_ctx[thread] = { thread = thread, depth = parent.depth, pending_gap = false, gapped = false, lines = {} }
	task.spawn(thread, ...)

	return function()
		if done then return end
		table.insert(waiters, coroutine.running())
		coroutine.yield()
	end
end

-- module
return table.freeze {
	push_ctx = push_ctx,
	pop_ctx = pop_ctx,
	str = str,
	gap = gap,
	warn = warn,
	throw = throw,
	print_error = push_err,
	clear_line = clear_line,
	backtrace = push_backtrace,
	spawn = spawn,
	try = (try_result :: any) :: <A..., R...>((A...) -> R..., A...) -> (boolean, R...),
	prompt = prompt :: (() -> string) & ((kind: 'text', message: string?, default: string?) -> string) & ((kind: 'confirm', message: string, default: boolean?) -> boolean) & ((kind: 'select', message: string?, options: { string }) -> number?) & ((kind: 'multiselect', message: string?, options: { string }) -> { number }?),

	terminal = terminal,

	colors = c,
}
