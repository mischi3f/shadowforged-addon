-- Your own recipes: the Companion records this character's own professions and recipes when a profession window is
-- open (since 1.7.10 even when Guildo is loaded too: Guildo was losing professions, see Toros Barov 2026-12-06), and
-- shares them with every Companion in the guild, which pass them on until they reach an officer, whose uploader sends
-- them to Shadowbot's crafter directory (Crafts.lua merges them with Guildo's).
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
-- Sync (addon messages on the GUILD channel, prefix SFC2, paced like ChatThrottleLib so nobody is disconnected).
-- Every Companion keeps what it hears and passes it on (store and forward, like Guildo), so a recipe reaches an
-- officer even if its owner and the officer are never online together: A -> B -> officer.
--   "H"                              I just logged in: tell me what you hold
--   "V\t<key>=<stamp>,..."          what I hold (a little after login: everything; after a scan: what changed)
--   "W\t<key>=<stamp>,..."          I want these (I hold an older copy, or none)
--   "S\t<id>\t<key>\t<stamp>\t<n>"   a record follows in n pieces (whoever holds it answers; the owner first)
--   "D\t<id>\t<i>\t<part>"          piece i, compressed
-- Everyone online hears every answer, so one send serves them all. If someone holds a newer copy than one announced,
-- they announce theirs, so old copies catch up both ways.
local ADDON, SF = ...

