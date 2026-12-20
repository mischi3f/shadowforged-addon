-- Crafters from OneForAll: guild members running the OneForAll - Forever addon share the recipes they know with
-- each other over the guild channel (prefix "OFAPR"). The Companion uses that too, for the crafter directory:
--   * if OneForAll is installed, the recipes it has saved for this guild (OneForAllDB.guildRecipes[guild]);
--   * officers' Companions also listen on OFAPR themselves, so OneForAll isn't needed to hear them, and keep what
--     they hear in ShadowforgedDB.ofa. A little after an officer logs in, the Companion says hello on OFAPR the way
--     OneForAll does at login, so OneForAll users who are online send their lists (OneForAll answers a hello at
--     most once every 20 seconds, the same as when another OneForAll user logs in).
-- OneForAll only shares recipe spell ids per profession: no skill levels, gear, bags, gold or location. Its map
-- sharing (prefix OFAMap etc.) is never read.
-- These recipes are only ever added to a character's (Crafts.lua merges them like the Companion's own). Their
-- time is left at 0, so on shadowforged.gg they add recipes but never replace a character's newer Guildo or
-- Companion copy (which holds skill levels).
--
-- OneForAll's guild messages (fields split by tabs; recipe ids in base 36):
--   "H\t<session>"                        hello: online OneForAll users answer by sending their lists
--   "P\t<prof>,<prof>,..."                the sender's professions (drop the others)
--   "B\t<prof>\t#<n>.<tid>"               a full list for <prof> follows in n "D" packets (n = 0: empty list)
--   "D\t<prof>\t#<i>.<tid>,<id>,<id>..."  packet i of transfer tid
--   "D\t<prof>\t<id>,<id>,..."            OneForAll 6.0: ids to add (no transfer)
local ADDON, SF = ...

local PREFIX = "OFAPR"
local HELLO_AFTER = 75         -- seconds after login (out of a battleground) before the hello
local TRANSFER_TIMEOUT = 15
local KEEP_DAYS = 120
local MAX_CHARS = 1500
local MAX_RECIPES = 800        -- per profession
local MAX_ID = 10000000        -- recipe spell ids on WoW Forever are around 1.2 million

-- OneForAll's profession names (English, from its own data) -> the Companion's
local PROFS = {
    Alchemy = "Alchemy", Blacksmithing = "Blacksmithing", Enchanting = "Enchanting", Engineering = "Engineering",
    Leatherworking = "Leatherworking", Tailoring = "Tailoring", Cooking = "Cooking", ["First Aid"] = "First Aid",
    FirstAid = "First Aid", Mining = "Mining", Jewelcrafting = "Jewelcrafting", Inscription = "Inscription",
}

local helloAt, helloSent = nil, false
local buffers = {}             -- "key\tprof" -> { tid, need, got, have = {}, set = {}, at }
local stats = { lists = 0 }

local function On()
    local db = SF.DB()
    return db and db.options and db.options.oneForAll ~= false and IsInGuild and IsInGuild() and not SF.dormant
end

local function Now()
    return math.floor((GetServerTime and GetServerTime()) or time())
end

local function GuildName()
    return IsInGuild and IsInGuild() and GetGuildInfo and GetGuildInfo("player") or nil
end

-- ShadowforgedDB.ofa[guild lower] = { [key] = { name, t, profs = { [prof] = { [spell id] = true } } } }
local function Store(create)
    local db, guild = SF.DB(), GuildName()
    if not (db and guild) then return nil end
    if create then db.ofa = db.ofa or {} end
    local g = db.ofa and guild:lower()
    if not g then return nil end
    if create and not db.ofa[g] then db.ofa[g] = {} end
    return db.ofa[g]
end

local function ValidId(id)
    return id and id >= 1 and id <= MAX_ID and id == math.floor(id)
end

