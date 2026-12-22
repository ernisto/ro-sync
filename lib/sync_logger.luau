local ctx_log = require '@utils/ctx_log'
local serde = require '@lune/serde'
local tbl = require '@utils/tbl'

local c = ctx_log.colors

local summary = { creates = 0, updates = 0, noops = 0, errors = 0, conflicts = 0, importeds = 0 }
type set<T = any> = { [string]: T }

-- helpers
local function short_hash(h: string): string
	return h:sub(1, 8)
end
local function fmt_val(value: any): string
	return if type(value) ~= 'table'
		then `{c.bold}{value}`
		elseif value.hash then `{c.dim}(hash: {c.unbold}{c.bold}{short_hash(value.hash)}{c.unbold}{c.dim})`
		elseif value.assetid then `{c.dim}(id: {c.unbold}{c.bold}{value.assetid}{c.unbold}{c.dim})`
		elseif value.content then `{c.dim}({c.unbold}{c.bold}file{c.unbold}{c.dim})`
		else `{c.bold}{serde.encode('json', value)}`
end

-- the part of a table a nested diff touched, whole when they share nothing
local function touched(old: any, new: any): any
	if type(old) ~= 'table' or type(new) ~= 'table' or new[1] ~= nil then return old end

	local out = {}
	for key, value in new do
		out[key] = touched(old[key], value)
	end
	return if next(out) == nil then old else out
end

local function print_diff(prev: set, diffs: set, conflicts: set?, dropped: set?)
	for key, new in diffs do
		local old = prev[key]
		if old then ctx_log.str(`{c.dim}{c.red}- {key}: {fmt_val(touched(old, new))}`) end

		ctx_log.str(
			if conflicts and conflicts[key] ~= nil
				then `{c.yellow}⊘ {key}: {fmt_val(new)} {c.dim}(conflict)`
				elseif dropped and dropped[key] ~= nil then `{c.yellow}⇠ {key}: {fmt_val(new)} {c.dim}(dropped)`
				else `{c.green}+ {key}: {fmt_val(new)}`
		)
	end
end

-- operation body
local function print_local_changes(prev: set, diffs: set, conflicts: set?)
	if next(diffs) == nil then return ctx_log.str(`{c.dim}no local changes`) end

	ctx_log.str(`{c.dim}local changes:`)
	print_diff(prev, diffs, conflicts)
	ctx_log.gap()
end
local function print_external_changes(prev: set, diffs: set, conflicts: set?)
	if next(diffs) == nil then return ctx_log.str(`{c.dim}no external changes`) end

	ctx_log.str(`{c.dim}external changes:`)
	print_diff(prev, diffs, conflicts)
	ctx_log.gap()
end
local function print_pushed_changes(pushed: set, conflicts, dropped)
	if next(pushed) == nil then return ctx_log.str(`{c.dim}no changes to push`) end

	ctx_log.str(`{c.dim}pushed changes:`)
	print_diff({}, pushed, conflicts, dropped)
	ctx_log.gap()
end

-- operations
local function log_noop(key)
	ctx_log.str(`{c.dim}= Skipping: {c.bold}{key}`)
	summary.noops += 1
end
local function log_imported(key: string, id: number | string)
	ctx_log.str(`{c.purple}↓ Imported: {c.bold}{key}{c.reset} {c.dim}(id: {id})`)
	summary.importeds += 1
end
local function log_rekeyed(old_key: string, key: string)
	ctx_log.str(`{c.purple}~ Re-keyed: {c.bold}{old_key}{c.reset} → {c.bold}{key}`)
end
local function log_creation(key)
	ctx_log.push_ctx(`{c.green}+ Creating: {c.bold}{key}`)
end
local function log_update(key, prev, diffs)
	ctx_log.push_ctx(`{c.blue}~ Updating: {c.bold}{key}`)
	print_local_changes(prev, diffs)
end

local function log_creation_result(success: boolean, key: string)
	ctx_log.pop_ctx(if not success then `{c.red}Failed to publish` else `{c.green}Created`)
	if success then
		summary.creates += 1
	else
		summary.errors += 1
	end
end
local function log_pending_creation(key: string)
	ctx_log.str(`{c.green}+ Would create: {c.bold}{key}`)
	summary.noops += 1
end
local function log_update_result(success: boolean, sending: set, conflicts: set, key: string)
	local conflicts_amount = tbl.count(conflicts)
	local sending_amount = tbl.count(sending)

	ctx_log.pop_ctx(
		if not success and sending_amount == 0
			then `{c.red}Failed to fetch`
			elseif
				conflicts_amount > 0 and conflicts_amount >= sending_amount
			then `{c.yellow}Aborted due all conflicted`
			elseif sending_amount == 0 then `{c.green}Successfully rebased`
			elseif not success then `{c.red}Failed to push changes`
			elseif conflicts_amount > 0 then `{c.green}Pushed {c.dim}(aborted {conflicts_amount} conflicted fields)`
			else `{c.green}Successfully pushed`
	)
	if conflicts_amount > 0 then
		summary.conflicts += 1
	end
	if success then
		summary.updates += 1
	else
		summary.errors += 1
	end
end

local function log_preview_result(sending: set)
	ctx_log.pop_ctx(`{c.dim}Dry run, would push {tbl.count(sending)} field(s)`)
	summary.noops += 1
end

-- module level
local function print_header()
	ctx_log.push_ctx(`{c.bold}Syncing cloud:`)
end
local function print_summary()
	local parts = {}
	if summary.noops > 0 then table.insert(parts, `{c.dim}{summary.noops} noop(s)`) end
	if summary.importeds > 0 then table.insert(parts, `{c.purple}{summary.importeds} imported`) end
	if summary.updates > 0 then table.insert(parts, `{c.blue}{summary.updates} update(s)`) end
	if summary.creates > 0 then table.insert(parts, `{c.green}{summary.creates} create(s)`) end
	if summary.conflicts > 0 then table.insert(parts, `{c.yellow}{summary.conflicts} conflict(s)`) end
	if summary.errors > 0 then table.insert(parts, `{c.red}{summary.errors} error(s)`) end

	local overall = if summary.errors > 0 then `{c.red}Finished with errors` else `{c.green}Succeeded`
	ctx_log.pop_ctx(`{overall}{c.reset}: {table.concat(parts, `{c.reset}, `)}`)
end

-- module
return table.freeze {
	summary = summary,
	print_header = print_header,
	print_summary = print_summary,

	-- ctx
	noop = log_noop,
	update = log_update,
	creation = log_creation,
	imported = log_imported,
	rekeyed = log_rekeyed,
	update_result = log_update_result,
	preview_result = log_preview_result,
	creation_result = log_creation_result,
	pending_creation = log_pending_creation,

	-- diffs
	print_local_changes = print_local_changes,
	print_external_changes = print_external_changes,
	print_pushed_changes = print_pushed_changes,
}
