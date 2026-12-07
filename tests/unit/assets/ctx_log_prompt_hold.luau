local ctx_log = require '@utils/ctx_log'
local task = require '@lune/task'

-- logs of other threads must not land while a prompt is open, nor split the prompting thread's block
ctx_log.terminal.prompt = function()
	print 'PROMPT'
	task.wait(0.05)
	return true
end

local join_a = ctx_log.spawn(function()
	ctx_log.str 'a 1'
	ctx_log.prompt('confirm', 'q')
	ctx_log.str 'a 2'
	task.wait(0.05)
	ctx_log.str 'a 3'
end)
local join_b = ctx_log.spawn(function()
	task.wait(0.01)
	ctx_log.str 'b 1'
end)
join_a()
join_b()
ctx_log.str 'done'
