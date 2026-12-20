-- Shadowforged Companion: invites from a Shadowbot invite code and tracks attendance for Shadowbot.
-- Attendance tracks itself (leader or assist in a raid) and the Shadowforged uploader sends it. Codes are the fallback:
--   SF Invite List (from Shadowbot) and attendance (to Shadowbot) are short "!SF:..." codes; see Codec.lua.
local ADDON, SF = ...
_G.Shadowforged = SF

SF.MAX_RAID, SF.MAX_PARTY = 40, 5
local INVITE_GAP = 0.4        -- seconds between invites, so the server doesn't drop any
local INVITE_TIMEOUT = 125    -- invites expire after about two minutes
local SAMPLE_EVERY = 15       -- seconds between attendance samples
local MAX_GAP = 300           -- a longer gap (logged out, game closed) isn't counted
local SNAPSHOT_EVERY = 300    -- raid log: who's present, every 5 minutes
local MAX_LOGS, MAX_SNAPSHOTS = 20, 200
local RESUME_WITHIN = 900     -- back in a raid within 15 minutes of it ending (disconnect, regroup): same raid

-- Statuses for names on the invite list. nil = not invited yet.
SF.JOINED, SF.INVITED, SF.DECLINED, SF.NOTFOUND = "joined", "invited", "declined", "notfound"
SF.BUSY, SF.NOANSWER, SF.LEFT = "busy", "noanswer", "left"

local db
local queue, lastInvite, lastConvert, wantRaid = {}, 0, 0, false

function SF.Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cffc8a24aShadowforged:|r " .. tostring(msg))
end

-- ---------------------------------------------------------------- names
-- WoW Forever characters have a first and last name ("Toros Barov"), so names can contain spaces.
function SF.Short(name)
    if not name then return nil end
    name = name:gsub("%-[^%s]*$", "")             -- Name-Realm -> Name
    name = name:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
    return name
end

function SF.Key(name)
    return SF.Short(name):lower()
end

-- Same character? Exact match, or one side has only the first name ("Toros" vs "Toros Barov").
function SF.SameName(a, b)
    local ka, kb = SF.Key(a), SF.Key(b)
    if ka == kb then return true end
    if ka:find(" ", 1, true) and kb:find(" ", 1, true) then return false end
    return ka:match("^(%S+)") == kb:match("^(%S+)")
end

-- The roster entry for a name, allowing for first-name-only matches.
function SF.InRoster(roster, name)
    local m = roster[SF.Key(name)]
    if m then return m end
    for _, entry in pairs(roster) do
        if SF.SameName(entry.name, name) then return entry end
    end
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

-- In a battleground or arena? Its raid is made of strangers, so it's never a guild raid.
function SF.InPvP()
    if IsInInstance then
        local _, kind = IsInInstance()
        if kind == "pvp" or kind == "arena" then return true end
    end
    if UnitInBattleground and UnitInBattleground("player") then return true end
    if GetBattlefieldStatus then
        for i = 1, (GetMaxBattlefieldID and GetMaxBattlefieldID()) or 3 do
            if GetBattlefieldStatus(i) == "active" then return true end
        end
    end
    return false
end