local function Count(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
end

-- the stored entry for a sender, created when needed (nil if the name is junk or the store is full)
local function Entry(sender, create)
    local store = Store(create)
    local short, key = SF.RecipeName(SF.Short(sender))
    if not (store and key) then return nil end
    local e = store[key]
    if not e and create then
        if Count(store) >= MAX_CHARS then return nil end
        e = { name = short, profs = {} }
        store[key] = e
    end
    return e
end

local function Changed()
    stats.lists = stats.lists + 1
    if SF.ScheduleCraftsRebuild then SF.ScheduleCraftsRebuild() end
end

local function AddIds(set, text)
    local n = Count(set)
    local start = n
    for id in text:gmatch("[^,]+") do
        if n >= MAX_RECIPES then break end
        local sp = tonumber(id, 36)
        if ValidId(sp) and not set[sp] then set[sp] = true; n = n + 1 end
    end
    return n - start
end

-- sync log: only lists that add recipes are noted (OneForAll resends whole lists at every hello)
local function Logged(sender, prof, added)
    if added > 0 and SF.LogSync then SF.LogSync("OFA", nil, SF.Short(sender), prof, added) end
end

local function OnMessage(text, channel, sender)
    if channel ~= "GUILD" or type(text) ~= "string" or #text > 255 or not sender then return end
    if not SF.IsGuildOfficer() then return end
    if SF.SameName and UnitName and SF.SameName(sender, UnitName("player")) then return end
    local kind, prof, data = text:match("^(%a)\t?([^\t]*)\t?(.*)$")
    if kind == "P" then
        local e = Entry(sender, false)
        if not e then return end
        local has = {}
        for p in (prof or ""):gmatch("[^,]+") do if PROFS[p] then has[PROFS[p]] = true end end
        for p in pairs(e.profs) do if not has[p] then e.profs[p] = nil end end
        e.t = Now()
        return
    end
    if kind ~= "B" and kind ~= "D" then return end
    local p = PROFS[prof or ""]
    if not p then return end
    local _, key = SF.RecipeName(SF.Short(sender))
    if not key then return end
    local bk = key .. "\t" .. p
    if kind == "B" then
        local n, tid = data:match("^#(%d+)%.(%w+)")
        n = tonumber(n or "")
        if not n or n > 50 then return end
        if n == 0 then
            local e = Entry(sender, true)
            if e then e.profs[p] = nil; e.t = Now(); Changed() end
            buffers[bk] = nil
            return
        end
        buffers[bk] = { tid = tid, need = n, got = 0, have = {}, set = {}, at = GetTime() }
        return
    end
    -- "D"
    local i, tid, ids = data:match("^#(%d+)%.(%w+),(.*)$")
    i = tonumber(i or "")
    if i then
        local b = buffers[bk]
        if not (b and b.tid == tid) or i < 1 or i > b.need or b.have[i] then return end
        b.have[i] = true
        b.got = b.got + 1
        AddIds(b.set, ids)
        if b.got >= b.need then
            buffers[bk] = nil
            local e = Entry(sender, true)
            if e then
                local old, added = e.profs[p], 0
                for id in pairs(b.set) do if not (old and old[id]) then added = added + 1 end end
                e.profs[p] = b.set; e.t = Now(); Changed()
                Logged(sender, p, added)
            end
        end
    else
        local e = Entry(sender, true)                -- OneForAll 6.0: ids are only added
        if not e then return end
        e.profs[p] = e.profs[p] or {}
        local added = AddIds(e.profs[p], data)
        e.t = Now()
        Changed()
        Logged(sender, p, added)
    end
end

-- Characters for Crafts.lua, shaped like SF.CompanionCharacters: key -> { name, t = 0, profile, profs, recipeParts }
function SF.OneForAllCharacters(guildName)
    local out = {}
    if SF.DB() and SF.DB().options and SF.DB().options.oneForAll == false then return out end
    local want = (guildName or ""):lower()
    local function Add(name, t, profs)
        local short, key = SF.RecipeName(SF.Short(name))
        if not key or type(profs) ~= "table" then return end
        local c = out[key]
        for prof, set in pairs(profs) do
            local p = type(prof) == "string" and PROFS[prof]
            if p and type(set) == "table" then
                c = c or { name = short, t = 0, profs = { t = 0, data = {} }, recipeParts = {} }
                out[key] = c
                local part = c.recipeParts[p] or { t = 0, data = {} }
                c.recipeParts[p] = part
                part.t = math.max(part.t, tonumber(t) or 0)
                local n = Count(part.data)
                for id in pairs(set) do
                    id = tonumber(id)
                    if n >= MAX_RECIPES then break end
                    if ValidId(id) and not part.data[id] then part.data[id] = true; n = n + 1 end
                end
            end
        end
    end
    pcall(function()                                 -- OneForAll's own saved data, when it's installed
        local guilds = type(OneForAllDB) == "table" and OneForAllDB.guildRecipes
        if type(guilds) ~= "table" then return end
        for gname, members in pairs(guilds) do
            if type(gname) == "string" and gname:lower() == want and type(members) == "table" then
                for name, rec in pairs(members) do
                    if type(name) == "string" and type(rec) == "table" then
                        local profs = {}
                        for k, v in pairs(rec) do if PROFS[k] then profs[k] = v end end
                        Add(name, rec.t, profs)
                    end
                end
            end
        end
    end)
    local db = SF.DB()
    local store, keys = db and db.ofa and db.ofa[want] or {}, {}
    for key in pairs(store) do keys[#keys + 1] = key end     -- new lists can arrive while this pauses
    for _, key in ipairs(keys) do
        SF.Yield()
        local e = store[key]
        if type(e) == "table" then Add(e.name, e.t, e.profs) end
    end
    -- class and level from the guild roster, so these characters get their class colour on the site
    if next(out) and GetNumGuildMembers and GetGuildRosterInfo then
        for i = 1, GetNumGuildMembers() or 0 do
            local name, _, _, level, _, _, _, _, _, _, classFile = GetGuildRosterInfo(i)
            local c = name and out[SF.Key(name)]
            if c then c.profile = { t = 0, data = { class = classFile, level = level } } end
        end
    end
    return out
end

local function Prune()
    local db = SF.DB()
    if not (db and db.ofa) then return end
    local guild, now = (GuildName() or ""):lower(), Now()
    for g, store in pairs(db.ofa) do
        if type(store) ~= "table" or (guild ~= "" and g ~= guild) then
            db.ofa[g] = nil
        else
            for key, e in pairs(store) do
                if type(e) ~= "table" or type(e.profs) ~= "table" or now - (tonumber(e.t) or 0) > KEEP_DAYS * 86400 then
                    store[key] = nil
                end
            end
        end
    end
end

function SF.OneForAllLogin()
    if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
        pcall(C_ChatInfo.RegisterAddonMessagePrefix, PREFIX)
    elseif RegisterAddonMessagePrefix then
        pcall(RegisterAddonMessagePrefix, PREFIX)
    end
    if GuildName() then Prune() end
    if not helloSent then helloAt = GetTime() + HELLO_AFTER end
end

function SF.OneForAllEvent(prefix, text, channel, sender)
    if prefix == PREFIX and On() then OnMessage(text, channel, sender) end
end

function SF.OneForAllTick()
    local t = GetTime()
    for k, b in pairs(buffers) do
        if t - b.at > TRANSFER_TIMEOUT then buffers[k] = nil end
    end
    if helloAt and t >= helloAt then
        helloAt = nil
        -- OneForAll says hello itself at login, so only without it; officers only (nobody else uses the lists)
        if not On() or not SF.IsGuildOfficer() or type(OneForAllDB) == "table" then return end
        local send = C_ChatInfo and C_ChatInfo.SendAddonMessage or SendAddonMessage
        if send then
            helloSent = true
            pcall(send, PREFIX, ("H\tsf%06x"):format(math.random(0, 0xFFFFFF)), "GUILD")
        end
    end
end

-- /sfi oneforall [on|off]
function SF.OneForAllCommand(arg)
    local db = SF.DB()
    if not db then return end
    if arg == "off" or arg == "on" then
        db.options.oneForAll = arg == "on"
        SF.Print(arg == "on" and "Using recipes shared by OneForAll users is on."
            or "Using recipes shared by OneForAll users is off. /sfi oneforall on turns it back on.")
        return
    end
    local chars, recipes = 0, 0
    for _, c in pairs(SF.OneForAllCharacters(GuildName())) do
        chars = chars + 1
        for _, part in pairs(c.recipeParts) do recipes = recipes + Count(part.data) end
    end
    SF.Print(("OneForAll: %d characters with %d recipes known%s, %d lists heard this session.%s"):format(
        chars, recipes, type(OneForAllDB) == "table" and " (OneForAll is installed too)" or "", stats.lists,
        db.options.oneForAll == false and " Off (/sfi oneforall on)." or
        (SF.IsGuildOfficer() and "" or " Only officers collect these.")))
end
