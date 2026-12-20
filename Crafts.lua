-- Crafters from Guildo: professions, recipes and mains that guild members share through the Guildo addon, for the
-- crafter directory on shadowforged.gg ("who can make Flask of the Titans?").
-- Guildo keeps everything it hears in GuildoDB. This reads only each character's main, class, level, professions and
-- known recipes. Gear, bags, gold, the bank ledger and locations are never read.
-- Guildo adds another "-" to a name every time it syncs ("Tzili Chaosstorm-----"), so the same character shows up
-- under many keys; the newest copy of each part wins. Realm suffixes ("-CAMWOWUS2Realm2PvP") are dropped too.
-- Members' own recipes recorded by the Companion (Recipes.lua, for players without Guildo) and the recipes
-- OneForAll users share (OneForAll.lua) are added in.
-- Officers only. Built a little after login (and after a guild roster export), saved in ShadowforgedDB.crafts, so the
-- uploader sends it. Big guilds are split into several codes so each fits the website's upload limit.
-- Payload: "G\t<guild>\t<newest change>\t<built by>" then
--          "C\t<name>\t<main>\t<class>\t<level>\t<changed>"           one per character
--          "P\t<name>\t<profession>\t<skill>\t<max>"
--          "S\t<name>\t<profession>\t<spell id>,<spell id>,..."       recipes the character knows
--          "N\t<spell id>\t<recipe name>\t<item id>"                   names for the recipes in this part
--          "R\t<spell id>\t<item id>:<count>,..."                    each recipe's reagents (from Guildo)
--          "I\t<item id>\t<item name>"                               reagent names the game has cached
local ADDON, SF = ...

local MAX_CODE = 55000         -- the website takes uploads up to 60,000 characters
local FORMAT = "c3"            -- bump when BuildCrafts output changes for the same data

