-- Guild history from Guild Roster Manager (GRM): join dates, rank history, alt groups and the guild event log
-- (joins, leaves, kicks, promotions, demotions), for the officers' roster page on shadowforged.gg.
-- GRM shares this between every guildie who runs it, so one officer's copy covers the whole guild.
-- Only names, ranks, dates, alt groups and who did what are read. Notes, zones, last-online, birthdays, professions,
-- gold and everything else GRM keeps are never read.
-- Officers only. Built a little after login (and with /sfi grm), saved in ShadowforgedDB.grm, so the uploader sends it.
-- Payload: "H\t<guild>\t<built at>\t<built by>\t<GRM version>" then
--          "M\t<name>\t<rank>\t<class>\t<joined>\t<join verified 1/0>\t<rank since>\t<alt group>"   current members
--          "K\t<name>\t<rank>\t<since>"                                    rank history with a known date
--          "A\t<group>\t<main>\t<name>,<name>,..."                         alt groups
--          "E\t<kind>\t<time>\t<day YYYYMMDD>\t<who>\t<by>\t<from rank>\t<to rank>"
--               kind = join, left, kicked, promote, demote
-- Times are Unix seconds (0 = unknown).
local ADDON, SF = ...

local MAX_CODE = 55000         -- the website takes uploads up to 60,000 characters
local MAX_EVENTS = 600         -- newest log entries sent; older ones are already on the website

