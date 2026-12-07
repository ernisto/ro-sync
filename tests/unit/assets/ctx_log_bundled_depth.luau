local fs = require '@lune/fs'
local luau = require '@lune/luau'
local task = require '@lune/task'

-- release bundles inline requires, so ctx_log loads in the same thread that logs; emulate that
local ctx_log = luau.load(fs.readFile 'utils/ctx_log.luau', { injectGlobals = true })()

ctx_log.push_ctx 'root'
local joins = {}
for _, name in { 'a', 'b' } do
	table.insert(
		joins,
		ctx_log.spawn(function()
			ctx_log.push_ctx(name)
			task.wait()
			ctx_log.pop_ctx 'end'
		end)
	)
end
for _, join in joins do
	join()
end
ctx_log.pop_ctx 'done'