local function Clean(text)
    return (tostring(text or ""):gsub("[\t\r\n,]+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function Newer(a, b)     -- the newer of two Guildo parts ({ t = time, data = ... })
    if type(b) ~= "table" then return a end
    if type(a) ~= "table" or (tonumber(b.t) or 0) > (tonumber(a.t) or 0) then return b end
    return a
end

-- Guildo's entries for this guild, one per character: key -> { name, main, profile, profs, recipes, t }
function SF.GuildoCharacters(guildName)
    local out = {}
    local ok = SF.PCall(function()
        local guilds = type(GuildoDB) == "table" and GuildoDB.guilds
        if type(guilds) ~= "table" then return end
        local want = (guildName or ""):lower()
        local found = {}
        for gkey, g in pairs(guilds) do
            if type(gkey) == "string" and gkey:gsub("%-.*$", ""):lower() == want and type(g) == "table"
                and type(g.entries) == "table" then
                found[#found + 1] = g.entries
            end
        end
        for _, entries in ipairs(found) do
            -- Guildo can add entries while this pauses between frames, so go through a list of the names.
            local names = {}
            for name in pairs(entries) do names[#names + 1] = name end
            for _, name in ipairs(names) do
                SF.Yield()
                local e = entries[name]
                do
                    local short = type(name) == "string" and SF.Short(name) or ""
                    if short ~= "" and type(e) == "table" then
                        local k = SF.Key(short)
                        local c = out[k] or { name = short }
                        out[k] = c
                        for _, part in ipairs({ "main", "profile", "profs" }) do
                            c[part] = Newer(c[part], e[part])
                        end
                        -- Recipes are merged per profession: a newer copy can hold only the profession whose
                        -- window was open when it synced, which used to hide the character's other recipes.
                        local r = e.recipes
                        if type(r) == "table" and type(r.data) == "table" then
                            local rt = tonumber(r.t) or 0
                            c.recipeParts = c.recipeParts or {}
                            for prof, list in pairs(r.data) do
                                local have = c.recipeParts[prof]
                                if type(prof) == "string" and type(list) == "table" and next(list) ~= nil
                                    and (not have or rt > have.t) then
                                    c.recipeParts[prof] = { t = rt, data = list }
                                end
                            end
                        end
                    end
                end
            end
        end
    end)
    if not ok then return {} end
    for _, c in pairs(out) do
        SF.Yield()
        if c.recipeParts then
            -- Only professions the character still has (from the newest profession list), when Guildo has one.
            local still
            local profs = type(c.profs) == "table" and type(c.profs.data) == "table" and c.profs.data or nil
            if profs then
                still = {}
                for _, row in pairs(profs) do
                    if type(row) == "table" and type(row[1]) == "string" then still[row[1]] = true end
                end
                if next(still) == nil then still = nil end
            end
            local data, rt = {}, 0
            for prof, part in pairs(c.recipeParts) do
                if not still or still[prof] then
                    data[prof] = part.data
                    rt = math.max(rt, part.t)
                end
            end
            c.recipes = { t = rt, data = data }
            c.recipeParts = nil
        end
        local t = 0
        for _, part in ipairs({ "main", "profile", "profs", "recipes" }) do
            t = math.max(t, type(c[part]) == "table" and tonumber(c[part].t) or 0)
        end
        c.t = t
    end
    return out
end

-- Adds the recipes guild members' Companions recorded (Recipes.lua) to Guildo's characters. Guildo's own tables are
-- never changed: merged recipe lists are new tables. Per profession, the newer skill level wins; recipes are combined.
function SF.MergeCompanionCrafts(found, companion)
    for k, cc in pairs(companion or {}) do
        SF.Yield()
        local c = found[k]
        if not c then
            c = { name = cc.name, profile = cc.profile, profs = cc.profs, recipes = { t = 0, data = {} }, t = cc.t }
            found[k] = c
        else
            local gp = type(c.profile) == "table" and c.profile or nil
            if cc.profile and cc.profile.data.class and (not gp or (cc.profile.t or 0) > (tonumber(gp.t) or 0)) then
                c.profile = cc.profile
            end
            local rows, gt = {}, type(c.profs) == "table" and tonumber(c.profs.t) or 0
            local byName = {}
            for _, row in pairs(type(c.profs) == "table" and type(c.profs.data) == "table" and c.profs.data or {}) do
                if type(row) == "table" and type(row[1]) == "string" then
                    rows[#rows + 1] = row; byName[row[1]] = #rows
                end
            end
            for _, row in ipairs(cc.profs.data) do
                local i = byName[row[1]]
                if not i then rows[#rows + 1] = row
                elseif (row.t or 0) > gt then rows[i] = row end
            end
            c.profs = { t = math.max(gt, cc.profs.t or 0), data = rows }
            c.t = math.max(tonumber(c.t) or 0, cc.t or 0)
            local old = type(c.recipes) == "table" and type(c.recipes.data) == "table" and c.recipes.data or {}
            local data = {}
            for prof, list in pairs(old) do data[prof] = list end
            c.recipes = { t = math.max(type(c.recipes) == "table" and tonumber(c.recipes.t) or 0, cc.t or 0), data = data }
        end
        for prof, part in pairs(cc.recipeParts or {}) do
            local have = c.recipes.data[prof]
            local list = {}
            for id, r in pairs(type(have) == "table" and have or {}) do list[id] = r end
            for id, r in pairs(part.data) do
                if list[id] == nil and list[tostring(id)] == nil then list[id] = r end
            end
            c.recipes.data[prof] = list
        end
    end
    return found
end

-- Character -> main, from Guildo (newest copy wins when Guildo has the same character more than once).
function SF.GuildoMains(guildName)
    local out = {}
    for k, c in pairs(SF.GuildoCharacters(guildName)) do
        local main = type(c.main) == "table" and c.main.data
        if type(main) == "string" and main ~= "" then
            local short = SF.Short(main)
            if short ~= "" and SF.Key(short) ~= k then out[k] = short end
        end
    end
    return out
end

local function SpellName(id)
    if C_Spell and C_Spell.GetSpellInfo then
        local ok, info = pcall(C_Spell.GetSpellInfo, id)
        if ok and type(info) == "table" and info.name then return info.name end
    end
    if GetSpellInfo then
        local ok, name = pcall(GetSpellInfo, id)
        if ok and name then return name end
    end
    return nil
end

local function ItemName(id)
    if not (id and GetItemInfo) then return nil end
    local ok, name = pcall(GetItemInfo, id)
    return ok and name or nil
end

-- Current guild members (key -> true), or nil if the game hasn't sent the roster.
local function GuildMembers()
    local total = GetNumGuildMembers and GetNumGuildMembers() or 0
    if total == 0 then return nil end
    local out = {}
    for i = 1, total do
        local name = GetGuildRosterInfo(i)
        if name then out[SF.Key(name)] = true end
    end
    return next(out) and out or nil
end

-- One character's lines, and the recipe ids it uses.
local function CharacterLines(c)
    local lines, spells = {}, {}
    local main = type(c.main) == "table" and type(c.main.data) == "string" and SF.Short(c.main.data) or ""
    if SF.Key(main) == SF.Key(c.name) then main = "" end
    local p = type(c.profile) == "table" and type(c.profile.data) == "table" and c.profile.data or {}
    lines[1] = table.concat({ "C", Clean(c.name), Clean(main), Clean(p.class), tostring(tonumber(p.level) or ""),
        tostring(c.t or 0) }, "\t")
    local profs = type(c.profs) == "table" and type(c.profs.data) == "table" and c.profs.data or {}
    for _, row in pairs(profs) do
        if type(row) == "table" and type(row[1]) == "string" and tonumber(row[3]) then
            lines[#lines + 1] = table.concat({ "P", Clean(c.name), Clean(row[1]), tostring(tonumber(row[3])),
                tostring(tonumber(row[4]) or "") }, "\t")
        end
    end
    local recipes = type(c.recipes) == "table" and type(c.recipes.data) == "table" and c.recipes.data or {}
    for prof, list in pairs(recipes) do
        if type(prof) == "string" and type(list) == "table" then
            local ids = {}
            for id, r in pairs(list) do
                id = tonumber(id)
                if id then
                    ids[#ids + 1] = id
                    local o = type(r) == "table" and tonumber(r.o) or nil
                    local reagents = {}      -- Guildo keeps them as { item, count, item, count, ... }
                    local rr = type(r) == "table" and type(r.r) == "table" and r.r or {}
                    for i = 1, 16, 2 do
                        local item, count = tonumber(rr[i]), tonumber(rr[i + 1]) or 1
                        if not item then break end
                        reagents[#reagents + 1] = item .. ":" .. count
                    end
                    if not spells[id] or o then spells[id] = { o = o, r = reagents } end
                end
            end
            if #ids > 0 then
                table.sort(ids)
                for i = 1, #ids do ids[i] = tostring(ids[i]) end
                lines[#lines + 1] = table.concat({ "S", Clean(c.name), Clean(prof), table.concat(ids, ",") }, "\t")
            end
        end
    end
    return lines, spells
end

local function BuildPart(head, chars)
    local lines = { table.concat({ "G", Clean(head.guild), tostring(head.newest), Clean(head.by) }, "\t") }
    local spells = {}
    for _, c in ipairs(chars) do
        SF.Yield()
        for _, l in ipairs(c.lines) do lines[#lines + 1] = l end
        for id, item in pairs(c.spells) do spells[id] = item end
    end
    local ids = {}
    for id in pairs(spells) do ids[#ids + 1] = id end
    table.sort(ids)
    local reagentIds = {}
    for n, id in ipairs(ids) do
        if n % 50 == 0 then SF.Yield() end
        local sp = spells[id]
        local item = sp.o
        local name = SpellName(id) or ItemName(item)
        if name then
            lines[#lines + 1] = table.concat({ "N", tostring(id), Clean(name), tostring(item or "") }, "\t")
            if #sp.r > 0 then
                lines[#lines + 1] = table.concat({ "R", tostring(id), table.concat(sp.r, ",") }, "\t")
                for _, r in ipairs(sp.r) do reagentIds[tonumber(r:match("^(%d+)"))] = true end
            end
        end
    end
    local items = {}
    for item in pairs(reagentIds) do items[#items + 1] = item end
    table.sort(items)
    for n, item in ipairs(items) do
        if n % 50 == 0 then SF.Yield() end
        local name = ItemName(item)
        if name then lines[#lines + 1] = table.concat({ "I", tostring(item), Clean(name) }, "\t") end
    end
    return SF.Encode(table.concat(lines, "\n"), SF.BULK)
end

-- Split the characters into codes that each fit the upload limit. Usually everything fits in one. When it doesn't,
-- the size of that first try says how many pieces are needed, so each piece is compressed about once (halving
-- again and again recompressed everything each time, which made logging out slow for a big guild).
local function Split(head, chars, out)
    local code = BuildPart(head, chars)
    if #code <= MAX_CODE or #chars <= 1 then
        out[#out + 1] = { code = code }
        return
    end
    local pieces = math.min(#chars, math.max(2, math.ceil(#code / (MAX_CODE * 0.8))))
    local per = math.ceil(#chars / pieces)
    for first = 1, #chars, per do
        local piece = {}
        for i = first, math.min(first + per - 1, #chars) do piece[#piece + 1] = chars[i] end
        Split(head, piece, out)
    end
end

-- Build (or keep) the crafters codes. Returns characters included, or nil and why not.
function SF.BuildCrafts(force)
    if not (IsInGuild and IsInGuild()) then return nil, "You're not in a guild." end
    if not SF.IsGuildOfficer() then return nil, "Only guild officers send Guildo's crafters to Shadowbot." end
    local db = SF.DB()
    if not db then return nil, "Not loaded yet." end
    local guildName = GetGuildInfo and GetGuildInfo("player") or ""
    local found = SF.GuildoCharacters(guildName)
    if SF.CompanionCharacters then SF.MergeCompanionCrafts(found, SF.CompanionCharacters(guildName)) end
    if SF.OneForAllCharacters then SF.MergeCompanionCrafts(found, SF.OneForAllCharacters(guildName)) end
    if not next(found) then
        return nil, "No crafters yet: nobody's recipes have reached you through Guildo, OneForAll or the Companion."
    end
    local members = GuildMembers()
    local chars, newest, recipeCount = {}, 0, 0
    for k, c in pairs(found) do
        SF.Yield()
        if not members or members[k] then
            local lines, spells = CharacterLines(c)
            for _ in pairs(spells) do recipeCount = recipeCount + 1 end
            chars[#chars + 1] = { name = c.name, lines = lines, spells = spells }
            newest = math.max(newest, c.t or 0)
        end
    end
    if #chars == 0 then return nil, "None of Guildo's characters are in the guild now." end
    table.sort(chars, function(a, b) return a.name:lower() < b.name:lower() end)
    -- FORMAT changes whenever the addon builds the code differently, so an update never keeps a code an older
    -- version built from the same data (1.7.7's recipe fix didn't reach the site until Guildo had something new).
    local sig = table.concat({ FORMAT, guildName, tostring(newest), tostring(#chars), tostring(recipeCount) }, "|")
    if not force and db.crafts and db.crafts.sig == sig then return #chars end
    local head = { guild = guildName, newest = newest, by = UnitName("player") }
    local parts = {}
    Split(head, chars, parts)
    db.crafts = { sig = sig, built = time(), count = #chars, parts = parts }
    return #chars
end

-- Build as a background job, a few milliseconds a frame (Jobs.lua).
function SF.QueueCrafts()
    SF.Job("crafts", function() SF.BuildCrafts() end)
end

function SF.CraftsCommand()
    SF.Print("Building the crafters list...")
    SF.Job("crafts-command", function()
        local n, why = SF.BuildCrafts(true)
        if not n then SF.Print(why) return end
        local parts = #(SF.DB().crafts.parts or {})
        SF.Print(("Crafters from Guildo: %d characters ready (%d code%s). /reload or log out and the uploader sends them.")
            :format(n, parts, parts == 1 and "" or "s"))
    end)
end
