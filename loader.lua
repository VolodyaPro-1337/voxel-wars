local url = "https://raw.githubusercontent.com/VolodyaPro-1337/voxel-wars/main/voxel_wars_combat_v20.lua"
local chunk, compileError = loadstring(game:HttpGet(url))
assert(chunk, compileError)
local ok, failure = xpcall(chunk, function(message)
    return debug.traceback(tostring(message), 2)
end)
if not ok then error("[VoxelWars v20] " .. tostring(failure), 0) end