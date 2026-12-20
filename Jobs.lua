-- Background jobs: heavy work (building the crafters, guild history, roster and bank codes, compressing recipes for
-- sharing) runs a few milliseconds per frame instead of all at once. Before 1.7.17 the crafters export compressed
-- 100-200 KB in a single frame, a one-off freeze of about 0.2 s that addon profilers showed as the Companion's spike.
--
-- SF.Job(name, fn) queues fn. Jobs run one after another from the addon's OnUpdate, so they wait out combat,
-- battlegrounds and arenas (SF.dormant) like the rest of the background work. Long loops call SF.Yield(), which
-- pauses the job once this frame's share is used up and does nothing when the code isn't running as a job (slash
-- commands and tests call the same functions directly and get the result straight away).
-- Lua 5.1 can't pause inside pcall, so code that may pause uses SF.PCall instead.
local ADDON, SF = ...

local BUDGET = 3               -- milliseconds of background work per frame (a frame at 60 fps is 16.7 ms)

local jobs = {}                -- { name, fn, co } in the order they run
local inJob, sliceStart = false, 0

local function Clock()
    if debugprofilestop then return debugprofilestop() end
    return (GetTime and GetTime() or 0) * 1000
end

-- Pause here if this frame's share is used up (only inside a job).
function SF.Yield()
    if inJob and Clock() - sliceStart >= BUDGET then coroutine.yield() end
end

-- pcall that lets fn pause.
function SF.PCall(fn, ...)
    if not inJob then return pcall(fn, ...) end
    local co = coroutine.create(fn)
    local r = { coroutine.resume(co, ...) }
    while coroutine.status(co) == "suspended" do
        coroutine.yield()
        r = { coroutine.resume(co) }
    end
    return unpack(r)
end

-- Queue a job. If one with the same name is still waiting, it already covers this. If one is running, it runs again
-- afterwards (its data may have changed while it was half done).
function SF.Job(name, fn)
    for _, j in ipairs(jobs) do
        if j.name == name and not j.co then return end
    end
    jobs[#jobs + 1] = { name = name, fn = fn }
end

function SF.JobQueued(name)
    for _, j in ipairs(jobs) do if j.name == name then return true end end
    return false
end

function SF.JobCount() return #jobs end

-- One frame's share of work. Called from Core.lua's OnUpdate (which stops in battlegrounds and arenas).
function SF.JobsTick()
    if #jobs == 0 or (InCombatLockdown and InCombatLockdown()) then return end
    sliceStart = Clock()
    while jobs[1] and Clock() - sliceStart < BUDGET do
        local j = jobs[1]
        j.co = j.co or coroutine.create(j.fn)
        inJob = true
        local ok, err = coroutine.resume(j.co)
        inJob = false
        if not ok then
            table.remove(jobs, 1)
            if SF.Report then SF.Report(("%s: %s"):format(j.name, tostring(err))) end
        elseif coroutine.status(j.co) == "dead" then
            table.remove(jobs, 1)
            if SF.Changed then SF.Changed() end         -- the window shows "Reading..." etc. until the job is done
        end
    end
end

-- The compressor pauses through SF.Yield too (Deflate.lua, our own copy of LibDeflate).
if SF.Deflate then SF.Deflate:SetPause(SF.Yield) end
