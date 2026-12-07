-- exercises every ctx_log call the way a sync does: `lune run scripts/ctx_log_demo.luau`
local ctx_log = require '@utils/ctx_log'
local task = require '@lune/task'
local c = ctx_log.colors

-- fake terminal: prints the answered prompt like lune does, takes time so other threads keep running
ctx_log.terminal.prompt = function(_kind, message: string)
	task.wait(0.05)
	print(`✔ {message} · yes`)
	return true
end

local function http(method: string, url: string, code: number?)
	ctx_log.str(`{c.dim}({method}) {url}`)
	task.wait(0.01)
	ctx_log.clear_line()
	if code then ctx_log.str(`{c.dim}({method}) {url}{c.reset} {c.red}FAIL {code}`) end
end

print 'Syncing cloud:'
ctx_log.push_ctx 'Target universe Game (123)'
ctx_log.str 'Authenticated as @someone'

local joins = {}

-- resource whose create succeeds
table.insert(
	joins,
	ctx_log.spawn(function()
		ctx_log.push_ctx(`{c.green}+ Creating: {c.bold}icon`)
		http('POST', 'apis.roblox.com/assets/v1/assets')
		ctx_log.str(`{c.dim}pushed changes:`)
		ctx_log.str(`{c.green}+ image_file: (hash: 5db662c4)`)
		ctx_log.gap()
		ctx_log.pop_ctx(`{c.green}Created`)
	end)
)

-- resource that prompts for a missing scope, then fails with an api error (message only)
table.insert(
	joins,
	ctx_log.spawn(function()
		ctx_log.push_ctx(`{c.green}+ Creating: {c.bold}vip`)
		ctx_log.warn(`API Key missing scope {c.bold}developer-product:write (123)`)
		ctx_log.str(`Grant it at {c.green}https://create.roblox.com/dashboard/credentials{c.reset}, then continue`)
		ctx_log.prompt('confirm', 'Granted?')
		local ok = ctx_log.try(function()
			http('POST', 'apis.roblox.com/developer-products/v2/universes/123/developer-products', 403)
			error('403 Resources not authorized.', 0)
		end)
		ctx_log.pop_ctx(if ok then `{c.green}Created` else `{c.red}Failed to publish`)
	end)
)

-- resource that prompts at the same time (queued behind the first)
table.insert(
	joins,
	ctx_log.spawn(function()
		ctx_log.push_ctx(`{c.blue}~ Updating: {c.bold}universe`)
		task.wait()
		ctx_log.str(`{c.dim}local changes:`)
		ctx_log.str(`{c.dim}{c.red}- vr: true`)
		ctx_log.str(`{c.green}+ vr: false`)
		ctx_log.gap()
		ctx_log.warn(`API Key missing scope {c.bold}universe:write (123)`)
		ctx_log.str(`Grant it at {c.green}https://create.roblox.com/dashboard/credentials{c.reset}, then continue`)
		ctx_log.prompt('confirm', 'Granted?')
		http('PATCH', 'apis.roblox.com/cloud/v2/universes/123')
		ctx_log.pop_ctx(`{c.green}Successfully pushed`)
	end)
)

-- resource hitting a bug (positioned error keeps its trace); try closes the scope it left open
table.insert(
	joins,
	ctx_log.spawn(function()
		ctx_log.push_ctx(`{c.blue}~ Updating: {c.bold}start`)
		local t: any = nil
		ctx_log.try(function()
			return t.field
		end)
	end)
)

-- spawned thread raising directly
table.insert(joins, ctx_log.spawn(error, 'uncaught in spawn', 0))

for _, join in joins do
	join()
end

ctx_log.str(`{c.dim}= Skipping: {c.bold}29 assets`)
ctx_log.print_error 'print_error without trace'
ctx_log.print_error('print_error with trace', 'stack traceback:\n  a.luau:1\n  b.luau:2')
ctx_log.backtrace 'stack traceback:\n  c.luau:3'
ctx_log.pop_ctx(`{c.yellow}Finished with errors: 1 noop(s), 1 update(s), 1 create(s), 3 error(s)`)
ctx_log.throw 'throw exits 1'
