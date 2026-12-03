-- Run once after playing, not every frame. No automatic report writes in v20.
local env = type(getgenv) == "function" and getgenv() or getfenv(0)
local runtime = env.PVoxelWarsRuntime
assert(runtime and runtime.performance, "Launch voxel_wars_launcher.lua (v20) first")
local perf = runtime.performance
local lines = {"Voxel Wars v20; cumulative session snapshot", string.format(
    "Frames %d | FPS %.1f | worst frame %.1f ms | >50ms %d",
    perf.frames, perf.frames / math.max(perf.frameTime, 0.001), perf.worstFrame * 1000, perf.stalls)}
for _, section in ipairs({"callbacks", "phases"}) do
    lines[#lines + 1] = section
    for name, item in pairs(perf[section]) do
        lines[#lines + 1] = string.format("%s: avg %.3f ms | peak %.3f ms | calls %d",
            name, item.total / math.max(1, item.count) * 1000, item.peak * 1000, item.count)
    end
end
local report = table.concat(lines, "\n")
print("[VoxelPerf v20]\n" .. report)
if type(writefile) == "function" then writefile("voxel_wars_v20_perf_report.txt", report) end
