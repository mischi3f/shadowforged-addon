-- Shadowforged Raid: invites from a Shadowbot invite code and tracks attendance for Shadowbot.
-- Codes (copy and paste, since addons can't go online):
--   invite (from Shadowbot):  SFI1;<event id>;<title>;Name1,Name2
--   attendance (to Shadowbot): SFA1;<event id>;<minutes tracked>;Name1:95,Name2:80
local ADDON, SF = ...
_G.Shadowforged = SF

SF.MAX_RAID, SF.MAX_PARTY = 40, 5
local INVITE_GAP = 0.4        -- seconds between invites, so the server doesn't drop any
local INVITE_TIMEOUT = 125    -- invites expire after about two minutes
local SAMPLE_EVERY = 15       -- seconds between attendance samples
local MAX_GAP = 300           -- a longer gap (logged out, game closed) isn't counted

-- Statuses for names on the invite list. nil = not invited yet.
SF.JOINED, SF.INVITED, SF.DECLINED, SF.NOTFOUND = "joined", "invited", "declined", "notfound"
SF.BUSY, SF.NOANSWER, SF.LEFT = "busy", "noanswer", "left"

local db
local queue, lastInvite, lastConvert, wantRaid = {}, 0, 0, false

function SF.Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cffc8a24aShadowforged:|r " .. tostring(msg))
end

-- ---------------------------------------------------------------- names
function SF.Short(name)
    if not name then return nil end
    return (name:gsub("%-.*$", ""))           -- Name-Realm -> Name
end

function SF.Key(name)
    return SF.Short(name):lower()
end

-- ---------------------------------------------------------------- group helpers (old and new APIs)
local function InviteFn(name)
    if C_PartyInfo and C_PartyInfo.InviteUnit then return C_PartyInfo.InviteUnit(name) end
    return InviteUnit(name)
end

local function ConvertFn()
    if C_PartyInfo and C_PartyInfo.ConvertToRaid then return C_PartyInfo.ConvertToRaid() end
    return ConvertToRaid()
end

function SF.InRaid()
    if IsInRaid then return IsInRaid() and true or false end
    return (GetNumRaidMembers and GetNumRaidMembers() or 0) > 0
end

function SF.InGroup()
    if IsInGroup then return IsInGroup() and true or false end
    return SF.InRaid() or (GetNumPartyMembers and GetNumPartyMembers() or 0) > 0
end

function SF.GroupSize()
    local n
    if GetNumGroupMembers then
        n = GetNumGroupMembers()
    elseif SF.InRaid() then
        n = GetNumRaidMembers()
    else
        n = (GetNumPartyMembers and GetNumPartyMembers() or 0) + 1
    end
    return (n and n > 0) and n or 1
end

function SF.IsLeader()
    if not SF.InGroup() then return true end
    if UnitIsGroupLeader then return UnitIsGroupLeader("player") and true or false end
    if SF.InRaid() then return IsRaidLeader and IsRaidLeader() and true or false end
    return IsPartyLeader and IsPartyLeader() and true or false
end

function SF.CanInvite()
    if SF.IsLeader() then return true end
    if SF.InRaid() and UnitIsGroupAssistant and UnitIsGroupAssistant("player") then return true end
    return false
end

-- Everyone in the group (including you): key -> { name, online }
function SF.Roster()
    local out = {}
    if SF.InRaid() then
        for i = 1, SF.MAX_RAID do
            local name, _, _, _, _, _, _, online = GetRaidRosterInfo(i)
            if name then out[SF.Key(name)] = { name = SF.Short(name), online = online and true or false } end
        end
    else
        local me = UnitName("player")
        if me then out[SF.Key(me)] = { name = me, online = true } end
        for i = 1, 4 do
            local unit = "party" .. i
            local name = UnitName(unit)
            if name and name ~= UNKNOWNOBJECT then
                out[SF.Key(name)] = { name = SF.Short(name), online = UnitIsConnected(unit) and true or false }
            end
        end
    end
    return out
end

-- ---------------------------------------------------------------- codes
function SF.ParseInvite(text)
    if type(text) ~= "string" then return nil end
    local id, title, list = text:match("SFI1;(%d*);([^;]*);([^%s`]*)")
    if not list then return nil end
    local names, seen = {}, {}
    for n in list:gmatch("[^,]+") do
        local k = SF.Key(n)
        if k ~= "" and not seen[k] then
            seen[k] = true
            names[#names + 1] = SF.Short(n)
        end
    end
    return tonumber(id), title, names
end

function SF.Import(text)
    local id, title, names = SF.ParseInvite(text)
    if not names then
        return false, "That isn't a Shadowbot invite code. Get one from the event's gear button in Discord (WoW invite code)."
    end
    if #names == 0 then return false, "That code has no names in it." end
    local list = {}
    for i, n in ipairs(names) do list[i] = { name = n } end
    db.invite = { eventId = id, title = title ~= "" and title or nil, list = list, imported = time() }
    if not db.att or db.att.eventId ~= id then
        db.att = { eventId = id, title = db.invite.title, seen = {}, total = 0, tracking = false }
    end
    wipe(queue)
    SF.UpdateStatuses()
    SF.Print(("Loaded %d names for %s."):format(#names, db.invite.title or "the raid"))
    SF.Changed()
    return true
end

function SF.Find(name)
    if not db or not db.invite or not name then return nil end
    local key = SF.Key(name)
    for _, e in ipairs(db.invite.list) do
        if SF.Key(e.name) == key then return e end
    end
end

-- ---------------------------------------------------------------- invite statuses
function SF.UpdateStatuses()
    if not db or not db.invite then return end
    local roster, t = SF.Roster(), GetTime()
    for _, e in ipairs(db.invite.list) do
        local m = roster[SF.Key(e.name)]
        if m then
            e.status, e.online = SF.JOINED, m.online
        elseif e.status == SF.JOINED then
            e.status, e.online = SF.LEFT, nil
        elseif e.status == SF.INVITED and e.at and t - e.at > INVITE_TIMEOUT then
            e.status = SF.NOANSWER
        end
    end
end

function SF.Counts()
    local c = { total = 0, waiting = 0 }
    if db and db.invite then
        for _, e in ipairs(db.invite.list) do
            c.total = c.total + 1
            local s = e.status or "waiting"
            c[s] = (c[s] or 0) + 1
        end
    end
    return c
end

local function Pending()
    local n, t = 0, GetTime()
    for _, e in ipairs(db.invite and db.invite.list or {}) do
        if e.status == SF.INVITED and e.at and t - e.at <= INVITE_TIMEOUT then n = n + 1 end
    end
    return n
end

-- Invite everyone on the list who isn't in the group yet (also used for "re-invite missing").
function SF.InviteAll()
    if not db.invite then SF.Print("Paste an invite code first.") return end
    if not SF.CanInvite() then SF.Print("You need to be the group leader (or a raid assistant) to invite.") return end
    SF.UpdateStatuses()
    wipe(queue)
    local me = SF.Key(UnitName("player"))
    for _, e in ipairs(db.invite.list) do
        if e.status ~= SF.JOINED and e.status ~= SF.INVITED and SF.Key(e.name) ~= me then
            queue[#queue + 1] = e
            e.status = nil
        end
    end
    wantRaid = true
    if db.att and not db.att.tracking then SF.StartTracking(true) end
    if #queue == 0 then
        SF.Print("Everyone on the list is already in the group or has a pending invite.")
    else
        SF.Print(("Inviting %d players..."):format(#queue))
    end
    SF.Changed()
end

function SF.QueueSize() return #queue end

local function ProcessQueue()
    local t = GetTime()
    -- Turn a party into a raid as soon as anyone has joined.
    if wantRaid and SF.InGroup() and not SF.InRaid() and SF.IsLeader() and t - lastConvert > 2 then
        lastConvert = t
        ConvertFn()
        return
    end
    if #queue == 0 or t - lastInvite < INVITE_GAP then return end
    if not SF.CanInvite() then
        wipe(queue)
        SF.Print("Stopped inviting: you're no longer the leader or an assistant.")
        SF.Changed()
        return
    end
    local cap = SF.InRaid() and SF.MAX_RAID or SF.MAX_PARTY
    if SF.GroupSize() + Pending() >= cap then
        if cap == SF.MAX_RAID then
            SF.Print("The raid is full. " .. #queue .. " left uninvited.")
            wipe(queue)
            SF.Changed()
        end
        return   -- in a party: wait for someone to accept, then it becomes a raid
    end
    local e = table.remove(queue, 1)
    if SF.Roster()[SF.Key(e.name)] then
        e.status = SF.JOINED
    else
        e.status, e.at = SF.INVITED, t
        InviteFn(e.name)
        lastInvite = t
    end
    SF.Changed()
end

-- System messages tell us how an invite went. Built from the game's own (localised) strings.
local function ToPattern(fmt)
    if type(fmt) ~= "string" then return nil end
    local p = fmt:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
    p = p:gsub("%%%%%d%%%$s", "(.+)"):gsub("%%%%s", "(.+)")
    return "^" .. p .. "$"
end

local SYSTEM = {}
local function BuildPatterns()
    local add = function(fmt, status)
        local p = ToPattern(fmt)
        if p then SYSTEM[#SYSTEM + 1] = { p, status } end
    end
    add(ERR_DECLINE_GROUP_S, SF.DECLINED)
    add(ERR_IGNORING_YOU_S, SF.DECLINED)
    add(ERR_BAD_PLAYER_NAME_S, SF.NOTFOUND)
    add(ERR_ALREADY_IN_GROUP_S, SF.BUSY)
    add(ERR_INVITE_PLAYER_S, SF.INVITED)
    add(ERR_JOINED_GROUP_S, SF.JOINED)
    add(ERR_RAID_MEMBER_ADDED_S, SF.JOINED)
end

function SF.OnSystemMessage(msg)
    for _, rule in ipairs(SYSTEM) do
        local name = msg:match(rule[1])
        if name then
            local e = SF.Find(name)
            if e then
                if rule[2] == SF.INVITED then
                    if e.status ~= SF.JOINED then e.status, e.at = SF.INVITED, e.at or GetTime() end
                else
                    e.status = rule[2]
                end
                SF.Changed()
            end
            return
        end
    end
end

-- ---------------------------------------------------------------- attendance
function SF.StartTracking(quiet)
    if not db.att then db.att = { eventId = nil, seen = {}, total = 0 } end
    db.att.tracking, db.att.last = true, time()
    db.att.started = db.att.started or time()
    SF.Sample()
    if not quiet then SF.Print("Tracking attendance. Everyone in the raid is counted every few seconds.") end
    SF.Changed()
end

function SF.StopTracking()
    if db.att and db.att.tracking then
        SF.Sample()
        db.att.tracking = false
        SF.Print("Stopped tracking attendance. Press Export attendance to get the code for Shadowbot.")
        SF.Changed()
    end
end

function SF.Sample()
    local a = db and db.att
    if not a or not a.tracking then return end
    local t = time()
    local dt = t - (a.last or t)
    if dt < 0 or dt > MAX_GAP then dt = 0 end
    a.last = t
    if not SF.InGroup() then return end
    a.total = (a.total or 0) + dt
    for key, m in pairs(SF.Roster()) do
        local s = a.seen[key]
        if not s then
            s = { name = m.name, secs = 0, first = t }
            a.seen[key] = s
        end
        if m.online then s.secs = s.secs + dt end
        s.lastSeen = t
    end
end

function SF.SeenCount()
    local n = 0
    for _ in pairs(db and db.att and db.att.seen or {}) do n = n + 1 end
    return n
end

function SF.ExportAttendance()
    SF.Sample()
    local a = db.att
    if not a or not next(a.seen) then return nil end
    local list = {}
    for _, s in pairs(a.seen) do list[#list + 1] = s end
    table.sort(list, function(x, y)
        if x.secs ~= y.secs then return x.secs > y.secs end
        return x.name < y.name
    end)
    local parts = {}
    for i, s in ipairs(list) do parts[i] = s.name .. ":" .. math.floor(s.secs / 60 + 0.5) end
    return ("SFA1;%s;%d;%s"):format(a.eventId and tostring(a.eventId) or "",
        math.floor((a.total or 0) / 60 + 0.5), table.concat(parts, ","))
end

function SF.Clear()
    db.invite, db.att = nil, nil
    wipe(queue)
    wantRaid = false
    SF.Print("Cleared the invite list and attendance.")
    SF.Changed()
end

function SF.DB() return db end

-- ---------------------------------------------------------------- events
function SF.Changed()
    if SF.OnChanged then SF.OnChanged() end
end

local frame = CreateFrame("Frame")
SF.eventFrame = frame
local function Register(event) pcall(frame.RegisterEvent, frame, event) end
Register("ADDON_LOADED")
Register("PLAYER_LOGIN")
Register("GROUP_ROSTER_UPDATE")
Register("RAID_ROSTER_UPDATE")
Register("PARTY_MEMBERS_CHANGED")
Register("CHAT_MSG_SYSTEM")

frame:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" and arg1 == ADDON then
        ShadowforgedDB = ShadowforgedDB or {}
        db = ShadowforgedDB
        db.minimap = db.minimap or {}
        BuildPatterns()
    elseif event == "PLAYER_LOGIN" then
        SF.wasInGroup = SF.InGroup()
        if SF.SetupUI then SF.SetupUI() end
        SF.UpdateStatuses()
        SF.Changed()
    elseif event == "CHAT_MSG_SYSTEM" then
        if db and db.invite and arg1 then SF.OnSystemMessage(arg1) end
    elseif db then  -- roster changed
        SF.Sample()
        SF.UpdateStatuses()
        local inGroup = SF.InGroup()
        -- You left the raid, or it disbanded, while tracking: stop and show the attendance code to copy.
        if SF.wasInGroup and not inGroup and db.att and db.att.tracking then
            SF.StopTracking()
            wantRaid = false
            wipe(queue)
            if SF.ShowExport then SF.ShowExport() end
        end
        SF.wasInGroup = inGroup
        SF.Changed()
    end
end)

local sinceSample, sinceRefresh = 0, 0
frame:SetScript("OnUpdate", function(_, elapsed)
    if not db then return end
    ProcessQueue()
    sinceSample = sinceSample + elapsed
    if sinceSample >= SAMPLE_EVERY then
        sinceSample = 0
        SF.Sample()
        SF.UpdateStatuses()
        SF.Changed()
    end
end)

-- ---------------------------------------------------------------- slash command
SLASH_SHADOWFORGED1, SLASH_SHADOWFORGED2 = "/sfi", "/shadowforged"
SlashCmdList.SHADOWFORGED = function(msg)
    local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    cmd = (cmd or ""):lower()
    if cmd == "" or cmd == "show" then
        if SF.Toggle then SF.Toggle() end
    elseif (msg or ""):find("SFI1;", 1, true) then
        local ok, err = SF.Import(msg)
        if not ok then SF.Print(err) end
    elseif cmd == "import" then
        local ok, err = SF.Import(rest)
        if not ok then SF.Print(err) end
    elseif cmd == "invite" then
        SF.InviteAll()
    elseif cmd == "start" then
        SF.StartTracking()
    elseif cmd == "stop" then
        SF.StopTracking()
    elseif cmd == "export" then
        if SF.ShowExport then SF.ShowExport() end
    elseif cmd == "clear" then
        SF.Clear()
    elseif cmd == "minimap" then
        if SF.ToggleMinimap then SF.ToggleMinimap() end
    else
        SF.Print("/sfi opens the window. Also: /sfi invite, /sfi start, /sfi stop, /sfi export, /sfi clear, /sfi minimap")
    end
end
