local ctx_log = require '@utils/ctx_log'
local task = require '@lune/task'

local active, overlapped = 0, false
ctx_log.terminal.prompt = function()
	active += 1
	overlapped = overlapped or active > 1
	task.wait(0.01)
	active -= 1
	return true
end

local joins = {}
for i = 1, 3 do
	table.insert(
		joins,
		ctx_log.spawn(function()
			ctx_log.prompt('confirm', `q{i}`)
		end)
	)
end
for _, join in joins do
	join()
end
print(if overlapped then 'overlapped' else 'serial')
