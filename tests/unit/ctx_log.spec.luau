local expect = require '@test/expect'
local process = require '@lune/process'

-- tests
local run = {}

function run.should_flush_spawned_logs_grouped_after_join()
	local result = process.exec('lune', { 'run', 'tests/unit/assets/ctx_log_spawn.luau' })
	local lines = {}
	for line in result.stdout:gsub('\27%[[%d;]*m', ''):gmatch '[^\n]+' do
		local trimmed = line:match '^%s*(.-)%s*$' :: string
		if trimmed:sub(1, 1) ~= 'a' and trimmed:sub(1, 1) ~= 'b' and trimmed ~= 'done' then continue end
		table.insert(lines, trimmed)
	end

	expect.eq(result.ok, true, result.stderr)
	expect.eq(table.concat(lines, ','), 'a 1,a 2,b 1,b 2,done')
	expect.truthy(result.stdout:find 'boom', 'spawned error is logged')
end

function run.should_keep_parent_gap_before_spawned_output()
	local result = process.exec('lune', { 'run', 'tests/unit/assets/ctx_log_spawn_gap.luau' })
	local out = result.stdout:gsub('\27%[[%d;]*m', '')

	expect.eq(result.ok, true, result.stderr)
	expect.truthy(out:find 'head\n%s*\n%s*child', `gap missing: {out}`)
end

function run.should_not_prompt_concurrently()
	local result = process.exec('lune', { 'run', 'tests/unit/assets/ctx_log_prompt.luau' })
	expect.eq(result.ok, true, result.stderr)
	expect.truthy(result.stdout:find 'serial', result.stdout)
end

function run.should_hold_other_output_while_a_thread_prompts()
	local result = process.exec('lune', { 'run', 'tests/unit/assets/ctx_log_prompt_hold.luau' })
	local lines = {}
	for line in result.stdout:gsub('\27%[[%d;]*%a', ''):gmatch '[^\n]+' do
		table.insert(lines, line:match '^%s*(.-)%s*$' :: string)
	end

	expect.eq(result.ok, true, result.stderr)
	expect.eq(table.concat(lines, ','), 'a 1,PROMPT,a 2,a 3,b 1,done')
end

function run.should_keep_depth_when_ctx_log_loads_in_the_logging_thread()
	local result = process.exec('lune', { 'run', 'tests/unit/assets/ctx_log_bundled_depth.luau' })
	local stripped = result.stdout:gsub('\27%[[%d;]*%a', '')

	expect.eq(result.ok, true, result.stderr)
	expect.truthy(stripped:find('\n    │   b\n', 1, true), stripped)
	expect.truthy(stripped:find('\n    ╰── done', 1, true), stripped)
end

return run