local function Clean(text)
    text = tostring(text or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    return (text:gsub("[\t\r\n,]+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function Name(text)
    local n = SF.Short(Clean(text))
    return n or ""
end

local function Num(v) return tonumber(v) or 0 end

-- GRM keeps dates as { day, month, year, hour, minute } in the officer's local time.
local function DateTime(t)
    if type(t) ~= "table" then return 0, "" end
    if type(t[3]) == "table" then t = t[3] end                -- { "14 Nov '26 12:01am", "20261114", { d, m, y, h, min } }
    local d, m, y = Num(t[1]), Num(t[2]), Num(t[3])
    if d < 1 or m < 1 or y < 2000 then return 0, "" end
    local ok, when = pcall(time, { year = y, month = m, day = d, hour = Num(t[4]), min = Num(t[5]), sec = 0 })
    return ok and when or 0, ("%04d%02d%02d"):format(y, m, d)
end

local function GuildTable(saved, guildName)
    if type(saved) ~= "table" then return nil end
    local want = (guildName or ""):lower()
    for gkey, g in pairs(saved) do
        if type(gkey) == "string" and gkey:gsub("%-.*$", ""):lower() == want and type(g) == "table" then return g end
    end
    return nil
end

local function MemberLines(members, lines)
    local list = {}
    for name, p in pairs(members) do
        if type(name) == "string" and type(p) == "table" and type(p.rankHist) == "table" then
            list[#list + 1] = p
        end
    end
    table.sort(list, function(a, b) return tostring(a.name):lower() < tostring(b.name):lower() end)
    for _, p in ipairs(list) do
        SF.Yield()
        local name = Name(p.name)
        if name ~= "" then
            local join = type(p.joinDateHist) == "table" and p.joinDateHist[1] or {}
            local rank = type(p.rankHist[1]) == "table" and p.rankHist[1] or {}
            local joined = type(join) == "table" and Num(join[5]) or 0       -- { d, m, y, "YYYYMMDD", epoch, verified, 1 }
            local since = type(rank) == "table" and Num(rank[6]) or 0        -- { rank, d, m, y, "YYYYMMDD", epoch, ... }
            lines[#lines + 1] = table.concat({ "M", name, Clean(p.rankName), Clean(p.class), tostring(joined),
                (type(join) == "table" and join[6]) and "1" or "0", tostring(since), Clean(p.altGroup) }, "\t")
            for _, r in ipairs(p.rankHist) do
                if type(r) == "table" and Num(r[6]) > 0 and type(r[1]) == "string" then
                    lines[#lines + 1] = table.concat({ "K", name, Clean(r[1]), tostring(Num(r[6])) }, "\t")
                end
            end
        end
    end
end

local function AltLines(groups, lines)
    if type(groups) ~= "table" then return end
    for id, g in pairs(groups) do
        if type(g) == "table" then
            local names = {}
            for _, a in ipairs(g) do
                local n = type(a) == "table" and Name(a.name) or ""
                if n ~= "" then names[#names + 1] = n end
            end
            if #names > 1 then
                table.sort(names)
                lines[#lines + 1] = table.concat({ "A", Clean(id), Name(g.main), table.concat(names, ",") }, "\t")
            end
        end
    end
end

-- GRM log entries: { type, text, ... } (see GRM's Log.AddLog). Only joins, leaves and rank changes are sent.
local function EventLine(e)
    if type(e) ~= "table" then return nil end
    local kind = e[1]
    if kind == 1 or kind == 2 then                          -- promoted / demoted: by, who, from, to, date
        local when, day = DateTime(e[8])
        return when, table.concat({ "E", kind == 1 and "promote" or "demote", tostring(when), day, Name(e[5]),
            Name(e[4]), Clean(e[6]), Clean(e[7]) }, "\t")
    elseif kind == 7 or kind == 8 then                      -- joined / rejoined: invited by, who, date
        local when, day = DateTime(e[6])
        return when, table.concat({ "E", "join", tostring(when), day, Name(e[5]), Name(e[4]), "", "" }, "\t")
    elseif kind == 10 then                                  -- left or kicked: who, kicked?, ..., { _, by, who, date }
        local meta = type(e[6]) == "table" and e[6] or {}
        local when, day = DateTime(meta[4])
        if when == 0 then when, day = DateTime(e[11]) end
        local kicked = e[4] == true
        return when, table.concat({ "E", kicked and "kicked" or "left", tostring(when), day, Name(e[3]),
            kicked and Name(meta[2]) or "", "", "" }, "\t")
    end
    return nil
end

local function EventLines(log, lines)
    if type(log) ~= "table" then return end
    local found, entries = {}, {}
    for _, e in pairs(log) do entries[#entries + 1] = e end    -- GRM can add to its log while this pauses
    for n, e in ipairs(entries) do
        if n % 20 == 0 then SF.Yield() end
        local ok, when, line = pcall(EventLine, e)
        if ok and line then found[#found + 1] = { when = when or 0, line = line } end
    end
    table.sort(found, function(a, b) return a.when > b.when end)
    for i = 1, math.min(#found, MAX_EVENTS) do lines[#lines + 1] = found[i].line end
end

-- Split the lines into codes that each fit the upload limit. Usually everything fits in one. When it doesn't,
-- the size of that first try says how many pieces are needed, so each piece is compressed about once (halving
-- again and again recompressed everything each time, which made logging out slow for a big guild).
local function Split(head, body, out)
    local code = SF.Encode(head .. "\n" .. table.concat(body, "\n"), SF.BULK)
    if #code <= MAX_CODE or #body <= 1 then
        out[#out + 1] = { code = code }
        return
    end
    local pieces = math.min(#body, math.max(2, math.ceil(#code / (MAX_CODE * 0.8))))
    local per = math.ceil(#body / pieces)
    for first = 1, #body, per do
        local piece = {}
        for i = first, math.min(first + per - 1, #body) do piece[#piece + 1] = body[i] end
        Split(head, piece, out)
    end
end

-- Build (or keep) the GRM codes. Returns members included, or nil and why not.
function SF.BuildGRM(force)
    if not (IsInGuild and IsInGuild()) then return nil, "You're not in a guild." end
    if not SF.IsGuildOfficer() then return nil, "Only guild officers send GRM's guild history to Shadowbot." end
    local db = SF.DB()
    if not db then return nil, "Not loaded yet." end
    local guildName = GetGuildInfo and GetGuildInfo("player") or ""
    local lines, count = {}, 0
    local ok = SF.PCall(function()
        local members = GuildTable(_G.GRM_GuildMemberHistory_Save, guildName)
        if type(members) ~= "table" then return end
        MemberLines(members, lines)
        for _, l in ipairs(lines) do if l:sub(1, 2) == "M\t" then count = count + 1 end end
        AltLines(GuildTable(_G.GRM_Alts, guildName), lines)
        EventLines(GuildTable(_G.GRM_LogReport_Save, guildName), lines)
    end)
    if not ok or count == 0 then return nil, "No GRM data for this guild (is Guild Roster Manager installed and enabled?)." end
    local sum = 0
    for n, l in ipairs(lines) do
        if n % 50 == 0 then SF.Yield() end
        for i = 1, #l do sum = (sum * 31 + l:byte(i)) % 2147483647 end
    end
    local sig = guildName .. "|" .. #lines .. "|" .. sum
    if not force and db.grm and db.grm.sig == sig then return count end
    local version = type(_G.GRM_AddonSettings_Save) == "table" and _G.GRM_AddonSettings_Save.VERSION or ""
    local head = table.concat({ "H", Clean(guildName), tostring(time()), Clean(UnitName("player")), Clean(version) }, "\t")
    local parts = {}
    Split(head, lines, parts)
    db.grm = { sig = sig, built = time(), count = count, parts = parts }
    return count
end

-- Build as a background job, a few milliseconds a frame (Jobs.lua).
function SF.QueueGRM()
    SF.Job("grm", function() SF.BuildGRM() end)
end

function SF.GRMCommand()
    SF.Print("Building the guild history...")
    SF.Job("grm-command", function()
        local n, why = SF.BuildGRM(true)
        if not n then SF.Print(why) return end
        local parts = #(SF.DB().grm.parts or {})
        SF.Print(("Guild history from GRM: %d members ready (%d code%s). /reload or log out and the uploader sends it.")
            :format(n, parts, parts == 1 and "" or "s"))
    end)
end
