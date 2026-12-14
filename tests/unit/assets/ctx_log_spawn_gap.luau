local ctx_log = require '@utils/ctx_log'

ctx_log.str 'head'
ctx_log.gap()
ctx_log.spawn(ctx_log.str, 'child')()
