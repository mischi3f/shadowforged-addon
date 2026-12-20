-- Guild bank log: what went in and out of the guild vault (items and gold), and what's in it now, for the
-- Guild bank page on shadowforged.gg.
-- When a guild officer opens the vault, the addon asks the server for every tab's log, the gold log and each tab's
-- contents, then keeps the entries in ShadowforgedDB.bank. The game only shows the last 25 entries per tab, so each
-- visit adds the new ones to what was kept before; the website keeps the full history.
-- The uploader sends the saved code when WoW saves (log out, exit or /reload).
-- Payload: "B\t<guild>\t<scanned at>\t<scanned by>\t<gold in copper>\t<tabs>" then
--          "T\t<tab>\t<tab name>"                                               one per tab you can see
--          "I\t<tab>\t<item id>\t<item name>\t<count>\t<quality>"              what's in each tab now
--          "X\t<tab>\t<time>\t<type>\t<who>\t<item id>\t<item name>\t<count>\t<to tab>\t<precision>\t<quality>"   item log
--          "M\t<time>\t<type>\t<who>\t<copper>\t<precision>"                                 gold log
-- Times are the game's "x hours ago" (or "x days ago") turned into a date; <precision> is how rough, in seconds.
local ADDON, SF = ...

local QUERY_GAP = 0.4          -- seconds between server queries
local SETTLE = 2.5             -- seconds to wait for the answers after the last query
local MAX_ENTRIES = 400        -- kept per tab and for gold
local MAX_AGE = 400 * 86400    -- older entries are dropped
local MAX_CODE = 60000         -- the website takes uploads up to 64 KB
local MATCH_HOURS = 3          -- the same entry seen on two visits: times this close (plus a bit for old ones)

local scan                     -- the scan in progress: { queue = {...}, next = GetTime(), done = time }

