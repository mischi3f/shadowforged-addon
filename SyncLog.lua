-- Sync log: which guildmates' data reached you, and from whom. Covers the three ways guild data arrives:
--   * Companion (SFC2): a character's recipes passed on by any Companion (Recipes.lua calls SF.LogSync when a
--     received copy adds something; the sender can be a relay, so both the sender and the character are kept);
--   * OneForAll (OFAPR, officers only): a OneForAll user's recipe list (OneForAll.lua calls SF.LogSync);
--   * Guildo: Guildo keeps what it hears in GuildoDB. Its messages aren't documented, so instead the Companion looks
--     at GuildoDB once a minute (out of combat) and notes characters whose professions, recipes, main or profile got
--     a newer time. Guildo doesn't record who passed a copy on, so those entries have no sender.
-- Only new information is logged (a list that adds nothing isn't). Each entry is a name, a time, where it came from
-- and what changed: never location, gear, bags or gold. The last 100 entries are kept (ShadowforgedDB.syncLog).
-- "Note in my chat" (off by default, /sfi syncchat) prints a short line in your own chat window only, at most once a
-- minute, summing up what arrived in between. Nothing is ever sent to guild chat.
local ADDON, SF = ...

local MAX_ENTRIES = 100
local JOIN_WITHIN = 120        -- the same sender, character and source within this many seconds share one entry
local NOTE_GAP = 60            -- seconds between chat notes
local NOTE_GATHER = 8          -- wait this long after the first new entry, so one note sums up a burst
local GUILDO_EVERY = 60        -- seconds between looks at GuildoDB
local SOURCES = { SFC2 = "Companion", OFA = "OneForAll", Guildo = "Guildo" }

local function Now()
    return math.floor((GetServerTime and GetServerTime()) or time())
end

local function Log()
    local db = SF.DB()
    if not db then return nil end
    if type(db.syncLog) ~= "table" then db.syncLog = {} end
    return db.syncLog
end

local pending = { n = 0, recipes = 0, senders = {}, first = nil }
local noteAt, lastNote = nil, -1e9

-- source: "SFC2", "OFA" or "Guildo"; sender: who sent it (nil if unknown); char: whose data; prof: profession name
-- (optional); added: new recipes (0 if the copy only had newer skill levels or professions); what: other text.
function SF.LogSync(source, sender, char, prof, added, what)
    local log = Log()
    if not log or not SOURCES[source] or type(char) ~= "string" then return end
    sender = sender and SF.Short(sender) or nil
    char = SF.Short(char)
    if sender and SF.Key(sender) == SF.Key(char) then sender = nil end      -- they sent their own: no "via"
    added = tonumber(added) or 0
    local t = Now()
    local last = log[#log]
    if last and last.src == source and last.who == char and last.from == sender and t - (last.t or 0) <= JOIN_WITHIN then
        last.t, last.n = t, (last.n or 0) + added
        if prof and not (last.p or ""):find(prof, 1, true) then
            last.p = last.p and (last.p .. ", " .. prof) or prof
        end
        if what and not (last.w or ""):find(what, 1, true) then last.w = last.w and (last.w .. ", " .. what) or what end
    else
        log[#log + 1] = { t = t, src = source, from = sender, who = char, p = prof, n = added, w = what }
        while #log > MAX_ENTRIES do table.remove(log, 1) end
    end
    local db = SF.DB()
    if db.options and db.options.syncChat then
        pending.n = pending.n + 1
        pending.recipes = pending.recipes + added
        pending.senders[sender or char] = true
        pending.one = pending.n == 1 and { source, sender, char, prof, added, what } or nil
        noteAt = noteAt or math.max(GetTime() + NOTE_GATHER, lastNote + NOTE_GAP)
    end
    if SF.RefreshSyncLog then SF.RefreshSyncLog() end
end

-- One line describing an entry (also used for the chat note)
function SF.SyncLine(e)
    local bits = {}
    if (e.n or 0) > 0 then
        bits[#bits + 1] = ("%d new recipe%s"):format(e.n, e.n == 1 and "" or "s") .. (e.p and (" (" .. e.p .. ")") or "")
    elseif e.p then
        bits[#bits + 1] = e.p .. " updated"
    end
    if e.w then bits[#bits + 1] = e.w end
    if #bits == 0 then bits[1] = "updated" end
    return ("%s: %s%s"):format(e.who, table.concat(bits, "; "),
        e.from and (" |cff9d9d9dvia " .. e.from .. "|r") or "")
end

local function Note()
    noteAt = nil
    if pending.n == 0 then return end
    local db = SF.DB()
    if db and db.options and db.options.syncChat and not SF.dormant then
        local text
        if pending.one then
            local o = pending.one
            text = ("Sync (%s): %s"):format(SOURCES[o[1]], SF.SyncLine({ who = SF.Short(o[3]), from = o[2] and SF.Short(o[2]),
                p = o[4], n = o[5], w = o[6] }))
        else
            local who = 0
            for _ in pairs(pending.senders) do who = who + 1 end
            text = ("Sync: %d update%s from %d guildmate%s%s. /sfi synclog to see them."):format(pending.n,
                pending.n == 1 and "" or "s", who, who == 1 and "" or "s",
                pending.recipes > 0 and (", %d new recipes"):format(pending.recipes) or "")
        end
        SF.Print(text)
        lastNote = GetTime()
    end
    pending.n, pending.recipes, pending.one = 0, 0, nil
    wipe(pending.senders)
end

-- ---------------------------------------------------------------- Guildo: newer times in GuildoDB
local guildoSeen          -- key -> { part -> time } from the last look (nil until the first look this session)
local guildoAt
local PARTS = { profs = "professions", recipes = "recipes", main = "main", profile = "profile" }

local function OwnKeys()
    local own = {}
    local me = UnitName and UnitName("player")
    if me then own[SF.Key(me)] = true end
    local rdb = SF.RecipeDB and SF.RecipeDB()
    for key, rec in pairs(rdb and rdb.chars or {}) do
        if type(rec) == "table" and rec.own then own[key] = true end
    end
    return own
end

local function LookAtGuildo()
    local guilds = type(GuildoDB) == "table" and GuildoDB.guilds
    local guild = IsInGuild and IsInGuild() and GetGuildInfo and GetGuildInfo("player")
    if type(guilds) ~= "table" or not guild then return end
    local want, now = guild:lower(), {}
    for gkey, g in pairs(guilds) do
        if type(gkey) == "string" and gkey:gsub("%-.*$", ""):lower() == want and type(g) == "table"
            and type(g.entries) == "table" then
            for name, e in pairs(g.entries) do
                if type(name) == "string" and type(e) == "table" then
                    local short = SF.Short(name)
                    if short and short ~= "" then
                        local k = SF.Key(short)
                        local c = now[k] or { name = short }
                        now[k] = c
                        for part in pairs(PARTS) do
                            local p = e[part]
                            local t = type(p) == "table" and tonumber(p.t) or nil
                            if t and t > (c[part] or 0) then c[part] = t end
                        end
                    end
                end
            end
        end
    end
    if guildoSeen then
        local own = OwnKeys()
        for k, c in pairs(now) do
            if not own[k] then
                local before, changed = guildoSeen[k], {}
                for part, label in pairs(PARTS) do
                    if c[part] and c[part] > (before and before[part] or 0) then changed[#changed + 1] = label end
                end
                if #changed > 0 then
                    table.sort(changed)
                    SF.LogSync("Guildo", nil, c.name, nil, 0, (before and "newer " or "new: ") .. table.concat(changed, ", "))
                end
            end
        end
    end
    guildoSeen = now
end

function SF.SyncLogTick()
    local t = GetTime()
    if noteAt and t >= noteAt then Note() end
    if not guildoAt then guildoAt = t + 5 end            -- first look soon after login: what Guildo already held
    if t >= guildoAt and not (InCombatLockdown and InCombatLockdown()) then
        guildoAt = t + GUILDO_EVERY
        if type(GuildoDB) == "table" then pcall(LookAtGuildo) end
    end
end

-- ---------------------------------------------------------------- /sfi synclog, /sfi syncchat
function SF.SyncChatToggle(on)
    local db = SF.DB()
    if not db then return end
    if on == nil then on = not db.options.syncChat end
    db.options.syncChat = on and true or nil
    SF.Print(on and "A short note goes in your own chat window when guildmates' data reaches you (at most once a minute; never guild chat)."
        or "No more sync notes in chat. The Sync log in the Companion window still lists them.")
    if SF.RefreshSyncLog then SF.RefreshSyncLog() end
end

function SF.SyncLogCommand()
    if SF.ShowSyncLog then SF.ShowSyncLog() return end
    local log = Log() or {}
    if #log == 0 then SF.Print("Nothing has synced to you yet.") return end
    for i = math.max(1, #log - 9), #log do
        local e = log[i]
        SF.Print(("%s %s: %s"):format(date and date("%b %d %H:%M", e.t) or "", SOURCES[e.src] or "?", SF.SyncLine(e)))
    end
end

SF.SYNC_SOURCES = SOURCES