local PREFIX = "SFC2"          -- SFC1 (1.7.9-1.7.12) only sent to officers by whisper; the two don't mix
local SEND_GAP = 0.35          -- seconds between our addon messages (about 700 bytes a second)
local MAX_QUEUE = 800          -- messages waiting to go out; more than that and new ones are dropped
local PART_SIZE = 230          -- characters of data in each "D" message (WoW's limit is 255 for the whole message)
local MAX_PARTS = 120          -- a record over ~27 KB compressed is refused
local TRANSFER_TIMEOUT = 90
local RESEND_AFTER = 120       -- the same copy of a character isn't sent again within this many seconds
local MAX_WANTS = 8            -- characters asked for at once
local ANNOUNCE_AFTER = 60      -- what we hold is announced this long after login (plus up to ANNOUNCE_SPREAD)
local ANNOUNCE_SPREAD = 60
local CHANGE_ANNOUNCE_AFTER = 20  -- after a profession window changed something, quiet this long, then announce it
local WANT_SPREAD = 5          -- answers are spread out so the same request isn't sent by everyone at once
local OFFER_SPREAD = 35        -- offers of other people's characters wait 5-40 s, so usually just one Companion makes each
local SEND_SPREAD = 4
local REBUILD_AFTER = 120      -- officers rebuild the crafters code this long after the last change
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
    return math.floor((GetServerTime and GetServerTime()) or time())   -- whole seconds: stamps go on the wire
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
-- A newer profession list drops professions the character no longer has. Returns true if anything changed, plus how
-- many recipes were new and in which professions (for the sync log).
local function Merge(into, from)
    local changed, added, addedIn = false, 0, nil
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
                        added = added + 1
                        addedIn = addedIn or {}
                        addedIn[prof] = true
                    elseif old and not old.r and type(r) == "table" and r.r then
                        have.list[id] = CleanRecipe(r); changed = true          -- now with reagents
                    end
                end
            end
        end
    end
    if changed then Stamp(into) end
    return changed, added, addedIn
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
    if same then        -- a new recipe is a change too: without a new time, others holding this copy wouldn't fetch it
        for id in pairs(list) do
            if not (have.list and have.list[id]) then same = false; break end
        end
    end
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
    local rec, profs, n = nil, {}, 0
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        n = n + 1
        if n % 100 == 0 then SF.Yield() end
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

local function Queue(text)
    if #outbox >= MAX_QUEUE then return false end
    outbox[#outbox + 1] = text
    return true
end

local function Pump()
    if #outbox == 0 then return end
    if _G.ChatThrottleLib then         -- it does its own pacing
        while #outbox > 0 do RawSend(table.remove(outbox, 1), "GUILD") end
        return
    end
    local t = GetTime()
    if t < sendAt then return end
    RawSend(table.remove(outbox, 1), "GUILD")
    sendAt = t + SEND_GAP
end

-- "V\t" / "W\t" lines listing key=stamp, split so each message fits.
local function QueueList(kind, entries)
    local cur = kind
    for _, e in ipairs(entries) do
        local item = e[1] .. "=" .. e[2]
        if #cur + #item + 1 > 250 then Queue(cur); cur = kind end
        cur = cur .. (cur == kind and "\t" or ",") .. item
    end
    if cur ~= kind then Queue(cur) end
end

-- ---------------------------------------------------------------- sync state
local transfers, nextId, hellos = {}, 0, {}
local heard = {}         -- key -> newest stamp anyone has announced or sent this session
local wants = {}         -- key -> { stamp, at = when to ask, asked = when we asked }
local sends = {}         -- key -> { at = when to send }      (cancelled if someone else starts sending it first)
local offers = {}        -- key -> when to announce our newer copy (cancelled if someone else announces one)
local sentAt = {}        -- key -> { stamp, at }               never the same copy twice within RESEND_AFTER
local stats = { received = 0, refused = 0, sent = 0 }
local rebuildAt, announceAt
local announceKeys = {}  -- own keys that changed, announced together

local function SyncOn()
    local db = SF.DB()
    return db and db.options and db.options.recipeSync ~= false and IsInGuild and IsInGuild() and not SF.dormant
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

local function Held(key)
    local rec = DB().chars[key]
    if type(rec) ~= "table" then return nil end
    local guild = (GuildName() or ""):lower()
    if (rec.guild or ""):lower() ~= guild then return nil end
    return rec
end

local function Shareable()
    local out = {}
    for key in pairs(DB().chars) do
        local rec = Held(key)
        if rec and (rec.s or 0) > 0 then out[#out + 1] = { key, rec.s } end
    end
    table.sort(out, function(a, b) return a[1] < b[1] end)
    return out
end

local function Heard(key, stamp)
    if stamp > (heard[key] or 0) then heard[key] = stamp end
end

-- Our own LibDeflate copy (Deflate.lua): it compresses a little each frame inside a background job.
local function Deflate()
    return SF.Deflate or (LibStub and LibStub("LibDeflate", true))
end

local function StartSend(key)
    local rec = Held(key)
    local LD = Deflate()
    if not (rec and LD) then return end
    -- The stamp that goes with this copy: the record can change while the compressing pauses between frames.
    local plain, stamp = Serialize(rec), rec.s
    local data = LD:EncodeForWoWAddonChannel(LD:CompressDeflate(plain, { level = SF.BULK or 5 }))
    local n = math.ceil(#data / PART_SIZE)
    if n > MAX_PARTS or #outbox + n + 1 > MAX_QUEUE then return end
    nextId = nextId % 9999 + 1
    Queue(table.concat({ "S", tostring(nextId), key, tostring(stamp), tostring(n) }, "\t"))
    for i = 1, n do
        Queue(table.concat({ "D", tostring(nextId), tostring(i), data:sub((i - 1) * PART_SIZE + 1, i * PART_SIZE) }, "\t"))
    end
    sentAt[key] = { stamp = stamp, at = GetTime() }
    stats.sent = stats.sent + 1
end

-- When to offer a character: our own right away, anyone else's after a random wait (someone else may do it first).
local function OfferAt(key, t)
    local rec = Held(key)
    if rec and rec.own then return t + 1 + math.random() * 2 end
    return t + 5 + math.random() * OFFER_SPREAD
end

local function Received(text, sender)
    local LD = Deflate()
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
    local changed, added, addedIn = Merge(have, rec)
    if changed then
        have.got = Now()
        stats.received = stats.received + 1
        if SF.LogSync then                        -- sync log: a few table writes, nothing heavy
            local profs
            if addedIn then
                profs = {}
                for p in pairs(addedIn) do profs[#profs + 1] = p end
                table.sort(profs)
                profs = table.concat(profs, ", ")
            end
            SF.LogSync("SFC2", sender, short, profs, added, added == 0 and "skill levels" or nil)
        end
        rebuildAt = GetTime() + REBUILD_AFTER       -- officers: rebuild the crafters code once things go quiet
    end
    Heard(key, tonumber(have.s) or 0)
    if wants[key] and (have.s or 0) >= wants[key].stamp then wants[key] = nil end
end

local function Entries(text)
    local out = {}
    for key, stamp in text:sub(3):gmatch("([^,=\t]+)=(%d+)") do
        local _, k = SF.RecipeName(key)
        stamp = tonumber(stamp)
        if k and stamp and stamp <= Now() + MAX_FUTURE then out[#out + 1] = { k, stamp } end
    end
    return out
end

local function OnMessage(text, channel, sender)
    if channel ~= "GUILD" or type(text) ~= "string" or not sender or SF.Key(sender) == Me() or not SyncOn() then return end
    local kind, t = text:sub(1, 1), GetTime()
    if kind == "H" then
        -- Someone just logged in and may hold nothing yet: offer everything we hold. Offers are spread out and each
        -- character is announced once (whoever is first), so this costs about one list, not one per Companion.
        local k = SF.Key(sender)
        if hellos[k] and t - hellos[k] < 300 then return end
        hellos[k] = t
        wipe(heard)
        for _, e in ipairs(Shareable()) do
            offers[e[1]] = offers[e[1]] or OfferAt(e[1], t)
        end
    elseif kind == "V" then
        -- Someone lists what they hold. Ask for newer copies; offer ours where we hold a newer one.
        for _, e in ipairs(Entries(text)) do
            local key, stamp = e[1], e[2]
            Heard(key, stamp)
            local rec = DB().chars[key]
            local mine = type(rec) == "table" and (rec.s or 0) or 0
            if stamp > mine and not (type(rec) == "table" and rec.own) then
                local w = wants[key]
                if not w or stamp > w.stamp then
                    wants[key] = { stamp = stamp, at = t + 1 + math.random() * WANT_SPREAD }
                end
            elseif mine > stamp and Held(key) then
                offers[key] = offers[key] or OfferAt(key, t)
            end
            if offers[key] and heard[key] >= mine then offers[key] = nil end
        end
    elseif kind == "W" then
        -- Someone wants these. Whoever holds a copy that new answers; the owner first, others a little later.
        for _, e in ipairs(Entries(text)) do
            local key, stamp = e[1], e[2]
            local w = wants[key]
            if w and w.stamp <= stamp then w.asked = t end   -- they asked for it: the answer reaches us too
            local rec = Held(key)
            local s = sentAt[key]
            if rec and (rec.s or 0) >= stamp and not sends[key]
                and not (s and s.stamp == rec.s and t - s.at < RESEND_AFTER) then
                sends[key] = { at = t + (rec.own and 0.2 or 1 + math.random() * SEND_SPREAD) }
            end
        end
    elseif kind == "S" then
        local id, key, stamp, n = text:match("^S\t(%d+)\t([^\t]+)\t(%d+)\t(%d+)$")
        stamp, n = tonumber(stamp), tonumber(n)
        local _, k = SF.RecipeName(key)
        if not (id and k and stamp and n and n >= 1 and n <= MAX_PARTS) then return end
        Heard(k, stamp)
        local rec = Held(k)
        if sends[k] and rec and stamp >= (rec.s or 0) then sends[k] = nil end    -- someone else is sending it
        if offers[k] and rec and stamp >= (rec.s or 0) then offers[k] = nil end
        local mine = rec and (rec.s or 0) or 0
        local open = 0
        for _ in pairs(transfers) do open = open + 1 end
        if stamp > mine and open < 20 then
            transfers[SF.Key(sender) .. "#" .. id] = { n = n, got = 0, parts = {}, at = t }
        end
    elseif kind == "D" then
        local id, i, part = text:match("^D\t(%d+)\t(%d+)\t(.*)$")
        i = tonumber(i)
        local tr = id and transfers[SF.Key(sender) .. "#" .. id]
        if not (tr and i and i >= 1 and i <= tr.n) then return end
        if not tr.parts[i] then tr.parts[i] = part; tr.got = tr.got + 1 end
        tr.at = t
        if tr.got == tr.n then
            transfers[SF.Key(sender) .. "#" .. id] = nil
            local data = table.concat(tr.parts)
            SF.Job("recipes-in " .. SF.Key(sender) .. "#" .. id, function() Received(data, sender) end)
        end
    end
end

-- ---------------------------------------------------------------- timers, events
local scanAt, scanKind, profAt

-- Officers: rebuild the crafters code once things go quiet (OneForAll.lua calls this after a new list).
function SF.ScheduleCraftsRebuild()
    rebuildAt = GetTime() + REBUILD_AFTER
end

function SF.RecipesChanged()
    local _, key = SF.RecipeName(UnitName and UnitName("player"))
    if key then announceKeys[key] = true end
    announceAt = GetTime() + CHANGE_ANNOUNCE_AFTER
    rebuildAt = GetTime() + REBUILD_AFTER
end

local function SyncTick(t)
    if announceAt and t >= announceAt then
        announceAt = nil
        local list = {}
        if announceKeys.all then
            list = Shareable()
        else
            for key in pairs(announceKeys) do
                local rec = Held(key)
                if rec and (rec.s or 0) > 0 then list[#list + 1] = { key, rec.s } end
            end
            table.sort(list, function(a, b) return a[1] < b[1] end)
        end
        if announceKeys.all then Queue("H") end   -- after login: ask the others to offer what they hold
        wipe(announceKeys)
        for _, e in ipairs(list) do Heard(e[1], e[2]) end
        QueueList("V", list)
    end
    -- offers: announce our newer copies, unless someone already announced one as new
    local offer = {}
    for key, at in pairs(offers) do
        if t >= at then
            offers[key] = nil
            local rec = Held(key)
            if rec and (rec.s or 0) > (heard[key] or 0) then
                offer[#offer + 1] = { key, rec.s }
                Heard(key, rec.s)
            end
        end
    end
    if #offer > 0 then QueueList("V", offer) end
    -- wants: ask for a few at a time; skip what someone else asked for a moment ago
    local ask, waiting = {}, 0
    for _, w in pairs(wants) do if w.asked and t - w.asked < TRANSFER_TIMEOUT then waiting = waiting + 1 end end
    for key, w in pairs(wants) do
        if w.asked and t - w.asked >= TRANSFER_TIMEOUT then w.asked, w.tries = nil, (w.tries or 0) + 1 end
        if (w.tries or 0) >= 3 then
            wants[key] = nil                          -- nobody answered three times: wait for the next announcement
        elseif not w.asked and t >= w.at and waiting + #ask < MAX_WANTS then
            ask[#ask + 1] = { key, w.stamp }
            w.asked = t
        end
    end
    if #ask > 0 then QueueList("W", ask) end
    -- sends
    for key, s in pairs(sends) do
        if t >= s.at then
            sends[key] = nil
            SF.Job("recipes-out " .. key, function() StartSend(key) end)
        end
    end
    for k, tr in pairs(transfers) do
        if t - tr.at > TRANSFER_TIMEOUT then transfers[k] = nil end
    end
end

function SF.RecipesTick()
    if not SF.DB() then return end
    local t = GetTime()
    if scanAt and t >= scanAt then scanAt = nil; SF.ScanProfessionWindow(scanKind) end
    if profAt and t >= profAt and not (InCombatLockdown and InCombatLockdown()) then
        profAt = nil
        SF.ReadOwnProfessions()
    end
    if SyncOn() then SyncTick(t) end
    if SF.OneForAllTick then SF.OneForAllTick() end
    -- On a flight path nobody notices a short freeze, so a waiting rebuild happens right away there.
    local flying = UnitOnTaxi and UnitOnTaxi("player")
    if rebuildAt and (t >= rebuildAt or flying) and not (InCombatLockdown and InCombatLockdown()) then
        rebuildAt = nil
        if SF.IsGuildOfficer() and SF.QueueCrafts then SF.QueueCrafts() end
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
    announceKeys.all = true                      -- a little after login: everything we hold
    announceAt = GetTime() + ANNOUNCE_AFTER + math.random() * ANNOUNCE_SPREAD
    if SF.OneForAllLogin then SF.OneForAllLogin() end
end

function SF.RecipesEvent(event, ...)
    if event == "CHAT_MSG_ADDON" then
        local prefix, text, channel, sender = ...
        if prefix == PREFIX then OnMessage(text, channel, sender)
        elseif SF.OneForAllEvent then SF.OneForAllEvent(prefix, text, channel, sender) end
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
    local n = 0
    for _, rec in pairs(store.chars) do if type(rec) == "table" and not rec.own then n = n + 1 end end
    SF.Print(("Recipes from guildmates: %d characters held (%d updates received, %d sent this session).%s"):format(
        n, stats.received, stats.sent, SyncOn() and "" or " Sharing is off (/sfi recipesync)."))
end