local function Clean(text)
    return (tostring(text or ""):gsub("[\t\r\n]+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

function SF.BankSupported()
    return GetNumGuildBankTabs ~= nil and QueryGuildBankLog ~= nil and GetGuildBankTransaction ~= nil
end

local function MoneyTab()
    return (MAX_GUILDBANK_TABS or 6) + 1     -- the gold log is the tab after the last one
end

local function NumTabs()
    local ok, n = pcall(GetNumGuildBankTabs)
    return ok and tonumber(n) or 0
end

-- "x years, months, days, hours ago" -> (time, how precise in seconds). The vault shows "10 hours ago" or "3 days ago";
-- when the game gives only days (or months), the time is put mid-way through that day and marked as rough.
local function Ago(now, y, m, d, h)
    y, m, d, h = tonumber(y) or 0, tonumber(m) or 0, tonumber(d) or 0, tonumber(h) or 0
    local t = now - (((y * 365 + m * 30 + d) * 24 + h) * 3600)
    if h > 0 or (y == 0 and m == 0 and d == 0) then return t, 3600 end
    if d > 0 then return t - 43200, 86400 end
    if m > 0 then return t - 15 * 86400, 30 * 86400 end
    return t - 182 * 86400, 365 * 86400
end

local QUALITY_BY_COLOUR = { ff9d9d9d = 0, ffffffff = 1, ff1eff00 = 2, ff0070dd = 3, ffa335ee = 4, ffff8000 = 5,
                            ffe6cc80 = 6, ff00ccff = 7 }

-- (item id, name, quality 0-7 or nil). Quality from the game's item info, else the link's colour.
local function ItemFromLink(link)
    if type(link) ~= "string" then return 0, "", nil end
    local id = tonumber(link:match("item:(%d+)")) or 0
    local name = link:match("%[(.-)%]") or ""
    local quality
    if GetItemInfo then
        local ok, _, _, q = pcall(GetItemInfo, link)
        if ok and type(q) == "number" then quality = q end
    end
    if not quality then quality = QUALITY_BY_COLOUR[(link:match("|c(%x%x%x%x%x%x%x%x)") or ""):lower()] end
    return id, name, quality
end

local function ItemSig(e) return table.concat({ e.type or "", SF.Key(e.who or ""), e.id or 0, e.count or 0, e.to or 0 }, "|") end
local function MoneySig(e) return table.concat({ e.type or "", SF.Key(e.who or ""), e.amount or 0 }, "|") end

-- Adds the entries in `window` (what the game shows now) that aren't already in `stored`. An entry counts as already
-- there when one with the same type, player, item and count has a time close to it and isn't matched to another one,
-- so two identical deposits stay two. Returns how many were added.
function SF.BankMerge(stored, window, money, now)
    local sig = money and MoneySig or ItemSig
    local bySig = {}
    for _, e in ipairs(stored) do
        local s = sig(e)
        bySig[s] = bySig[s] or {}
        table.insert(bySig[s], e)
    end
    local used, added = {}, 0
    for _, w in ipairs(window) do
        local base = MATCH_HOURS * 3600 + math.max(0, (now or w.t) - w.t) * 0.04
        local best, bestGap
        for _, e in ipairs(bySig[sig(w)] or {}) do
            local gap = math.abs(e.t - w.t)
            local tol = base + math.max(e.g or 3600, w.g or 3600)
            if not used[e] and gap <= tol and (not bestGap or gap < bestGap) then best, bestGap = e, gap end
        end
        if best then
            used[best] = true
            if (w.g or 3600) < (best.g or 3600) then best.t, best.g = w.t, w.g end   -- a closer time this visit
            if best.q == nil then best.q = w.q end
        else
            w.n = #stored + 1
            stored[#stored + 1] = w
            added = added + 1
        end
    end
    table.sort(stored, function(a, b) if a.t ~= b.t then return a.t < b.t end return (a.n or 0) < (b.n or 0) end)
    for i, e in ipairs(stored) do e.n = i end
    local cutoff = (now or 0) - MAX_AGE
    while #stored > 0 and (#stored > MAX_ENTRIES or stored[1].t < cutoff) do table.remove(stored, 1) end
    for i, e in ipairs(stored) do e.n = i end
    return added
end

local function Bank(guild)
    local db = SF.DB()
    db.bank = db.bank or {}
    local b = db.bank
    if b.guild ~= guild then          -- another guild (an alt): start over, the website keeps the old one
        wipe(b)
        b.guild = guild
    end
    b.logs = b.logs or {}
    b.money = b.money or {}
    return b
end

local function ReadItemLog(tab, now)
    local out = {}
    local ok, n = pcall(GetNumGuildBankTransactions, tab)
    for i = 1, (ok and tonumber(n) or 0) do
        local ok2, kind, who, link, count, tab1, tab2, y, m, d, h = pcall(GetGuildBankTransaction, tab, i)
        if ok2 and kind then
            local id, name, q = ItemFromLink(link)
            local to = (kind == "move" and tonumber(tab2)) or 0
            local t, g = Ago(now, y, m, d, h)
            out[#out + 1] = { t = t, g = g, q = q, type = Clean(kind), who = Clean(who or "?"), id = id,
                              item = Clean(name), count = tonumber(count) or 1, to = to, n = i }
        end
    end
    return out
end

local function ReadMoneyLog(now)
    local out = {}
    if not GetNumGuildBankMoneyTransactions or not GetGuildBankMoneyTransaction then return out end
    local ok, n = pcall(GetNumGuildBankMoneyTransactions)
    for i = 1, (ok and tonumber(n) or 0) do
        local ok2, kind, who, amount, y, m, d, h = pcall(GetGuildBankMoneyTransaction, i)
        if ok2 and kind then
            local t, g = Ago(now, y, m, d, h)
            out[#out + 1] = { t = t, g = g, type = Clean(kind), who = Clean(who or "?"),
                              amount = tonumber(amount) or 0, n = i }
        end
    end
    return out
end

local function ReadContents(tab)
    local items, order = {}, {}
    if not GetGuildBankItemLink then return order end
    for slot = 1, (MAX_GUILDBANK_SLOTS_PER_TAB or 98) do
        local ok, link = pcall(GetGuildBankItemLink, tab, slot)
        if ok and link then
            local _, count = nil, 1
            if GetGuildBankItemInfo then _, count = GetGuildBankItemInfo(tab, slot) end
            local id, name, q = ItemFromLink(link)
            local key = id > 0 and id or name
            if not items[key] then
                items[key] = { id = id, item = Clean(name), count = 0, q = q }
                order[#order + 1] = items[key]
            end
            items[key].count = items[key].count + (tonumber(count) or 1)
        end
    end
    return order
end

function SF.BuildBankCode(b, limit)
    limit = limit or MAX_ENTRIES
    local lines = { table.concat({ "B", Clean(b.guild), tostring(b.scanned or 0), Clean(b.by), tostring(b.gold or 0),
                                   tostring(#(b.tabs or {})) }, "\t") }
    for i, tab in ipairs(b.tabs or {}) do
        lines[#lines + 1] = table.concat({ "T", tostring(tab.tab or i), Clean(tab.name) }, "\t")
        for _, it in ipairs(tab.items or {}) do
            lines[#lines + 1] = table.concat({ "I", tostring(tab.tab or i), tostring(it.id), Clean(it.item), tostring(it.count),
                                               it.q and tostring(it.q) or "" }, "\t")
        end
    end
    for tab, log in pairs(b.logs or {}) do
        for i = math.max(1, #log - limit + 1), #log do
            local e = log[i]
            lines[#lines + 1] = table.concat({ "X", tostring(tab), tostring(e.t), e.type, Clean(e.who), tostring(e.id or 0),
                                               Clean(e.item), tostring(e.count or 1), tostring(e.to or 0), tostring(e.g or 3600),
                                               e.q and tostring(e.q) or "" }, "\t")
        end
    end
    local money = b.money or {}
    for i = math.max(1, #money - limit + 1), #money do
        local e = money[i]
        lines[#lines + 1] = table.concat({ "M", tostring(e.t), e.type, Clean(e.who), tostring(e.amount or 0), tostring(e.g or 3600) }, "\t")
    end
    return SF.Encode(table.concat(lines, "\n"), SF.BULK)
end

-- Reads everything the server sent and saves it with the new log entries added.
function SF.FinishBankScan()
    local s = scan
    scan = nil
    if not s then return end
    local guild = GetGuildInfo and GetGuildInfo("player") or ""
    local b = Bank(Clean(guild))
    local now = time()
    local added = 0
    b.tabs = {}
    for _, tab in ipairs(s.tabs) do
        local log = b.logs[tab.tab] or {}
        b.logs[tab.tab] = log
        added = added + SF.BankMerge(log, ReadItemLog(tab.tab, now), false, now)
        b.tabs[#b.tabs + 1] = { tab = tab.tab, name = tab.name, items = ReadContents(tab.tab) }
    end
    if s.money then added = added + SF.BankMerge(b.money, ReadMoneyLog(now), true, now) end
    local ok, gold = pcall(GetGuildBankMoney)
    b.gold = ok and tonumber(gold) or b.gold or 0
    b.scanned, b.by = now, Clean(UnitName("player"))
    b.added = added
    -- The vault is read above, all at once; the code is compressed a little each frame (Jobs.lua).
    SF.Job("bank", function()
        local limit, code = MAX_ENTRIES
        repeat
            code = SF.BuildBankCode(b, limit)
            limit = math.floor(limit / 2)
        until #code <= MAX_CODE or limit < 10
        b.code = code
        local nLog = #b.money
        for _, log in pairs(b.logs) do nLog = nLog + #log end
        SF.Print(("Guild bank log saved: %d new entr%s, %d kept, %d tab%s. The uploader sends it after you log out or /reload (WoW only saves addon data then).")
            :format(added, added == 1 and "y" or "ies", nLog, #b.tabs, #b.tabs == 1 and "" or "s"))
        SF.Changed()
    end)
end

function SF.BankOpen()
    if SF.bankOpen then return true end
    return GuildBankFrame ~= nil and GuildBankFrame.IsShown ~= nil and GuildBankFrame:IsShown() and true or false
end

function SF.BankScanning() return scan ~= nil end

-- Asks the server for each tab's contents and log, and the gold log. The answers come in over a second or two.
function SF.ScanBank(quiet)
    if not SF.BankSupported() then
        if not quiet then SF.Print("This game client has no guild bank log for addons to read.") end
        return
    end
    if not SF.BankOpen() then
        if not quiet then SF.Print("Open the guild vault first.") end
        return
    end
    if scan then return end
    local tabs, queue = {}, {}
    local current = GetCurrentGuildBankTab and GetCurrentGuildBankTab() or nil
    for tab = 1, NumTabs() do
        local ok, name, _, viewable = pcall(GetGuildBankTabInfo, tab)
        if ok and viewable ~= false then
            tabs[#tabs + 1] = { tab = tab, name = Clean(name ~= "" and name or ("Tab " .. tab)) }
            if QueryGuildBankTab and tab ~= current then queue[#queue + 1] = { QueryGuildBankTab, tab } end
            queue[#queue + 1] = { QueryGuildBankLog, tab }
        end
    end
    local money = GetNumGuildBankMoneyTransactions ~= nil
    if money then queue[#queue + 1] = { QueryGuildBankLog, MoneyTab() } end
    if current and QueryGuildBankTab then queue[#queue + 1] = { QueryGuildBankTab, current } end  -- the tab on screen last
    if #tabs == 0 and not money then
        if not quiet then SF.Print("You can't see any guild bank tabs.") end
        return
    end
    scan = { tabs = tabs, money = money, queue = queue, nextAt = GetTime(), doneAt = nil }
    if not quiet then SF.Print("Reading the guild bank log...") end
    SF.Changed()
end

function SF.BankTick()
    local s = scan
    if not s then return end
    local now = GetTime()
    if #s.queue > 0 then
        if now >= s.nextAt then
            local q = table.remove(s.queue, 1)
            pcall(q[1], q[2])
            s.nextAt = now + QUERY_GAP
            if #s.queue == 0 then s.doneAt = now + SETTLE end
        end
    elseif s.doneAt and now >= s.doneAt then
        SF.FinishBankScan()
    end
end

-- More answers arrived: wait a little longer before reading.
function SF.BankDataArrived()
    if scan and scan.doneAt then scan.doneAt = math.max(scan.doneAt, GetTime() + 0.8) end
end

function SF.OnBankOpened()
    SF.bankOpen = true
    local db = SF.DB()
    if db.options.bankAuto ~= false and SF.IsGuildOfficer() then SF.ScanBank(true) end
    SF.Changed()
end

function SF.OnBankClosed()
    SF.bankOpen = false
    if scan and #scan.queue > 0 then scan = nil end   -- closed before we asked for everything: try again next time
    SF.Changed()
end

-- For /sfi bankcheck: which guild bank functions this game client has.
function SF.BankCheck()
    local names = { "GetNumGuildBankTabs", "GetGuildBankTabInfo", "QueryGuildBankTab", "QueryGuildBankLog",
        "GetNumGuildBankTransactions", "GetGuildBankTransaction", "GetNumGuildBankMoneyTransactions",
        "GetGuildBankMoneyTransaction", "GetGuildBankItemLink", "GetGuildBankMoney" }
    local missing = {}
    for _, n in ipairs(names) do if _G[n] == nil then missing[#missing + 1] = n end end
    if #missing == 0 then
        SF.Print(("All guild bank functions are there (%d tabs, money log tab %d)."):format(NumTabs(), MoneyTab()))
    else
        SF.Print("Missing guild bank functions: " .. table.concat(missing, ", "))
    end
end