-- Only in a group the game made (battleground, arena, dungeon finder), not one people invited you to.
function SF.OnlyInstanceGroup()
    local home, inst = LE_PARTY_CATEGORY_HOME, LE_PARTY_CATEGORY_INSTANCE
    if not (IsInGroup and home and inst) then return false end
    return IsInGroup(inst) and not IsInGroup(home) and true or false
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
-- An SF Invite List code -> event id, title, names, groups (name -> raid group). Reads the short "!SF:" code
-- and the older readable "SFI1;..." one.
function SF.ParseInvite(text)
    if type(text) ~= "string" then return nil end
    local names, groups, seen = {}, {}, {}
    local function add(n, g)
        n = SF.Short(n or "")
        local k = n:lower()
        if k ~= "" and not seen[k] then
            seen[k] = true
            names[#names + 1] = n
            g = tonumber(g)
            if g and g >= 1 and g <= 8 then groups[n] = g end
        end
    end
    local payload = SF.Decode and SF.Decode(text)
    if payload then
        local kind, head, rows = SF.SplitPayload(payload)
        if kind ~= "I" then return nil end
        for _, r in ipairs(rows) do add(r[1], r[2]) end
        return tonumber(head[2]), head[3] or "", names, groups
    end
    local id, title, list = text:match("SFI1;(%d*);([^;]*);([^`\"'\r\n;]*)")
    if not list then return nil end
    for n in list:gmatch("[^,]+") do add(n) end
    return tonumber(id), title, names, groups
end

function SF.Import(text)
    local id, title, names, groups = SF.ParseInvite(text)
    if not names then
        return false, "That isn't an SF Invite List. Get one from the event's gear button in Discord (SF Invite List)."
    end
    if #names == 0 then return false, "That code has no names in it." end
    local list = {}
    for i, n in ipairs(names) do list[i] = { name = n, group = groups and groups[n] } end
    db.invite = { eventId = id, title = title ~= "" and title or nil, list = list, imported = time() }
    if not db.att or db.att.eventId ~= id or (db.att.ended and not db.att.tracking) then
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
    for _, e in ipairs(db.invite.list) do
        if SF.SameName(e.name, name) then return e end
    end
end

-- ---------------------------------------------------------------- invite statuses
function SF.UpdateStatuses()
    if not db or not db.invite then return end
    local roster, t = SF.Roster(), GetTime()
    for _, e in ipairs(db.invite.list) do
        local m = SF.InRoster(roster, e.name)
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
    if SF.InPvP() then SF.Print("No invites from a battleground or arena. Try again once you're out.") return end
    if not db.invite then SF.Print("Paste an SF Invite List first.") return end
    if not SF.CanInvite() then SF.Print("You need to be the group leader (or a raid assistant) to invite.") return end
    SF.UpdateStatuses()
    wipe(queue)
    local me = UnitName("player")
    for _, e in ipairs(db.invite.list) do
        if e.status ~= SF.JOINED and e.status ~= SF.INVITED and not SF.SameName(e.name, me) then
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
    if SF.InRoster(SF.Roster(), e.name) then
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

-- ---------------------------------------------------------------- raid groups from the website
-- The SF Invite List carries each player's raid group from shadowforged.gg's group planner.
-- Moving people needs raid leader or assistant, and can't happen in combat.
local MOVE_GAP = 1.0
local lastMove, arranging, tries = 0, false, {}
local MAX_TRIES = 5   -- stop retrying someone the game keeps refusing to move

function SF.HasGroups()
    for _, e in ipairs(db and db.invite and db.invite.list or {}) do
        if e.group then return true end
    end
    return false
end

-- The next move that gets someone into their planned group: "set", member, group  or  "swap", member, other.
-- Each move puts one more person in the right place, so this always finishes.
function SF.NextMove()
    local members, count = {}, {}
    for g = 1, 8 do count[g] = 0 end
    for i = 1, SF.MAX_RAID do
        local name, _, subgroup = GetRaidRosterInfo(i)
        if name and subgroup then
            local e = SF.Find(name)
            members[#members + 1] = { index = i, name = SF.Short(name), group = subgroup, want = e and e.group }
            count[subgroup] = (count[subgroup] or 0) + 1
        end
    end
    for _, m in ipairs(members) do
        if m.want and m.want ~= m.group and (tries[SF.Key(m.name)] or 0) < MAX_TRIES then
            if count[m.want] < 5 then return "set", m, m.want end
            for _, o in ipairs(members) do
                if o.group == m.want and o.want ~= m.want then return "swap", m, o end
            end
        end
    end
end

function SF.ArrangeGroups()
    if SF.InPvP() then SF.Print("Raid groups can't be arranged in a battleground or arena.") return end
    if not SF.HasGroups() then SF.Print("This SF Invite List has no raid groups. Set them on shadowforged.gg first.") return end
    if not SF.InRaid() then SF.Print("Groups can be arranged once you're in a raid.") return end
    if not SF.CanInvite() then SF.Print("You need to be the raid leader or an assistant to move people.") return end
    arranging, tries = true, {}
    if InCombatLockdown and InCombatLockdown() then SF.Print("Arranging groups after combat.") end
end

local function ProcessGroups()
    if not (arranging or (db.options.autoGroups and SF.HasGroups())) then return end
    if not SF.InRaid() or not SF.CanInvite() then return end
    if InCombatLockdown and InCombatLockdown() then return end
    local t = GetTime()
    if t - lastMove < MOVE_GAP then return end
    local kind, m, target = SF.NextMove()
    if not kind then
        if arranging then
            arranging = false
            SF.Print("Raid groups arranged.")
        end
        return
    end
    lastMove = t
    tries[SF.Key(m.name)] = (tries[SF.Key(m.name)] or 0) + 1
    if kind == "set" then
        SetRaidSubgroup(m.index, target)
    else
        SwapRaidSubgroup(m.index, target.index)
    end
end

-- ---------------------------------------------------------------- attendance
-- ---------------------------------------------------------------- raid log (saved to disk)
-- Each tracked raid is kept in ShadowforgedDB.log with snapshots and its latest attendance code, so it
-- survives a crash up to the last time WoW saved (on /reload, logout or exiting the game). The Shadowforged
-- uploader on your PC reads it from WTF\Account\<account>\SavedVariables\Shadowforged.lua.
function SF.CurrentLog()
    local a = db.att
    if not a or not a.logId then return nil end
    for i = #db.log, 1, -1 do
        if db.log[i].id == a.logId then return db.log[i] end
    end
end

local function NewLog()
    local a = db.att
    local entry = { id = ("%d-%d"):format(time(), math.random(1000, 9999)), eventId = a.eventId, title = a.title,
                    started = time(), snapshots = {} }
    db.log[#db.log + 1] = entry
    while #db.log > MAX_LOGS do table.remove(db.log, 1) end
    a.logId = entry.id
    return entry
end

-- A raid that ended more than RESUME_WITHIN ago is finished: the next one starts a fresh record (and log entry).
local function Finished(a)
    return a and not a.tracking and a.ended and time() - a.ended > RESUME_WITHIN
end

function SF.StartTracking(quiet)
    if SF.InPvP() then
        if not quiet then SF.Print("Attendance isn't tracked in battlegrounds or arenas.") end
        return
    end
    if Finished(db.att) then db.att = nil end
    if not db.att then db.att = { eventId = nil, seen = {}, total = 0 } end
    db.att.tracking, db.att.last, db.att.ended = true, time(), nil
    db.att.started = db.att.started or time()
    db.att.bosses = db.att.bosses or {}
    SF.holdAuto = nil
    if not SF.CurrentLog() then NewLog() end
    SF.Sample()
    if not quiet then SF.Print("Tracking attendance. Everyone in the raid is counted every few seconds.") end
    SF.Changed()
end

-- reason: "ended" (the raid disbanded or you left it) or nil (End raid button, /sfi stop).
-- noPopup: say it in chat only (used when you come back from a battleground to find the raid gone).
function SF.StopTracking(reason, noPopup)
    if db.att and db.att.tracking then
        SF.Sample()
        db.att.tracking, db.att.ended = false, time()
        local entry = SF.CurrentLog()
        if entry then entry.ended, entry.code = time(), SF.BuildCode() end
        if SF.InRaid() then SF.holdAuto = true end   -- don't start again by itself until you're out of this raid
        SF.Print((reason == "ended" and "The raid ended" or "Raid ended")
            .. ". Attendance is saved: the Shadowforged uploader sends it when you log out or /reload. "
            .. "No uploader? Press Export attendance for the code.")
        if not noPopup and not SF.dormant and db.options.endPrompt ~= false and StaticPopup_Show
            and not (InCombatLockdown and InCombatLockdown()) then
            StaticPopup_Show("SHADOWFORGED_RAIDOVER")
        end
        SF.Changed()
    end
end

-- Tracking starts by itself when you lead or assist a raid (turn off with /sfi autotrack).
function SF.CheckAutoTrack()
    if not db or db.options.autoTrack == false then return end
    if SF.dormant or SF.InPvP() or SF.OnlyInstanceGroup() then return end
    if not (SF.InGroup() and SF.InRaid()) then SF.holdAuto = nil return end
    if SF.holdAuto or (db.att and db.att.tracking) or not SF.CanInvite() then return end
    SF.StartTracking(true)
    SF.Print("Tracking attendance for this raid. It stops by itself when the raid ends, "
        .. "and the Shadowforged uploader sends it to Shadowbot.")
end

-- A boss kill while tracking: remember it, and who was there for it.
function SF.RecordBoss(name)
    local a = db and db.att
    if not a or not a.tracking or type(name) ~= "string" or name == "" then return end
    a.bosses = a.bosses or {}
    local t = time()
    for _, b in ipairs(a.bosses) do
        if b.name == name and t - b.t < 120 then return end   -- ENCOUNTER_END and BOSS_KILL both fire
    end
    a.bosses[#a.bosses + 1] = { name = name, t = t }
    SF.Sample()
    for key, m in pairs(SF.Roster()) do
        local s = a.seen[key]
        if s and m.online then s.bosses = (s.bosses or 0) + 1 end
    end
    local entry = SF.CurrentLog()
    if entry then entry.code = SF.BuildCode() end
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
    local entry = SF.CurrentLog()
    if entry then
        entry.code, entry.updated = SF.BuildCode(), t
        SF.RefreshLoot()
        if t - (a.lastSnap or 0) >= SNAPSHOT_EVERY then
            a.lastSnap = t
            local here = {}
            for _, m in pairs(SF.Roster()) do here[#here + 1] = m.name end
            table.sort(here)
            entry.snapshots[#entry.snapshots + 1] = { t = t, names = table.concat(here, ",") }
            while #entry.snapshots > MAX_SNAPSHOTS do table.remove(entry.snapshots, 1) end
        end
    end
end

function SF.SeenCount()
    local n = 0
    for _ in pairs(db and db.att and db.att.seen or {}) do n = n + 1 end
    return n
end

function SF.ExportAttendance()
    SF.Sample()
    return SF.BuildCode()
end

function SF.BuildCode()
    local a = db.att
    if not a or not next(a.seen) then return nil end
    local list = {}
    for _, s in pairs(a.seen) do list[#list + 1] = s end
    table.sort(list, function(x, y)
        if x.secs ~= y.secs then return x.secs > y.secs end
        return x.name < y.name
    end)
    -- Header: A, event id (blank if tracked without an SF Invite List), minutes tracked, start time, bosses killed.
    -- Rows: name, minutes online in the raid, bosses they were there for. Shadowbot finds the event by start time.
    local lines = { ("A\t%s\t%d\t%d\t%d"):format(a.eventId and tostring(a.eventId) or "",
        math.floor((a.total or 0) / 60 + 0.5), a.started or time(), #(a.bosses or {})) }
    for _, s in ipairs(list) do
        lines[#lines + 1] = ("%s\t%d\t%d"):format(s.name, math.floor(s.secs / 60 + 0.5), s.bosses or 0)
    end
    return SF.Encode(table.concat(lines, "\n"))
end

function SF.Clear()
    db.invite, db.att = nil, nil
    wipe(queue)
    wantRaid = false
    SF.Print("Cleared the invite list and attendance.")
    SF.Changed()
end

function SF.DB() return db end

-- ---------------------------------------------------------------- guild roster (officers)
-- "Export guild roster" reads the whole guild (offline members too) into a code for Shadowbot, which matches it to
-- Discord so roles follow guild ranks. Saved in ShadowforgedDB.roster, so the uploader sends it after a /reload.
-- Officers also export it by themselves a little after each login (see EXPORTS_AFTER; /sfi rosterauto turns it off).
-- An automatic export that finds the same members as last time keeps the old code, so Shadowbot isn't sent it again.
-- Payload: "R\t<guild>\t<members>\t<time>\t<exported by>" then
--          "<name>\t<rank>\t<rank index>\t<level>\t<class>\t<days offline>\t<note>\t<officer note>\t<main>"
-- <main> comes from the Guildo addon if it's installed (players set their main there).
local ROSTER_WAIT = 3          -- seconds to wait for the server's roster before using what we have
local rosterWait

function SF.IsGuildOfficer()
    if not (IsInGuild and IsInGuild()) then return false end
    if CanEditOfficerNote and CanEditOfficerNote() then return true end
    if CanGuildPromote and CanGuildPromote() then return true end
    if CanGuildRemove and CanGuildRemove() then return true end
    if C_GuildInfo and C_GuildInfo.CanEditOfficerNote and C_GuildInfo.CanEditOfficerNote() then return true end
    if IsGuildLeader and IsGuildLeader() then return true end
    return false
end

local function Clean(text)
    return (tostring(text or ""):gsub("[\t\r\n]+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- SF.GuildoMains (character -> main from the Guildo addon) is in Crafts.lua.

local function RequestRoster()
    if C_GuildInfo and C_GuildInfo.GuildRoster then C_GuildInfo.GuildRoster()
    elseif GuildRoster then GuildRoster() end
end

function SF.BuildRosterCode()
    local guildName = GetGuildInfo and GetGuildInfo("player") or ""
    local mains = SF.GuildoMains(guildName)                 -- may pause; the roster below is read without pausing
    local total = GetNumGuildMembers and GetNumGuildMembers() or 0
    local lines = { table.concat({ "R", Clean(guildName), tostring(total), tostring(time()), Clean(UnitName("player")) }, "\t") }
    local count = 0
    for i = 1, total do
        local name, rank, rankIndex, level, _, _, note, officerNote, _, _, classFile = GetGuildRosterInfo(i)
        if name then
            local short = SF.Short(name)
            local days = ""
            if GetGuildRosterLastOnline then
                local y, m, d = GetGuildRosterLastOnline(i)    -- nil while they're online
                if y then days = tostring(y * 365 + (m or 0) * 30 + (d or 0)) end
            end
            lines[#lines + 1] = table.concat({ Clean(short), Clean(rank), tostring(rankIndex or ""), tostring(level or ""),
                Clean(classFile), days, Clean(note), Clean(officerNote), Clean(mains[SF.Key(short)]) }, "\t")
            count = count + 1
        end
    end
    -- Everything but the header line (which holds the time): the same members, ranks and notes give the same sig.
    local sig = table.concat(lines, "\n", 2)
    return SF.Encode(table.concat(lines, "\n")), count, total, sig
end

-- auto: the quiet export after login. No chat unless something needs the officer's attention.
function SF.ExportRoster(auto)
    if not (IsInGuild and IsInGuild()) then if not auto then SF.Print("You're not in a guild.") end return end
    if not SF.IsGuildOfficer() then
        if not auto then SF.Print("Only guild officers can export the guild roster.") end
        return
    end
    if SF.RosterPending() then return end
    local showOffline = GetGuildRosterShowOffline and GetGuildRosterShowOffline()
    if SetGuildRosterShowOffline then SetGuildRosterShowOffline(true) end   -- offline members count too
    rosterWait = { showOffline = showOffline, at = GetTime(), auto = auto }
    RequestRoster()
    if not auto then SF.Print("Reading the guild roster...") end
    SF.Changed()
end

-- The roster is read in one go (in the same frame, so nobody is missed or counted twice if the game re-sorts it);
-- the code is then compressed a little each frame as a background job.
function SF.FinishRoster()
    local w = rosterWait
    if not w then return end
    rosterWait = nil
    SF.Job("roster", function() SF.FinishRosterNow(w) end)
end

function SF.FinishRosterNow(w)
    local code, count, total, sig = SF.BuildRosterCode()
    if w.showOffline == false and SetGuildRosterShowOffline then SetGuildRosterShowOffline(false) end
    if count == 0 then
        if not w.auto then SF.Print("The guild roster came back empty. Open the guild window once, then try again.") end
        SF.Changed()
        return
    end
    if w.auto then
        -- A partial read (the server hadn't sent everyone yet) never replaces a full one, and an unchanged roster
        -- keeps its old code so the uploader doesn't send Shadowbot the same thing again.
        local old = db.roster
        if total > count or (old and old.sig == sig) then
            if old then old.checked = time() end
            SF.Changed()
            return
        end
        db.roster = { code = code, exported = time(), count = count, total = total, sig = sig, auto = true }
        SF.Changed()
        return
    end
    db.roster = { code = code, exported = time(), count = count, total = total, sig = sig }
    if total > count then
        SF.Print(("Only %d of %d members came through. Tick Show Offline Members in the guild window and export again."):format(count, total))
    else
        SF.Print(("Guild roster exported: %d characters. /reload so the uploader sends it, or copy the code."):format(count))
    end
    SF.QueueCrafts()
    SF.QueueGRM()
    if SF.ShowRoster then SF.ShowRoster() end
    SF.Changed()
end

function SF.RosterPending() return rosterWait ~= nil or SF.JobQueued("roster") end

-- ---------------------------------------------------------------- loot log
-- While attendance is tracked, every item someone in the raid receives (epic and better by default, blues too if you
-- tick the box) is saved with the boss it came from. It lives in the raid log next to the attendance code, so the
-- uploader sends it to Shadowbot, which shows loot history next to attendance on shadowforged.gg.
-- Payload: "L\t<event id>\t<log id>\t<raid started>\t<logged by>\t<softres.it id>" then
--          "<time>\t<winner>\t<item id>\t<item name>\t<quality>\t<boss>\t<flags sr,os>\t<awarded to>"
--          and, if Gargul has a soft-reserve list loaded, one line per reserve:
--          "R\t<character>\t<item id>\t<item name>\t<times reserved>\t<plus ones>\t<note>"
-- Gargul's award history (if it's installed) marks items won as SR or off spec, and who they were awarded to.
local MAX_LOOT = 400
local BOSS_WINDOW = 900        -- loot within 15 minutes of a kill counts as that boss's
local QUALITY_BY_COLOUR = { ff9d9d9d = 0, ffffffff = 1, ff1eff00 = 2, ff0070dd = 3, ffa335ee = 4, ffff8000 = 5,
                            ffe6cc80 = 6, ff00ccff = 7 }
local LOOT_RULES = {}
local lastBoss

local function LootPattern(fmt)
    if type(fmt) ~= "string" then return nil end
    local p = fmt:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
    p = p:gsub("%%%%%d%%%$s", "(.+)"):gsub("%%%%s", "(.+)"):gsub("%%%%%d%%%$d", "(%%d+)"):gsub("%%%%d", "(%%d+)")
    return "^" .. p .. "$"
end

local function BuildLootPatterns()
    wipe(LOOT_RULES)
    -- Multiple first: "receives loot: %sx%d." would also match the single-item pattern.
    for _, rule in ipairs({ { LOOT_ITEM_MULTIPLE, false }, { LOOT_ITEM, false },
                            { LOOT_ITEM_SELF_MULTIPLE, true }, { LOOT_ITEM_SELF, true } }) do
        local p = LootPattern(rule[1])
        if p then LOOT_RULES[#LOOT_RULES + 1] = { p, rule[2] } end
    end
end

-- "Name receives loot: [link]." -> winner, item link (nil for anything else)
function SF.ParseLootMessage(msg)
    if type(msg) ~= "string" then return nil end
    for _, rule in ipairs(LOOT_RULES) do
        local a, b = msg:match(rule[1])
        if a then
            if rule[2] then return UnitName("player"), a end
            return SF.Short(a), b
        end
    end
end

-- item link -> id, name, quality
function SF.ItemFromLink(link)
    if type(link) ~= "string" then return nil end
    local id = tonumber(link:match("|Hitem:(%d+)"))
    local name = link:match("|h%[(.-)%]|h")
    if not id or not name then return nil end
    local quality
    if GetItemInfo then
        local ok, _, _, q = pcall(GetItemInfo, link)
        if ok then quality = q end
    end
    if not quality then quality = QUALITY_BY_COLOUR[(link:match("|c(%x%x%x%x%x%x%x%x)") or ""):lower()] end
    return id, name, quality
end

function SF.LootMinQuality()
    return (db and db.options and db.options.lootBlues) and 3 or 4
end

function SF.LootList()
    local entry = SF.CurrentLog()
    return entry and entry.loot and entry.loot.items or {}
end

-- ---- Gargul (soft reserves and awards), read from its saved data; Gargul runs fine without us and vice versa
local function Gargul()
    return type(GargulDB) == "table" and GargulDB or nil
end

-- Gargul's soft-reserve list: { id = softres.it id, rows = { {name, id, item, count, plusOnes, note}, ... } } or nil
function SF.GargulSoftRes()
    local out
    pcall(function()
        local sr = Gargul() and GargulDB.SoftRes
        if type(sr) ~= "table" or type(sr.SoftReserves) ~= "table" then return end
        local meta = type(sr.MetaData) == "table" and sr.MetaData or {}
        local rows = {}
        for _, entry in pairs(sr.SoftReserves) do
            if type(entry) == "table" and type(entry.name) == "string" and type(entry.Items) == "table" then
                local counts, order = {}, {}
                for _, itemID in pairs(entry.Items) do
                    itemID = tonumber(itemID)
                    if itemID and itemID > 0 then
                        if not counts[itemID] then order[#order + 1] = itemID end
                        counts[itemID] = (counts[itemID] or 0) + 1
                    end
                end
                for _, itemID in ipairs(order) do
                    local name = GetItemInfo and GetItemInfo(itemID)
                    rows[#rows + 1] = { name = SF.Short(entry.name), id = itemID, item = type(name) == "string" and name or "",
                                        count = counts[itemID], plusOnes = tonumber(entry.plusOnes) or 0,
                                        note = type(entry.note) == "string" and entry.note or "" }
                end
            end
        end
        if #rows > 0 then out = { id = tostring(meta.id or ""), rows = rows } end
    end)
    return out
end

-- Gargul's awards since a time: list of { t, id, to, sr, os }
function SF.GargulAwards(since)
    local out = {}
    pcall(function()
        local hist = Gargul() and GargulDB.AwardHistory
        if type(hist) ~= "table" then return end
        for _, a in pairs(hist) do
            local t = type(a) == "table" and tonumber(a.timestamp)
            if t and t >= (since or 0) and tonumber(a.itemID) and type(a.awardedTo) == "string" then
                out[#out + 1] = { t = t, id = tonumber(a.itemID), to = SF.Short(a.awardedTo), sr = a.SR and true or false,
                                  os = a.OS and true or false }
            end
        end
    end)
    table.sort(out, function(x, y) return x.t < y.t end)
    return out
end

local AWARD_WINDOW = 600   -- a Gargul award this close to the drop is the same item

-- Match each logged item with a Gargul award of the same item (winner first), so it gets SR / off-spec flags
-- and, when the master looter picked it up and traded it, the real winner.
local function AwardFor(it, awards, used)
    local best
    for i, a in ipairs(awards) do
        if not used[i] and a.id == it.id and math.abs(a.t - it.t) <= AWARD_WINDOW then
            if SF.SameName(a.to, it.name) then best = i break end
            best = best or i
        end
    end
    if best then used[best] = true return awards[best] end
end

function SF.BuildLootCode(entry)
    if not entry then return nil end
    local items = entry.loot and entry.loot.items or {}
    local sr = entry.softres
    if #items == 0 and not (sr and #sr.rows > 0) then return nil end
    local lines = { table.concat({ "L", entry.eventId and tostring(entry.eventId) or "", Clean(entry.id),
        tostring(entry.started or ""), Clean(UnitName("player")), Clean(sr and sr.id) }, "\t") }
    local awards, used = SF.GargulAwards((entry.started or 0) - AWARD_WINDOW), {}
    for _, it in ipairs(items) do
        local a = AwardFor(it, awards, used)
        local flags = {}
        if a and a.sr then flags[#flags + 1] = "sr" end
        if a and a.os then flags[#flags + 1] = "os" end
        lines[#lines + 1] = table.concat({ tostring(it.t), Clean(it.name), tostring(it.id), Clean(it.item),
            tostring(it.q or ""), Clean(it.boss), table.concat(flags, ","), Clean(a and a.to) }, "\t")
    end
    for _, r in ipairs(sr and sr.rows or {}) do
        lines[#lines + 1] = table.concat({ "R", Clean(r.name), tostring(r.id), Clean(r.item), tostring(r.count),
            tostring(r.plusOnes or 0), Clean(r.note) }, "\t")
    end
    return SF.Encode(table.concat(lines, "\n"))
end

-- Take Gargul's current soft reserves and awards into the raid log; rebuild the code only when something changed.
function SF.RefreshLoot()
    local entry = SF.CurrentLog()
    if not entry then return end
    local sr = SF.GargulSoftRes()
    if sr then entry.softres = sr end
    local items = entry.loot and entry.loot.items or {}
    local sig = ("%d:%d:%s:%d"):format(#items, entry.softres and #entry.softres.rows or 0,
        entry.softres and entry.softres.id or "", #SF.GargulAwards((entry.started or 0) - AWARD_WINDOW))
    if sig == entry.lootSig and (entry.loot and entry.loot.code) then return end
    entry.lootSig = sig
    local code = SF.BuildLootCode(entry)
    if code then
        entry.loot = entry.loot or { items = {} }
        entry.loot.code = code
    end
end

function SF.OnBossDown(name)
    if type(name) == "string" and name ~= "" then lastBoss = { name = name, t = time() } end
end

function SF.OnLoot(msg)
    if not (db and db.att and db.att.tracking) or not SF.InRaid() then return end
    local winner, link = SF.ParseLootMessage(msg)
    if not winner then return end
    local id, item, quality = SF.ItemFromLink(link)
    if not id or (quality or 0) < SF.LootMinQuality() then return end
    local entry = SF.CurrentLog()
    if not entry then return end
    entry.loot = entry.loot or { items = {} }
    local t = time()
    local boss = (lastBoss and t - lastBoss.t <= BOSS_WINDOW) and lastBoss.name or ""
    local items = entry.loot.items
    items[#items + 1] = { t = t, name = winner, id = id, item = item, q = quality, boss = boss }
    while #items > MAX_LOOT do table.remove(items, 1) end
    entry.lootSig = nil
    SF.RefreshLoot()
    SF.Changed()
end

function SF.ShowLoot()
    local entry = SF.CurrentLog()
    if entry then SF.RefreshLoot() end
    local items = SF.LootList()
    if not entry or not (entry.loot and entry.loot.code) then
        SF.Print("No loot logged in this raid yet. Loot is logged while attendance is tracked.")
        return
    end
    if entry.softres then
        SF.Print(("Gargul soft reserves included: %d."):format(#entry.softres.rows))
    end
    SF.Print(("Loot this raid (%d):"):format(#items))
    for i = math.max(1, #items - 14), #items do
        local it = items[i]
        SF.Print(("  %s: %s%s"):format(it.name, it.item, it.boss ~= "" and (" (" .. it.boss .. ")") or ""))
    end
    if SF.ShowCode then
        SF.ShowCode(entry.loot.code, "Loot log: press Ctrl+C to copy",
            "The uploader sends it after /reload. Or paste it at shadowforged.gg/loot")
    end
end

-- ---------------------------------------------------------------- events
function SF.Changed()
    if SF.OnChanged then SF.OnChanged() end
end

-- Runs fn safely. An error is passed to the game's error handler (BugSack, /console scriptErrors 1) the first
-- time, then the same error is kept quiet for a minute, so a fault in an event or a timer can never flood the UI
-- with errors ("There are too many errors in your UI") or stop the rest of the addon.
local QUIET_FOR = 60
local reported = {}
function SF.Safe(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then SF.Report(err) end
end

function SF.Report(err)
    err = tostring(err)
    local t = GetTime()
    if reported[err] and t - reported[err] < QUIET_FOR then return end
    reported[err] = t
    local handler = geterrorhandler and geterrorhandler()
    if handler then handler("Shadowforged Companion: " .. err) end
end

-- Crafters (Guildo), guild history (GRM) and the guild roster for the uploader are built once a little after login,
-- out of combat, not when you log out. What Guildo and GRM learn during a session goes up after the next login (or /sfi crafts,
-- /sfi grm right away).
local EXPORTS_AFTER = 45
local exportsAt
function SF.ScheduleExports(after) exportsAt = GetTime() + (after or EXPORTS_AFTER) end

-- ---------------------------------------------------------------- battlegrounds and arenas
-- A battleground or arena puts you in a raid with strangers. None of that is a guild raid, so the addon goes quiet
-- there: no attendance, invites, group moves, popups, chat lines, loot log, recipe sync, exports or bank reads. The
-- window still opens if you click it. Everything picks up again a moment after you leave.
local loginPending = false

local function EnterPvP()
    SF.dormant = true
    local a = db.att
    if a and a.tracking then
        -- Tracking that began a moment ago, with no SF Invite List, started on this battleground's raid: drop it.
        if not a.eventId and a.started and time() - a.started < 60 then
            local entry = SF.CurrentLog()
            for i = #db.log, 1, -1 do
                if db.log[i] == entry then table.remove(db.log, i) end
            end
            db.att = nil
        else
            SF.Sample()               -- a guild raid: counted up to now, then paused
        end
    end
    wipe(queue)
    wantRaid, arranging = false, false
end

local function LeavePvP()
    SF.dormant = false
    local a = db.att
    if a and a.tracking then a.last = time() end   -- time in the battleground isn't counted for anyone
    if loginPending then
        loginPending = false
        if SF.RecipesLogin then SF.RecipesLogin() end
    end
    local inGroup = SF.InGroup()
    if a and a.tracking and not inGroup then
        SF.StopTracking("ended", true)                -- the raid ended while you were away: no popup
    end
    SF.wasInGroup = inGroup
    SF.UpdateStatuses()
    SF.CheckAutoTrack()
    SF.Changed()
end

-- Returns true while the addon should stay quiet.
function SF.CheckDormant()
    if not db then return false end
    local pvp = SF.InPvP()
    if pvp and not SF.dormant then EnterPvP()
    elseif not pvp and SF.dormant then LeavePvP() end
    return SF.dormant
end

local frame = CreateFrame("Frame")
SF.eventFrame = frame
local function Register(event) pcall(frame.RegisterEvent, frame, event) end
Register("ADDON_LOADED")
Register("PLAYER_LOGIN")
Register("PLAYER_LOGOUT")
Register("PLAYER_ENTERING_WORLD")
Register("ZONE_CHANGED_NEW_AREA")
Register("GROUP_ROSTER_UPDATE")
Register("RAID_ROSTER_UPDATE")
Register("PARTY_MEMBERS_CHANGED")
Register("CHAT_MSG_SYSTEM")
Register("ENCOUNTER_END")
Register("BOSS_KILL")
Register("GUILD_ROSTER_UPDATE")
Register("CHAT_MSG_LOOT")
Register("GUILDBANKFRAME_OPENED")                -- guild vault (older clients)
Register("GUILDBANKFRAME_CLOSED")
Register("PLAYER_INTERACTION_MANAGER_FRAME_SHOW") -- guild vault (newer clients)
Register("PLAYER_INTERACTION_MANAGER_FRAME_HIDE")
Register("GUILDBANKLOG_UPDATE")
Register("GUILDBANKBAGSLOTS_CHANGED")
-- Recipes.lua: profession windows (only read when Guildo isn't loaded) and the guild recipe sync
local RECIPE_EVENTS = { CHAT_MSG_ADDON = true, TRADE_SKILL_SHOW = true, TRADE_SKILL_UPDATE = true,
    TRADE_SKILL_LIST_UPDATE = true, CRAFT_SHOW = true, CRAFT_UPDATE = true, SKILL_LINES_CHANGED = true }
for event in pairs(RECIPE_EVENTS) do Register(event) end

-- Optional: after a boss kill, offer to save (a /reload makes WoW write the raid log to disk).
local lastBossPrompt = 0
-- Never assign StaticPopupDialogs itself (not even "= StaticPopupDialogs or {}"): rewriting a Blizzard global taints it,
-- and the Escape key's game menu then can't call protected functions ("AddOn 'Shadowforged' tried to call the
-- protected function 'SpellStopCasting()'"). Adding our own entries to it is fine.
local Dialogs = StaticPopupDialogs or {}
Dialogs.SHADOWFORGED_CLEAR = {
    text = "Clear the SF Invite List and this raid's attendance from the window?\n"
        .. "(Raids already saved for the uploader stay saved.)",
    button1 = YES or "Yes",
    button2 = NO or "No",
    OnAccept = function() SF.Clear() end,
    timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
}
Dialogs.SHADOWFORGED_RAIDOVER = {
    text = "Raid over. Attendance is saved and the uploader sends it when you log out.\n"
        .. "Send it now? (This reloads your UI. It takes a few seconds.)",
    button1 = "Save and upload",
    button2 = "Later",
    OnAccept = function() ReloadUI() end,
    timeout = 120, whileDead = true, hideOnEscape = true, preferredIndex = 3,
}
Dialogs.SHADOWFORGED_SAVE = {
    text = "Boss down! Save the attendance log to disk now?\n(This reloads your UI. It takes a few seconds.)",
    button1 = "Save now",
    button2 = "Not now",
    OnAccept = function() ReloadUI() end,
    timeout = 60, whileDead = true, hideOnEscape = true, preferredIndex = 3,
}

function SF.OnBossKill(success)
    if SF.dormant or not success or not db.options.savePrompt or not (db.att and db.att.tracking) then return end
    if GetTime() - lastBossPrompt < 30 then return end   -- ENCOUNTER_END and BOSS_KILL both fire
    lastBossPrompt = GetTime()
    SF.Sample()
    if InCombatLockdown and InCombatLockdown() then
        SF.Print("Boss down. Type /sfi save after combat to save the attendance log to disk.")
    elseif StaticPopup_Show then
        StaticPopup_Show("SHADOWFORGED_SAVE")
    end
end

local function OnEvent(event, arg1, ...)
    if event == "ADDON_LOADED" and arg1 == ADDON then
        ShadowforgedDB = ShadowforgedDB or {}
        db = ShadowforgedDB
        db.minimap = db.minimap or {}
        db.log = db.log or {}
        db.options = db.options or {}
        BuildPatterns()
        BuildLootPatterns()
    elseif event == "PLAYER_LOGIN" then
        SF.wasInGroup = SF.InGroup()
        if SF.SetupUI then SF.SetupUI() end
        SF.ScheduleExports()                           -- runs once you're out of a battleground
        if SF.InPvP() then                             -- logged in (or /reload) inside a battleground
            SF.dormant, loginPending = true, true
            wipe(queue)
            SF.Changed()
            return
        end
        SF.UpdateStatuses()
        SF.CheckAutoTrack()
        SF.Changed()
        if SF.RecipesLogin then SF.RecipesLogin() end
    elseif event == "PLAYER_LOGOUT" then
        -- Nothing heavy here: compressing a big guild's crafters and history while the game is closing could stall
        -- logging out for many seconds. They're built a little after login instead (see EXPORTS_AFTER).
        if SF.TitanDefaults then pcall(SF.TitanDefaults) end
    elseif not db or SF.CheckDormant() then
        return                                         -- battleground or arena: ignore everything else
    elseif event == "PLAYER_ENTERING_WORLD" or event == "ZONE_CHANGED_NEW_AREA" then
        return                                         -- only here so CheckDormant notices zoning in and out
    elseif RECIPE_EVENTS[event] then
        if db and SF.RecipesEvent then SF.RecipesEvent(event, arg1, ...) end
    elseif event == "ENCOUNTER_END" then
        local name, _, _, success = ...                         -- args: encounterID, name, difficulty, size, success
        if success == 1 then SF.OnBossDown(name); SF.RecordBoss(name) end
        if db then SF.OnBossKill(success == 1) end
    elseif event == "BOSS_KILL" then
        SF.OnBossDown((...))                                    -- args: encounterID, name
        SF.RecordBoss((...))
        if db then SF.OnBossKill(true) end
    elseif event == "CHAT_MSG_LOOT" then
        if db and arg1 then SF.OnLoot(arg1) end
    elseif event == "GUILD_ROSTER_UPDATE" then
        if rosterWait and GetTime() - rosterWait.at > 0.2 then SF.FinishRoster() end
    elseif event == "GUILDBANKFRAME_OPENED" or event == "GUILDBANKFRAME_CLOSED"
        or event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" or event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" then
        local banker = Enum and Enum.PlayerInteractionType and Enum.PlayerInteractionType.GuildBanker or 10
        local opened = event == "GUILDBANKFRAME_OPENED" or event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW"
        if event:find("^GUILDBANK") or arg1 == banker then
            if db and opened and not SF.bankOpen then SF.OnBankOpened()
            elseif db and not opened and SF.bankOpen then SF.OnBankClosed() end
        end
    elseif event == "GUILDBANKLOG_UPDATE" or event == "GUILDBANKBAGSLOTS_CHANGED" then
        SF.BankDataArrived()
    elseif event == "CHAT_MSG_SYSTEM" then
        if db and db.invite and arg1 then SF.OnSystemMessage(arg1) end
    elseif db then  -- roster changed
        SF.Sample()
        SF.UpdateStatuses()
        local inGroup = SF.InGroup()
        -- You left the raid, or it disbanded, while tracking: stop. The uploader sends it; no code to copy.
        if SF.wasInGroup and not inGroup and db.att and db.att.tracking then
            SF.StopTracking("ended")
            wantRaid = false
            wipe(queue)
        end
        SF.wasInGroup = inGroup
        SF.CheckAutoTrack()
        SF.Changed()
    end
end
frame:SetScript("OnEvent", function(_, event, ...) SF.Safe(OnEvent, event, ...) end)

local sinceSample, sinceZoneCheck = 0, 0
local function OnUpdate(elapsed)
    if not db then return end
    sinceZoneCheck = sinceZoneCheck + elapsed
    if sinceZoneCheck >= 1 then
        sinceZoneCheck = 0
        SF.CheckDormant()
    end
    if SF.dormant then return end
    if exportsAt and GetTime() >= exportsAt and not (InCombatLockdown and InCombatLockdown()) then
        exportsAt = nil
        -- One after another, a few milliseconds a frame (Jobs.lua). All at once this was a 0.2 s freeze.
        if SF.ReadOwnProfessions then pcall(SF.ReadOwnProfessions) end
        SF.QueueCrafts()
        SF.QueueGRM()
        if db.options.rosterAuto ~= false then pcall(SF.ExportRoster, true) end
    end
    ProcessQueue()
    ProcessGroups()
    if rosterWait and GetTime() - rosterWait.at >= ROSTER_WAIT then SF.FinishRoster() end
    SF.BankTick()
    if SF.RecipesTick then SF.RecipesTick() end
    if SF.SyncLogTick then SF.SyncLogTick() end
    SF.JobsTick()
    sinceSample = sinceSample + elapsed
    if sinceSample >= SAMPLE_EVERY then
        sinceSample = 0
        SF.Sample()
        SF.UpdateStatuses()
        SF.Changed()
    end
end
frame:SetScript("OnUpdate", function(_, elapsed) SF.Safe(OnUpdate, elapsed) end)

-- ---------------------------------------------------------------- slash command
SLASH_SHADOWFORGED1, SLASH_SHADOWFORGED2 = "/sfi", "/shadowforged"
SlashCmdList.SHADOWFORGED = function(msg)
    local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    cmd = (cmd or ""):lower()
    if cmd == "" or cmd == "show" then
        if SF.Toggle then SF.Toggle() end
    elseif (msg or ""):find("!SF:", 1, true) or (msg or ""):find("SFI1;", 1, true) then
        local ok, err = SF.Import(msg)
        if not ok then SF.Print(err) end
    elseif cmd == "import" then
        local ok, err = SF.Import(rest)
        if not ok then SF.Print(err) end
    elseif cmd == "invite" then
        SF.InviteAll()
    elseif cmd == "start" then
        SF.StartTracking()
    elseif cmd == "stop" or cmd == "end" then
        SF.StopTracking()
    elseif cmd == "autotrack" then
        db.options.autoTrack = db.options.autoTrack == false
        SF.Print(db.options.autoTrack and "Attendance tracking starts by itself when you lead or assist a raid."
            or "Attendance tracking no longer starts by itself. Press Start tracking in the window when you want it.")
        if db.options.autoTrack then SF.CheckAutoTrack() end
        SF.Changed()
    elseif cmd == "endprompt" then
        db.options.endPrompt = db.options.endPrompt == false
        SF.Print(db.options.endPrompt and "When a raid ends you'll be offered to save and upload right away."
            or "No popup when a raid ends. The uploader sends attendance when you log out.")
        SF.Changed()
    elseif cmd == "export" then
        if SF.ShowExport then SF.ShowExport() end
    elseif cmd == "clear" then
        SF.Clear()
    elseif cmd == "save" then
        SF.Sample()
        ReloadUI()
    elseif cmd == "saveprompt" then
        db.options.savePrompt = not db.options.savePrompt
        SF.Print(db.options.savePrompt and "After each boss kill you'll be asked to save the attendance log."
            or "No more save prompts after boss kills.")
        SF.Changed()
    elseif cmd == "groups" then
        SF.ArrangeGroups()
    elseif cmd == "autogroups" then
        db.options.autoGroups = not db.options.autoGroups
        SF.Print(db.options.autoGroups and "People will be moved to their planned raid groups as they join."
            or "Stopped moving people into groups automatically.")
        SF.Changed()
    elseif cmd == "roster" then
        SF.ExportRoster()
    elseif cmd == "rosterauto" then
        db.options.rosterAuto = db.options.rosterAuto == false
        SF.Print(db.options.rosterAuto and "The guild roster is exported by itself a little after you log in (officers)."
            or "The guild roster is no longer exported by itself. Press Export guild roster when you want it.")
        SF.Changed()
    elseif cmd == "grm" then
        SF.GRMCommand()
    elseif cmd == "crafts" then
        SF.CraftsCommand()
    elseif cmd == "recipes" then
        SF.RecipesCommand()
    elseif cmd == "recipesync" then
        db.options.recipeSync = db.options.recipeSync == false
        SF.Print(db.options.recipeSync and "Sharing recipes with guild officers is on."
            or "Sharing recipes with guild officers is off. /sfi recipesync turns it back on.")
    elseif cmd == "synclog" then
        SF.SyncLogCommand()
    elseif cmd == "syncchat" then
        rest = (rest or ""):lower()
        SF.SyncChatToggle(rest == "on" or (rest ~= "off" and nil))
    elseif cmd == "oneforall" then
        SF.OneForAllCommand((rest or ""):lower())
    elseif cmd == "loot" then
        SF.ShowLoot()
    elseif cmd == "lootblues" then
        db.options.lootBlues = not db.options.lootBlues
        SF.Print(db.options.lootBlues and "Logging blue (rare) items as well as epics." or "Logging epic and better items only.")
        SF.Changed()
    elseif cmd == "bankauto" then
        db.options.bankAuto = db.options.bankAuto == false
        SF.Print(db.options.bankAuto and "The guild bank log is read each time you open the guild vault (officers)."
            or "The guild bank log is no longer read when you open the vault. /sfi bankauto turns it back on.")
        SF.Changed()
    elseif cmd == "bankcheck" then
        SF.BankCheck()
    elseif cmd == "minimap" then
        if SF.ToggleMinimap then SF.ToggleMinimap() end
    else
        SF.Print("/sfi opens the window. Also: /sfi invite, /sfi groups, /sfi autogroups, /sfi start, /sfi end, /sfi autotrack, /sfi endprompt, /sfi export, /sfi save, /sfi saveprompt, /sfi clear, /sfi roster, /sfi rosterauto, /sfi crafts, /sfi recipes, /sfi recipesync, /sfi synclog, /sfi syncchat, /sfi oneforall, /sfi grm, /sfi loot, /sfi lootblues, /sfi bankauto, /sfi bankcheck, /sfi minimap")
    end
end
