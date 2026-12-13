local cli = require '@utils/cli'
local ctx_log = require '@utils/ctx_log'
local env = require '@utils/env'

local GLOBAL = 'Global Options'

cli.bool('help', { aliases = { 'h' }, group = GLOBAL, help = 'print help' })
local auto_accept = cli.bool('yes', { aliases = { 'y' }, group = GLOBAL, help = 'auto-accept prompts' })
cli.str('cache', { value = 'FILE', default = 'cloud-state.yml', group = GLOBAL, help = 'lock/state file' })

-- global: caches extending an Open Cloud data store need it too
local api_key = cli.str('api-key', {
	value = 'KEY',
	group = GLOBAL,
	help = 'Open Cloud API key (default: $API_KEY)',
}) or env.is_set 'API_KEY' and env.secret.string 'API_KEY' or nil

-- nobody answers under --yes: a prompt no caller defaulted fails loudly instead of hanging
if auto_accept then
	ctx_log.terminal.prompt = function(_, message)
		error(`--yes cant answer prompt: {message}`, 0)
	end
end

-- `--flag` alone or `--flag FILE`: presence and its files
local function optional_files(name: string, opts: any): (boolean, { string })
	local files = cli.list(name, opts)
	return files ~= nil or cli.bool(name), files or {}
end

return table.freeze {
	optional_files = optional_files,
	API_KEY = api_key,
	AUTO_ACCEPT = auto_accept,
	INTERACTIVE = not env.is_set 'CI',
}
