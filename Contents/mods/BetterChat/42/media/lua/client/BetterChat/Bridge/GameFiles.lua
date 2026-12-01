local Wire = require "BetterChat/Bridge/Wire"

local GameFiles = {}
local names = {
    ["outbox-0.log"] = true, ["outbox-1.log"] = true,
    ["control-0.log"] = true, ["control-1.log"] = true,
}

function GameFiles.writeTruncated(name, bytes)
    if not names[name] or type(bytes) ~= "string" or #bytes > Wire.MAX_FRAME_BYTES then return nil, "write_limit" end
    if type(getFileWriter) ~= "function" then return nil, "writer_unavailable" end
    local opened, writer = pcall(getFileWriter, "BetterChat/" .. name, true, false)
    if not opened or not writer then return nil, "open_failed" end
    local written = pcall(function() writer:write(bytes) end)
    local closed = pcall(function() writer:close() end)
    if not written or not closed then return nil, "write_failed" end
    return true
end

return GameFiles
