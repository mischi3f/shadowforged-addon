-- Your own recipes: the Companion records this character's own professions and recipes when a profession window is
-- open (since 1.7.10 even when Guildo is loaded too: Guildo was losing professions, see Toros Barov 2026-12-06), and shares them with guild officers who run the Companion, so they reach
-- Shadowbot's crafter directory through the officers' uploader (Crafts.lua merges them with Guildo's).
--
-- Only professions, skill levels and recipes (with their reagents) are recorded or sent: never bags, bank, gold,
-- gear or location.
--
-- Rules learned from Guildo's data (2026-12): one key per character ("first last", no realm, no "-" suffixes, ever);
-- a scan only ever adds recipes, so a window with collapsed headers or a filter can't wipe the rest; each profession
-- keeps its own time, so a newer copy that holds one profession never hides another; times come from the server
-- clock and anything dated in the future is pulled back to now; names, professions, ids and sizes are checked before
-- anything is stored; a character's own copy is never overwritten by what someone else sends; old copies are pruned.
--
-- Sync (addon messages, prefix SFC1, paced like ChatThrottleLib so the chat server never disconnects anyone):
--   officer login:        GUILD   "H"                          who has recipes?
--   anyone, in reply:     WHISPER "V\t<key>=<stamp>,..."       what I can share (members: own characters;
--                                                              officers: everything they hold)
--   member login / scan:  GUILD   "V\t<key>=<stamp>,..."       my characters changed
--   officer:              WHISPER "W\t<key>"                   send me that character
--   holder:               WHISPER "D\t<id>\t<i>\t<n>\t<part>"  the record, compressed, in pieces
local ADDON, SF = ...

local PREFIX = "SFC1"
local SEND_GAP = 0.35          -- seconds between our addon messages (about 700 bytes a second)
local MAX_QUEUE = 600          -- messages waiting to go out; more than that and new ones are dropped
local PART_SIZE = 230          -- characters of data in each "D" message (WoW's limit is 255 for the whole message)
local MAX_PARTS = 120          -- a record over ~27 KB compressed is refused
local TRANSFER_TIMEOUT = 120
local HELLO_AFTER = 60         -- officers ask a minute after login
local HELLO_EVERY = 1800       -- and again every half hour they're online
local ANNOUNCE_AFTER = 90      -- members say what they have this long after login, or this long after a scan
local REPLY_SPREAD = 10        -- replies to "H" are spread over this many seconds so they don't all arrive at once
local KEEP_DAYS = 120          -- someone else's copy that hasn't changed in this long is dropped
local MAX_CHARS = 1500
local MAX_RECIPES = 800        -- per profession
local MAX_FUTURE = 300         -- seconds of clock difference forgiven before a time counts as "in the future"

SF.PROFESSIONS = {
    Alchemy = true, Blacksmithing = true, Enchanting = true, Engineering = true, Herbalism = true,
    Leatherworking = true, Mining = true, Skinning = true, Tailoring = true, Jewelcrafting = true,
    Inscription = true, Cooking = true, ["First Aid"] = true, Fishing = true,
}
local SMELTING = { Smelting = "Mining" }  -- the Mining window is called Smelting on some clients

local function Now()
    return (GetServerTime and GetServerTime()) or time()
end

-- One canonical key per character. Names are 1-3 words of letters (with ' or -inside words); anything else is junk.
function SF.RecipeName(name)
    if type(name) ~= "string" then return nil end
    local short = SF.Short(name:gsub("%-+$", ""))
    if not short or short == "" or #short > 40 or short:find("[%c%d\t,=|]") then return nil end
    local _, words = short:gsub("%S+", "")
    if words > 3 then return nil end
    return short, short:lower()
end

local function DB()
    local db = SF.DB()
    if not db then return nil end
    db.recipes = type(db.recipes) == "table" and db.recipes or {}
    db.recipes.chars = type(db.recipes.chars) == "table" and db.recipes.chars or {}
    return db.recipes
end
SF.RecipeDB = DB

local function GuildoLoaded()
    local loaded = (C_AddOns and C_AddOns.IsAddOnLoaded) or IsAddOnLoaded
    if not loaded then return false end
    local ok, yes = pcall(loaded, "Guildo")
    return ok and yes and true or false
end
SF.GuildoLoaded = GuildoLoaded

local function GuildName()
    return (IsInGuild and IsInGuild() and GetGuildInfo and GetGuildInfo("player")) or nil
end

-- ---------------------------------------------------------------- records
-- record = { name, guild, class, level, pt = time the profession list was read, s = stamp (newest change),
--            own = true for characters on this account, from = who sent it,
--            profs = { [profession] = { skill = n, max = n, t = time, list = { [spell id] = { o = item, r = {...} } } } } }

local function Stamp(rec)
    local s = tonumber(rec.pt) or 0
    for _, p in pairs(rec.profs or {}) do s = math.max(s, tonumber(p.t) or 0) end
    rec.s = s
    return s
end

local function CleanRecipe(r)
    local o = type(r) == "table" and tonumber(r.o) or nil
    if o and (o < 1 or o > 9999999 or o % 1 ~= 0) then o = nil end
    local out = { o = o }
    local rr = type(r) == "table" and type(r.r) == "table" and r.r or {}
    local reagents = {}
    for i = 1, 16, 2 do
        local item, count = tonumber(rr[i]), tonumber(rr[i + 1])
        if not item then break end
        if item >= 1 and item <= 9999999 and item % 1 == 0 and count and count >= 1 and count <= 1000 then
            reagents[#reagents + 1], reagents[#reagents + 2] = item, math.floor(count)
        end
    end
    if #reagents > 0 then out.r = reagents end
    return out
end

-- Adds what `from` knows to `into` (both records). Recipes are only ever added. Skill levels come from the newer copy.
-- A newer profession list drops professions the character no longer has. Returns true if anything changed.
local function Merge(into, from)
    local changed = false
    into.profs = into.profs or {}
    local now = Now()
    local pt = math.min(tonumber(from.pt) or 0, now)
    if pt > (tonumber(into.pt) or 0) then
        if type(from.profs) == "table" and next(from.profs) ~= nil and from.full then
            for prof in pairs(into.profs) do
                if not from.profs[prof] then into.profs[prof] = nil; changed = true end
            end
        end
        into.pt = pt
        if from.class and from.class ~= "" then into.class = from.class end
        if tonumber(from.level) then into.level = tonumber(from.level) end
        changed = true
    end
    for prof, p in pairs(from.profs or {}) do
        if SF.PROFESSIONS[prof] and type(p) == "table" then
            local have = into.profs[prof]
            local t = math.min(tonumber(p.t) or 0, now)
            if not have then
                have = { skill = 0, max = 0, t = 0, list = {} }
                into.profs[prof] = have
                changed = true
            end
            have.list = type(have.list) == "table" and have.list or {}
            if t > (tonumber(have.t) or 0) then
                have.skill, have.max, have.t = tonumber(p.skill) or have.skill, tonumber(p.max) or have.max, t
                changed = true
            end
            local n = 0
            for _ in pairs(have.list) do n = n + 1 end
            for id, r in pairs(type(p.list) == "table" and p.list or {}) do
                id = tonumber(id)
                if id and id >= 1 and id <= 9999999 and id % 1 == 0 then
                    local old = have.list[id]
                    if not old and n < MAX_RECIPES then
                        have.list[id] = CleanRecipe(r); n = n + 1; changed = true
                    elseif old and not old.r and type(r) == "table" and r.r then
                        have.list[id] = CleanRecipe(r); changed = true          -- now with reagents
                    end
                end
            end
        end
    end
    if changed then Stamp(into) end
    return changed
end
SF.MergeRecipes = Merge

-- ---------------------------------------------------------------- reading your own professions
local function ItemId(link)
    return link and tonumber(link:match("item:(%d+)")) or nil
end

local function SpellId(link)
    return link and tonumber(link:match("enchant:(%d+)") or link:match("spell:(%d+)")) or nil
end

local function OwnRecord()
    local name = UnitName and UnitName("player")
    local short, key = SF.RecipeName(name)
    local store = DB()
    if not (short and store) then return nil end
    local rec = store.chars[key]
    if type(rec) ~= "table" then
        rec = { name = short, profs = {}, pt = 0, s = 0 }
        store.chars[key] = rec
    end
    rec.own, rec.from = true, nil       -- a copy someone sent us of this character becomes our own (its data is kept)
    rec.guild = GuildName() or rec.guild
    return rec, key
end

-- The character's professions and skill levels from the skill list (no window needed). full = the list was read.
local function SkillLines()
    local out, full = {}, false
    if GetNumSkillLines and GetSkillLineInfo then
        full = true
        for i = 1, GetNumSkillLines() do
            local name, header, expanded, rank, _, _, max = GetSkillLineInfo(i)
            if header and not expanded then full = false end      -- a collapsed section hides professions: not a full list
            if not header and name and SF.PROFESSIONS[name] then out[name] = { skill = rank, max = max } end
        end
    elseif GetProfessions and GetProfessionInfo then
        full = true
        for _, idx in pairs({ GetProfessions() }) do
            local name, _, rank, max = GetProfessionInfo(idx)
            if name and SF.PROFESSIONS[name] then out[name] = { skill = rank, max = max } end
        end
    end
    return out, full
end

-- Reads the profession list, class and level. Changes the stamp only if something changed.
function SF.ReadOwnProfessions()
    local rec = OwnRecord()
    if not rec then return end
    local lines, full = SkillLines()
    if not full then return end
    local now = Now()
    local snap = { pt = now, full = true, profs = {} }
    snap.class = UnitClass and select(2, UnitClass("player")) or nil
    snap.level = UnitLevel and UnitLevel("player") or nil
    for prof, l in pairs(lines) do
        local have = rec.profs[prof]
        local same = have and have.skill == l.skill and have.max == l.max
        snap.profs[prof] = { skill = l.skill, max = l.max, t = same and have.t or now }
    end
    local differs = rec.class ~= snap.class or rec.level ~= snap.level
    for prof in pairs(rec.profs) do if not lines[prof] then differs = true end end
    for prof, p in pairs(snap.profs) do if not rec.profs[prof] or p.t == now then differs = true end end
    if differs and Merge(rec, snap) then SF.RecipesChanged() end
end

local function Linked()
    for _, fn in ipairs({ IsTradeSkillLinked, IsTradeSkillGuild, IsNPCCrafting }) do
        if fn then
            local ok, yes = pcall(fn)
            if ok and yes then return true end
        end
    end
    if C_TradeSkillUI then
        for _, k in ipairs({ "IsTradeSkillLinked", "IsTradeSkillGuild", "IsNPCCrafting" }) do
            if C_TradeSkillUI[k] then
                local ok, yes = pcall(C_TradeSkillUI[k])
                if ok and yes then return true end
            end
        end
    end
    return false
end

-- Trade skill window (most professions).
local function ReadTradeSkill()
    if not (GetNumTradeSkills and GetTradeSkillLine and GetTradeSkillInfo) then return nil end
    local prof, rank, max = GetTradeSkillLine()
    prof = SMELTING[prof] or prof
    if not SF.PROFESSIONS[prof] then return nil end
    local list, skipped = {}, 0
    for i = 1, GetNumTradeSkills() do
        local name, kind = GetTradeSkillInfo(i)
        if name and kind ~= "header" and kind ~= "subheader" then
            local id = SpellId(GetTradeSkillRecipeLink and GetTradeSkillRecipeLink(i))
            if id then
                local r = {}
                for j = 1, (GetTradeSkillNumReagents and GetTradeSkillNumReagents(i) or 0) do
                    local item = ItemId(GetTradeSkillReagentItemLink and GetTradeSkillReagentItemLink(i, j))
                    local _, _, count = GetTradeSkillReagentInfo(i, j)
                    if item and count then r[#r + 1], r[#r + 2] = item, count end
                end
                list[id] = { o = ItemId(GetTradeSkillItemLink and GetTradeSkillItemLink(i)), r = r }
            else
                skipped = skipped + 1
            end
        end
    end
    return prof, rank, max, list, skipped
end

-- Craft window (Enchanting on older clients). Hunters' Beast Training uses it too and is ignored.
local function ReadCraft()
    if not (GetNumCrafts and GetCraftInfo) then return nil end
    local prof, rank, max
    if GetCraftDisplaySkillLine then prof, rank, max = GetCraftDisplaySkillLine() end
    if not prof and GetCraftSkillLine then prof, rank, max = GetCraftSkillLine(1) end
    if not SF.PROFESSIONS[prof] then return nil end
    local list, skipped = {}, 0
    for i = 1, GetNumCrafts() do
        local name, _, kind = GetCraftInfo(i)
        if name and kind ~= "header" then
            local link = (GetCraftRecipeLink and GetCraftRecipeLink(i)) or (GetCraftItemLink and GetCraftItemLink(i))
            local id = SpellId(link)
            if id then
                local r = {}
                for j = 1, (GetCraftNumReagents and GetCraftNumReagents(i) or 0) do
                    local item = ItemId(GetCraftReagentItemLink and GetCraftReagentItemLink(i, j))
                    local _, _, count = GetCraftReagentInfo(i, j)
                    if item and count then r[#r + 1], r[#r + 2] = item, count end
                end
                list[id] = { o = ItemId(link), r = r }
            else
                skipped = skipped + 1
            end
        end
    end
    return prof, rank, max, list, skipped
end

-- Newer clients (C_TradeSkillUI).
local function ReadTradeSkillUI()
    local T = C_TradeSkillUI
    if not (T and T.GetAllRecipeIDs and T.GetRecipeInfo) then return nil end
    local prof, rank, max
    local info = T.GetBaseProfessionInfo and T.GetBaseProfessionInfo()
    if type(info) == "table" then prof, rank, max = info.professionName, info.skillLevel, info.maxSkillLevel end
    if not SF.PROFESSIONS[prof] then return nil end
    local list = {}
    for _, id in ipairs(T.GetAllRecipeIDs() or {}) do
        local r = T.GetRecipeInfo(id)
        if type(r) == "table" and r.learned then
            local o = T.GetRecipeItemLink and ItemId(T.GetRecipeItemLink(id))
            list[id] = { o = o }
        end
    end
    return prof, rank, max, list, 0
end

local lastScan = { skipped = 0 }

-- Reads whichever profession window is open into this character's record. kind = "trade" or "craft".
function SF.ScanProfessionWindow(kind)
    if Linked() then return end
    local rec = OwnRecord()
    if not rec then return end
    local ok, prof, rank, max, list, skipped
    if kind == "craft" then
        ok, prof, rank, max, list, skipped = pcall(ReadCraft)
    else
        ok, prof, rank, max, list, skipped = pcall(ReadTradeSkill)
        if ok and not prof then ok, prof, rank, max, list, skipped = pcall(ReadTradeSkillUI) end
    end
    if not ok or not prof or type(list) ~= "table" then return end
    local n = 0
    for _ in pairs(list) do n = n + 1 end
    lastScan = { prof = prof, count = n, skipped = skipped or 0 }
    local have = rec.profs[prof]
    local same = have and have.skill == rank and have.max == max
    local snap = { profs = { [prof] = { skill = rank, max = max, t = same and have.t or Now(), list = list } } }
    if Merge(rec, snap) then SF.RecipesChanged() end
end

-- ---------------------------------------------------------------- for Crafts.lua
-- Characters the Companion knows for this guild, shaped like SF.GuildoCharacters' entries.
function SF.CompanionCharacters(guildName)
    local out, store = {}, DB()
    if not store then return out end
    local want = (guildName or ""):lower()
    for key, rec in pairs(store.chars) do
        if type(rec) == "table" and (rec.guild or ""):lower() == want and type(rec.profs) == "table" then
            local profs, recipes, t = {}, {}, tonumber(rec.s) or 0
            for prof, p in pairs(rec.profs) do
                profs[#profs + 1] = { prof, 1, tonumber(p.skill) or 0, tonumber(p.max) or 0, t = tonumber(p.t) or 0 }
                if next(p.list or {}) then recipes[prof] = { t = tonumber(p.t) or 0, data = p.list } end
            end
            if #profs > 0 then
                table.sort(profs, function(a, b) return a[1] < b[1] end)
                out[key] = {
                    name = rec.name, t = t,
                    profile = { t = tonumber(rec.pt) or 0, data = { class = rec.class, level = rec.level } },
                    profs = { t = t, data = profs }, recipeParts = recipes,
                }
            end
        end
    end
    return out
end

-- ---------------------------------------------------------------- serialising one record for the wire
--   "R\t<name>\t<class>\t<level>\t<pt>\t<full 0/1>"
--   "P\t<profession>\t<skill>\t<max>\t<t>"
--   "<profession index>\t<spell id>\t<item id>\t<item>:<count>,..."     one line per recipe
local function Serialize(rec)
    local lines = { table.concat({ "R", rec.name, rec.class or "", tostring(rec.level or ""), tostring(rec.pt or 0),
        rec.pt and rec.pt > 0 and "1" or "0" }, "\t") }
    local idx = 0
    for prof, p in pairs(rec.profs or {}) do
        idx = idx + 1
        lines[#lines + 1] = table.concat({ "P", prof, tostring(p.skill or 0), tostring(p.max or 0), tostring(p.t or 0) }, "\t")
        for id, r in pairs(p.list or {}) do
            local rr = {}
            local list = type(r) == "table" and r.r or {}
            for i = 1, #list - 1, 2 do rr[#rr + 1] = list[i] .. ":" .. list[i + 1] end
            lines[#lines + 1] = table.concat({ tostring(idx), tostring(id), tostring(r.o or ""), table.concat(rr, ",") }, "\t")
        end
    end
    return table.concat(lines, "\n")
end

local function Deserialize(text)
    if type(text) ~= "string" or #text > 200000 then return nil end
    local rec, profs = nil, {}
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        local f = {}
        for v in (line .. "\t"):gmatch("([^\t]*)\t") do f[#f + 1] = v end
        if f[1] == "R" and not rec then
            local short = SF.RecipeName(f[2])
            if not short then return nil end
            local class = (f[3] or ""):upper()
            rec = { name = short, class = class:match("^%u+$") and #class <= 12 and class or nil,
                    level = tonumber(f[4]), pt = tonumber(f[5]) or 0, full = f[6] == "1", profs = {} }
            if rec.level and (rec.level < 1 or rec.level > 100) then rec.level = nil end
        elseif f[1] == "P" and rec then
            if SF.PROFESSIONS[f[2]] then
                local p = { skill = math.max(0, math.min(tonumber(f[3]) or 0, 1000)),
                            max = math.max(0, math.min(tonumber(f[4]) or 0, 1000)), t = tonumber(f[5]) or 0, list = {} }
                rec.profs[f[2]] = p
                profs[#profs + 1] = p
            else
                profs[#profs + 1] = false            -- unknown profession: its recipes are skipped
            end
        elseif rec and tonumber(f[1]) then
            local p = profs[tonumber(f[1])]
            local id = tonumber(f[2])
            if p and id then
                local r = {}
                for item, count in (f[4] or ""):gmatch("(%d+):(%d+)") do r[#r + 1], r[#r + 2] = tonumber(item), tonumber(count) end
                p.list[id] = { o = tonumber(f[3]), r = r }
            end
        end
    end
    return rec
end
SF.SerializeRecipes, SF.DeserializeRecipes = Serialize, Deserialize

-- ---------------------------------------------------------------- sending, paced
local outbox, sendAt = {}, 0

local function RawSend(text, channel, target)
    local CTL = _G.ChatThrottleLib
    if CTL and CTL.SendAddonMessage then
        return pcall(CTL.SendAddonMessage, CTL, "BULK", PREFIX, text, channel, target)
    end
    local send = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
    if send then return pcall(send, PREFIX, text, channel, target) end
end

local function Queue(text, channel, target)
    if #outbox >= MAX_QUEUE then return false end
    outbox[#outbox + 1] = { text, channel, target }
    return true
end

local function Pump()
    if #outbox == 0 then return end
    if _G.ChatThrottleLib then         -- it does its own pacing
        while #outbox > 0 do local m = table.remove(outbox, 1); RawSend(m[1], m[2], m[3]) end
        return
    end
    local t = GetTime()
    if t < sendAt then return end
    local m = table.remove(outbox, 1)
    RawSend(m[1], m[2], m[3])
    sendAt = t + SEND_GAP
end

-- "V" lines listing key=stamp, split so each message fits.
local function QueueList(entries, channel, target)
    local cur = "V"
    for _, e in ipairs(entries) do
        local item = e[1] .. "=" .. e[2]
        if #cur + #item + 1 > 250 then Queue(cur, channel, target); cur = "V" end
        cur = cur .. (cur == "V" and "\t" or ",") .. item
    end
    if cur ~= "V" then Queue(cur, channel, target) end
end

local function Shareable(all)
    local out, store = {}, DB()
    local guild = (GuildName() or ""):lower()
    for key, rec in pairs(store and store.chars or {}) do
        if type(rec) == "table" and (all or rec.own) and (rec.guild or ""):lower() == guild and (rec.s or 0) > 0 then
            out[#out + 1] = { key, rec.s }
        end
    end
    table.sort(out, function(a, b) return a[1] < b[1] end)
    return out
end

-- ---------------------------------------------------------------- receiving
local transfers, wanted, lastHello, nextId = {}, {}, {}, 0
local stats = { received = 0, refused = 0 }

local function SyncOn()
    local db = SF.DB()
    return db and db.options and db.options.recipeSync ~= false and IsInGuild and IsInGuild()
end

local function Me()
    return SF.Key(UnitName("player") or "")
end

local function GuildKeys()
    local total = GetNumGuildMembers and GetNumGuildMembers() or 0
    if total == 0 then return nil end
    local out = {}
    for i = 1, total do
        local name = GetGuildRosterInfo(i)
        if name then out[SF.Key(name)] = true end
    end
    return next(out) and out or nil
end

local function FromGuildmate(sender, channel)
    if channel == "GUILD" then return true end
    local members = GuildKeys()
    return members ~= nil and members[SF.Key(sender)] == true
end

local function SendRecord(key, target)
    local rec = DB().chars[key]
    if type(rec) ~= "table" then return end
    local LD = LibStub and LibStub("LibDeflate", true)
    if not LD then return end
    local data = LD:EncodeForWoWAddonChannel(LD:CompressDeflate(Serialize(rec), { level = SF.BULK or 5 }))
    local n = math.ceil(#data / PART_SIZE)
    if n > MAX_PARTS or #outbox + n > MAX_QUEUE then return end
    nextId = nextId % 9999 + 1
    for i = 1, n do
        Queue(table.concat({ "D", tostring(nextId), tostring(i), tostring(n), data:sub((i - 1) * PART_SIZE + 1, i * PART_SIZE) }, "\t"),
            "WHISPER", target)
    end
end

local rebuildAt
local function Received(text, sender)
    local LD = LibStub and LibStub("LibDeflate", true)
    local raw = LD and LD:DecodeForWoWAddonChannel(text)
    local plain = raw and LD:DecompressDeflate(raw)
    local rec = plain and Deserialize(plain)
    if not rec then stats.refused = stats.refused + 1; return end
    local short, key = SF.RecipeName(rec.name)
    local store = DB()
    local have = store.chars[key]
    if type(have) == "table" and have.own then return end      -- never let someone else rewrite our own characters
    local members = GuildKeys()
    if members and not members[key] then stats.refused = stats.refused + 1; return end
    if type(have) ~= "table" then
        local count = 0
        for _ in pairs(store.chars) do count = count + 1 end
        if count >= MAX_CHARS then return end
        have = { name = short, profs = {}, pt = 0, s = 0 }
        store.chars[key] = have
    end
    have.guild = GuildName() or have.guild
    have.from = SF.Short(sender)
    if Merge(have, rec) then
        have.got = Now()
        stats.received = stats.received + 1
        rebuildAt = GetTime() + 120          -- rebuild the crafters code for the uploader once things go quiet
    end
    wanted[key] = nil
end

local function OnMessage(text, channel, sender)
    if type(text) ~= "string" or not sender or SF.Key(sender) == Me() or not SyncOn() then return end
    if not FromGuildmate(sender, channel) then return end
    local kind = text:sub(1, 1)
    local officer = SF.IsGuildOfficer()
    if kind == "H" and channel == "GUILD" then
        local k = SF.Key(sender)
        if lastHello[k] and GetTime() - lastHello[k] < 300 then return end
        lastHello[k] = GetTime()
        local list = Shareable(officer)
        if #list > 0 then
            local delay = math.random() * REPLY_SPREAD
            SF.recipeTimers = SF.recipeTimers or {}
            table.insert(SF.recipeTimers, { at = GetTime() + delay, fn = function() QueueList(list, "WHISPER", sender) end })
        end
    elseif kind == "V" and officer then
        local store = DB()
        for key, stamp in text:sub(3):gmatch("([^,=]+)=(%d+)") do
            stamp = tonumber(stamp)
            local short, k = SF.RecipeName(key)
            local have = k and store.chars[k]
            local mine = type(have) == "table" and have.own
            local w = k and wanted[k]
            if k and not mine and stamp <= Now() + MAX_FUTURE and stamp > (type(have) == "table" and tonumber(have.s) or 0)
                and not (w and w.stamp >= stamp and GetTime() - w.at < TRANSFER_TIMEOUT) then
                wanted[k] = { stamp = stamp, at = GetTime() }
                Queue("W\t" .. k, "WHISPER", sender)
            end
        end
    elseif kind == "W" and channel == "WHISPER" then
        local _, k = SF.RecipeName(text:sub(3))
        local rec = k and DB().chars[k]
        if type(rec) == "table" and (rec.own or officer) then SendRecord(k, sender) end
    elseif kind == "D" and channel == "WHISPER" and officer then
        local id, i, n, part = text:match("^D\t(%d+)\t(%d+)\t(%d+)\t(.*)$")
        i, n = tonumber(i), tonumber(n)
        if not (id and i and n and n <= MAX_PARTS and i >= 1 and i <= n) then return end
        local tk = SF.Key(sender) .. "#" .. id
        local tr = transfers[tk]
        if not tr then
            local open = 0
            for _ in pairs(transfers) do open = open + 1 end
            if open >= 10 then return end
            tr = { n = n, got = 0, parts = {}, at = GetTime() }
            transfers[tk] = tr
        end
        if tr.n ~= n then transfers[tk] = nil; return end
        if not tr.parts[i] then tr.parts[i] = part; tr.got = tr.got + 1 end
        tr.at = GetTime()
        if tr.got == n then
            transfers[tk] = nil
            Received(table.concat(tr.parts), sender)
        end
    end
end

-- ---------------------------------------------------------------- timers, events
local helloAt, announceAt, scanAt, scanKind, profAt

function SF.RecipesChanged()
    if not SF.IsGuildOfficer() then announceAt = GetTime() + ANNOUNCE_AFTER end
    rebuildAt = GetTime() + 120
end

function SF.RecipesTick()
    if not SF.DB() then return end
    local t = GetTime()
    if scanAt and t >= scanAt then scanAt = nil; SF.ScanProfessionWindow(scanKind) end
    if profAt and t >= profAt and not (InCombatLockdown and InCombatLockdown()) then
        profAt = nil
        SF.ReadOwnProfessions()
    end
    if SF.recipeTimers then
        for i = #SF.recipeTimers, 1, -1 do
            local tm = SF.recipeTimers[i]
            if t >= tm.at then table.remove(SF.recipeTimers, i); tm.fn() end
        end
    end
    if SyncOn() then
        if helloAt and t >= helloAt and SF.IsGuildOfficer() then
            helloAt = t + HELLO_EVERY
            Queue("H", "GUILD")
        end
        if announceAt and t >= announceAt then
            announceAt = nil
            if not SF.IsGuildOfficer() then QueueList(Shareable(false), "GUILD") end
        end
    end
    for k, tr in pairs(transfers) do
        if t - tr.at > TRANSFER_TIMEOUT then transfers[k] = nil end
    end
    -- On a flight path nobody notices a short freeze, so a waiting rebuild happens right away there.
    local flying = UnitOnTaxi and UnitOnTaxi("player")
    if rebuildAt and (t >= rebuildAt or flying) and not (InCombatLockdown and InCombatLockdown()) then
        rebuildAt = nil
        if SF.IsGuildOfficer() and SF.BuildCrafts then pcall(SF.BuildCrafts) end
    end
    Pump()
end

-- Someone else's copy that hasn't changed in KEEP_DAYS, or one from another guild, goes. Own characters stay.
local function Prune()
    local store = DB()
    if not store then return end
    local now, guild = Now(), GuildName()
    for key, rec in pairs(store.chars) do
        local _, k = SF.RecipeName(type(rec) == "table" and rec.name or nil)
        if type(rec) ~= "table" or k ~= key then
            store.chars[key] = nil                                   -- junk key: never kept
        elseif not rec.own and ((guild and rec.guild and rec.guild:lower() ~= guild:lower())
            or now - (tonumber(rec.got) or tonumber(rec.s) or 0) > KEEP_DAYS * 86400) then
            store.chars[key] = nil
        else
            for _, p in pairs(rec.profs or {}) do
                if (tonumber(p.t) or 0) > now + MAX_FUTURE then p.t = now end
            end
            if (tonumber(rec.pt) or 0) > now + MAX_FUTURE then rec.pt = now end
            Stamp(rec)
        end
    end
end
SF.PruneRecipes = Prune

function SF.RecipesLogin()
    if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
        pcall(C_ChatInfo.RegisterAddonMessagePrefix, PREFIX)
    elseif RegisterAddonMessagePrefix then
        pcall(RegisterAddonMessagePrefix, PREFIX)
    end
    Prune()
    helloAt = GetTime() + HELLO_AFTER
    announceAt = GetTime() + ANNOUNCE_AFTER + math.random() * 30
end

function SF.RecipesEvent(event, ...)
    if event == "CHAT_MSG_ADDON" then
        local prefix, text, channel, sender = ...
        if prefix == PREFIX then OnMessage(text, channel, sender) end
    elseif event == "CRAFT_SHOW" or event == "CRAFT_UPDATE" then
        scanAt, scanKind = GetTime() + 0.5, "craft"
    elseif event == "SKILL_LINES_CHANGED" then      -- fires on every weapon skill-up too: read once, later, out of combat
        profAt = profAt or GetTime() + 5
    else -- TRADE_SKILL_SHOW / TRADE_SKILL_UPDATE / TRADE_SKILL_LIST_UPDATE
        scanAt, scanKind = GetTime() + 0.5, "trade"
    end
end

-- /sfi recipes
function SF.RecipesCommand()
    local store = DB()
    if not store then return end
    do
        local rec = OwnRecord()
        local parts = {}
        for prof, p in pairs(rec and rec.profs or {}) do
            local n = 0
            for _ in pairs(p.list or {}) do n = n + 1 end
            parts[#parts + 1] = ("%s %d (%d recipes)"):format(prof, p.skill or 0, n)
        end
        table.sort(parts)
        SF.Print(#parts > 0 and ("Your recipes: %s. Open each profession window once (and after learning new recipes) to update them.")
            :format(table.concat(parts, ", "))
            or "No professions recorded yet. Open each of your profession windows once and the Companion records the recipes.")
        if lastScan.skipped > 0 then
            SF.Print(("%d recipes in the %s window couldn't be read (no recipe link)."):format(lastScan.skipped, lastScan.prof or "last"))
        end
    end
    if SF.IsGuildOfficer() then
        local n = 0
        for _, rec in pairs(store.chars) do if type(rec) == "table" and not rec.own then n = n + 1 end end
        SF.Print(("Recipes from guildmates: %d characters (%d updates this session).%s"):format(n, stats.received,
            SyncOn() and "" or " Sharing is off (/sfi recipesync)."))
    end
end
