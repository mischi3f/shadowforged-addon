-- The Shadowforged window, the minimap button and the Titan Panel / LibDataBroker launcher.
local ADDON, SF = ...

local ICON = "Interface\\AddOns\\Shadowforged\\Media\\icon"
local GOLD = "|cffc8a24a"
local W = 420
local PART = 3900   -- Discord text boxes take 4000 characters, so longer codes are shown in parts

local STATUS = {   -- status -> colour, label
    joined   = { "|cff40ff40", "In raid" },
    invited  = { "|cffffd100", "Invited" },
    declined = { "|cffff4040", "Declined" },
    notfound = { "|cffff8040", "Offline or wrong name" },
    busy     = { "|cffff8040", "In another group" },
    noanswer = { "|cffa0a0a0", "No answer" },
    left     = { "|cffa0a0a0", "Left the raid" },
    waiting  = { "|cffffffff", "Not invited yet" },
}
local ORDER = { "joined", "invited", "waiting", "declined", "busy", "notfound", "noanswer", "left" }

local function Fill(tex, r, g, b, a)
    if tex.SetColorTexture then tex:SetColorTexture(r, g, b, a) else tex:SetTexture(r, g, b, a) end
end

local function Button(parent, text, width)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width or 120, 24)
    b:SetText(text)
    return b
end

local function Minutes(secs)
    local m = math.floor((secs or 0) / 60 + 0.5)
    if m >= 60 then return ("%dh %02dm"):format(math.floor(m / 60), m % 60) end
    return m .. "m"
end

-- ---------------------------------------------------------------- summary (tooltip, Titan text)
function SF.Summary()
    local db = SF.DB()
    if not db or not db.invite then return "No SF Invite List loaded" end
    local c = SF.Counts()
    return ("%d/%d in raid"):format(c.joined or 0, c.total)
end

-- ---------------------------------------------------------------- copy popup (export)
local popup
local function CopyPopup()
    if popup then return popup end
    local f = CreateFrame("Frame", nil, UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    f:SetSize(460, 120)
    f:SetPoint("CENTER", 0, 120)
    f:SetFrameStrata("DIALOG")
    f:EnableMouse(true)
    if f.SetBackdrop then
        f:SetBackdrop({ bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
                        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
                        tile = true, tileSize = 32, edgeSize = 32,
                        insets = { left = 11, right = 12, top = 12, bottom = 11 } })
    else
        Fill(f:CreateTexture(nil, "BACKGROUND"), 0, 0, 0, 0.9)
    end
    f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    f.title:SetPoint("TOP", 0, -18)
    f.title:SetText("Attendance code: press Ctrl+C to copy")
    f.hint = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.hint:SetPoint("TOP", f.title, "BOTTOM", 0, -4)
    f.hint:SetText("Then in Discord: the event's gear button > SF Invite List > Upload attendance")
    local box = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
    box:SetSize(400, 24)
    box:SetPoint("TOP", f.hint, "BOTTOM", 0, -8)
    box:SetAutoFocus(false)
    box:SetMaxLetters(0)
    box:SetScript("OnEscapePressed", function() f:Hide() end)
    box:SetScript("OnEnterPressed", function() f:Hide() end)
    box:SetScript("OnTextChanged", function(self, user)   -- keep the code intact if someone types in it
        if user and f.code then self:SetText(f.code) self:HighlightText() end
    end)
    box:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)
    f.box = box
    local close = Button(f, CLOSE or "Close", 90)
    close:SetPoint("BOTTOM", 0, 14)
    close:SetScript("OnClick", function() f:Hide() end)
    f.next = Button(f, "Next part", 100)
    f.next:SetPoint("LEFT", close, "RIGHT", 8, 0)
    f.next:SetScript("OnClick", function() SF.ShowPart(f.part + 1) end)
    f.next:Hide()
    f:Hide()
    popup = f
    return f
end

-- Show a code to copy. A code longer than one Discord box is shown in parts (the bot joins them back up).
function SF.ShowCode(code, title, hint)
    local f = CopyPopup()
    f.parts = {}
    for i = 1, #code, PART do f.parts[#f.parts + 1] = code:sub(i, i + PART - 1) end
    f.baseTitle = title or "Attendance code: press Ctrl+C to copy"
    f.hint:SetText(hint or "Then in Discord: the event's gear button > SF Invite List > Upload attendance")
    SF.ShowPart(1)
end

function SF.ShowPart(i)
    local f = CopyPopup()
    if not f.parts or not f.parts[i] then return end
    f.part, f.code = i, f.parts[i]
    local n = #f.parts
    f.title:SetText(n > 1 and (f.baseTitle .. (" (part %d of %d)"):format(i, n)) or f.baseTitle)
    if i < n then f.next:Show() else f.next:Hide() end
    f:Show()
    f.box:SetText(f.code)
    f.box:SetFocus()
    f.box:HighlightText()
end

function SF.ShowRoster()
    local r = SF.DB().roster
    if not r or not r.code then
        SF.Print("No guild roster exported yet. Press Export guild roster (officers).")
        return
    end
    SF.ShowCode(r.code, "Guild roster: press Ctrl+C to copy",
        "The uploader sends it after /reload. Or paste it at shadowforged.gg/roster")
end

function SF.ShowExport()
    local code = SF.ExportAttendance()
    if not code then
        SF.Print("No attendance yet. Start tracking (or press Invite all) while you're in the raid.")
        return
    end
    SF.ShowCode(code)
end

-- ---------------------------------------------------------------- main window
local main

local function CreateMain()
    local f
    pcall(function() f = CreateFrame("Frame", nil, UIParent, "BasicFrameTemplateWithInset") end)
    local templated = f ~= nil
    if not f then
        f = CreateFrame("Frame", nil, UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
        if f.SetBackdrop then
            f:SetBackdrop({ bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
                            edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
                            tile = true, tileSize = 32, edgeSize = 32,
                            insets = { left = 11, right = 12, top = 12, bottom = 11 } })
        end
        local x = CreateFrame("Button", nil, f, "UIPanelCloseButton")
        x:SetPoint("TOPRIGHT", -4, -4)
        f.CloseButton = x
    end
    -- The template X calls HideUIPanel, which goes through Blizzard's secure panel manager and is
    -- blocked in combat. Our window is a plain frame, so hide it directly: works in combat too.
    if type(f.CloseButton) == "table" and f.CloseButton.SetScript then
        f.CloseButton:SetScript("OnClick", function() f:Hide() end)
    end
    _G.ShadowforgedFrame = f
    tinsert(UISpecialFrames, "ShadowforgedFrame")   -- Escape closes it
    f:SetSize(W, 760)
    f:SetPoint("CENTER")
    f:SetFrameStrata("HIGH")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)

    -- Version, small, bottom right. Read from the .toc so it always matches the installed release.
    local getMeta = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
    local ver = getMeta and getMeta("Shadowforged", "Version")
    if type(ver) ~= "string" or ver == "" or ver:find("@", 1, true) then ver = "dev" end
    f.version = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    f.version:SetPoint("BOTTOMRIGHT", -12, 8)
    f.version:SetText("v" .. ver)
    SF.version = ver

    local title = f.TitleText
    if type(title) ~= "table" then
        title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        title:SetPoint("TOP", 0, -16)
    end
    title:SetText(GOLD .. "Shadowforged|r Companion")

    local top = templated and -30 or -36
    local logo = f:CreateTexture(nil, "ARTWORK")
    logo:SetSize(40, 40)
    logo:SetPoint("TOPLEFT", 14, top - 2)
    logo:SetTexture(ICON)

    f.event = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    f.event:SetPoint("TOPLEFT", logo, "TOPRIGHT", 10, -2)
    f.event:SetPoint("RIGHT", -14, 0)
    f.event:SetJustifyH("LEFT")
    f.sub = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.sub:SetPoint("TOPLEFT", f.event, "BOTTOMLEFT", 0, -4)
    f.sub:SetPoint("RIGHT", -14, 0)
    f.sub:SetJustifyH("LEFT")

    -- 1. paste box
    local step1 = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    step1:SetPoint("TOPLEFT", 16, top - 52)
    step1:SetText("1. Paste the SF Invite List from Shadowbot")
    -- A clearly outlined input box (tooltip-style border) so it's obvious where to paste.
    local holder = CreateFrame("Frame", nil, f, BackdropTemplateMixin and "BackdropTemplate" or nil)
    holder:SetPoint("TOPLEFT", step1, "BOTTOMLEFT", 0, -6)
    holder:SetSize(W - 32, 48)
    if holder.SetBackdrop then
        holder:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
                             edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                             tile = true, tileSize = 16, edgeSize = 14,
                             insets = { left = 3, right = 3, top = 3, bottom = 3 } })
        holder:SetBackdropColor(0, 0, 0, 0.85)
        holder:SetBackdropBorderColor(0.78, 0.64, 0.29, 0.9)   -- guild gold
    else
        Fill(holder:CreateTexture(nil, "BACKGROUND"), 0, 0, 0, 0.85)
    end
    local paste = CreateFrame("EditBox", nil, holder)
    paste:SetPoint("TOPLEFT", 8, -6)
    paste:SetPoint("BOTTOMRIGHT", -8, 6)
    paste:SetMultiLine(true)
    paste:SetAutoFocus(false)
    paste:SetMaxLetters(0)
    paste:SetFontObject(ChatFontNormal)
    paste:SetScript("OnEscapePressed", paste.ClearFocus)
    paste:SetScript("OnTextChanged", function(self, user)
        local text = self:GetText()
        if user and (text:find("!SF:", 1, true) or text:find("SFI1;", 1, true)) then
            local ok, err = SF.Import(text)
            if not ok then SF.Print(err) end
            self:SetText("")
            self:ClearFocus()
        end
    end)
    holder:EnableMouse(true)
    holder:SetScript("OnMouseDown", function() paste:SetFocus() end)
    f.paste = paste
    f.pasteHint = holder:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    f.pasteHint:SetPoint("CENTER")
    f.pasteHint:SetText("Click here, then press Ctrl+V")
    paste:SetScript("OnEditFocusGained", function()
        f.pasteHint:Hide()
        if holder.SetBackdropBorderColor then holder:SetBackdropBorderColor(1, 0.82, 0, 1) end
    end)
    paste:SetScript("OnEditFocusLost", function()
        f.pasteHint:Show()
        if holder.SetBackdropBorderColor then holder:SetBackdropBorderColor(0.78, 0.64, 0.29, 0.9) end
    end)
    local where = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    where:SetPoint("TOPLEFT", holder, "BOTTOMLEFT", 2, -4)
    where:SetText("Get the code in Discord: the event's gear button > SF Invite List")

    -- 2. invite
    local step2 = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    step2:SetPoint("TOPLEFT", holder, "BOTTOMLEFT", 0, -24)
    step2:SetText("2. Invite")
    f.invite = Button(f, "Invite all", 130)
    f.invite:SetPoint("TOPLEFT", step2, "BOTTOMLEFT", 0, -6)
    f.invite:SetScript("OnClick", function() SF.InviteAll() end)
    f.groups = Button(f, "Arrange groups", 130)
    f.groups:SetPoint("LEFT", f.invite, "RIGHT", 8, 0)
    f.groups:SetScript("OnClick", function() SF.ArrangeGroups() end)
    f.groups:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine("Raid groups")
        GameTooltip:AddLine("Moves everyone into the raid group set in the group planner on shadowforged.gg. "
            .. "You need to be raid leader or assistant. Waits until combat ends.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    f.groups:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f.counts = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.counts:SetPoint("LEFT", step2, "RIGHT", 10, 0)
    f.counts:SetPoint("RIGHT", -16, 0)
    f.counts:SetJustifyH("LEFT")

    local listBg = CreateFrame("Frame", nil, f)
    listBg:SetPoint("TOPLEFT", f.invite, "BOTTOMLEFT", 0, -8)
    listBg:SetSize(W - 32, 190)
    Fill(listBg:CreateTexture(nil, "BACKGROUND"), 0, 0, 0, 0.35)
    local scroll = CreateFrame("ScrollFrame", nil, listBg, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 6, -6)
    scroll:SetPoint("BOTTOMRIGHT", -28, 6)
    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(W - 72, 10)
    scroll:SetScrollChild(content)
    f.list = content:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    f.list:SetPoint("TOPLEFT")
    f.list:SetWidth(W - 72)
    f.list:SetJustifyH("LEFT")
    f.list:SetSpacing(2)
    f.listContent = content

    f.autoGroups = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
    f.autoGroups:SetSize(24, 24)
    f.autoGroups:SetPoint("TOPLEFT", listBg, "BOTTOMLEFT", -4, -2)
    local agText = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    agText:SetPoint("LEFT", f.autoGroups, "RIGHT", 2, 0)
    agText:SetText("Move people into their planned groups as they join")
    f.autoGroups:SetScript("OnClick", function(self)
        SF.DB().options.autoGroups = self:GetChecked() and true or false
    end)

    -- 3. attendance
    local step3 = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    step3:SetPoint("TOPLEFT", listBg, "BOTTOMLEFT", 0, -30)
    step3:SetText("3. Attendance")
    f.track = Button(f, "Start tracking", 130)
    f.track:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine("Attendance tracking")
        GameTooltip:AddLine("Records who is in your raid, for how long and for which boss kills. "
            .. "It starts by itself when you lead or assist a raid, and stops when the raid ends. "
            .. "Press End raid to stop early. The Shadowforged uploader sends it to Shadowbot, which "
            .. "finds the event by its start time.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    f.track:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f.track:SetPoint("TOPLEFT", step3, "BOTTOMLEFT", 0, -6)
    f.track:SetScript("OnClick", function()
        local db = SF.DB()
        if db.att and db.att.tracking then SF.StopTracking() else SF.StartTracking() end
    end)
    f.export = Button(f, "Export attendance", 150)
    f.export:SetPoint("LEFT", f.track, "RIGHT", 8, 0)
    f.export:SetScript("OnClick", SF.ShowExport)
    f.clear = Button(f, "Clear", 80)
    f.clear:SetPoint("LEFT", f.export, "RIGHT", 8, 0)
    f.clear:SetScript("OnClick", function()
        if StaticPopup_Show then StaticPopup_Show("SHADOWFORGED_CLEAR") else SF.Clear() end
    end)
    f.att = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.att:SetPoint("TOPLEFT", f.track, "BOTTOMLEFT", 2, -8)
    f.att:SetPoint("RIGHT", -16, 0)
    f.att:SetJustifyH("LEFT")

    -- Optional: ask to /reload after boss kills, so WoW writes the raid log to disk (crash safety).
    f.savePrompt = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
    f.savePrompt:SetSize(24, 24)
    f.savePrompt:SetPoint("TOPLEFT", f.att, "BOTTOMLEFT", -4, -6)
    local spText = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    spText:SetPoint("LEFT", f.savePrompt, "RIGHT", 2, 0)
    spText:SetText("Ask to save the attendance log after each boss kill (reloads UI)")
    f.savePrompt:SetScript("OnClick", function(self)
        SF.DB().options.savePrompt = self:GetChecked() and true or false
    end)
    f.savePrompt:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine("Crash safety")
        GameTooltip:AddLine("WoW only writes the addon's raid log to disk on /reload, logout or exiting the game. "
            .. "With this on, you're asked after each boss kill; saving takes a few seconds. "
            .. "The Shadowforged uploader on your PC then sends what was saved to Shadowbot.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    f.savePrompt:SetScript("OnLeave", function() GameTooltip:Hide() end)

    -- Loot log: who won what, saved with the raid log while attendance is tracked
    f.loot = Button(f, "Loot log", 100)
    f.loot:SetPoint("TOPLEFT", f.savePrompt, "BOTTOMLEFT", 4, -4)
    f.loot:SetScript("OnClick", function() SF.ShowLoot() end)
    f.loot:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine("Loot log")
        GameTooltip:AddLine("While attendance is tracked, every epic (and blue, if ticked) that someone in the raid "
            .. "receives is logged with the boss it dropped from, plus Gargul's soft reserves and SR / off-spec awards if you use Gargul. "
            .. "The uploader sends it to Shadowbot, where it shows "
            .. "next to attendance on shadowforged.gg. Click to list it and copy the code.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    f.loot:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f.lootInfo = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.lootInfo:SetPoint("LEFT", f.loot, "RIGHT", 8, 0)
    f.lootInfo:SetJustifyH("LEFT")
    f.lootBlues = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
    f.lootBlues:SetSize(24, 24)
    f.lootBlues:SetPoint("LEFT", f.loot, "RIGHT", 150, 0)
    local lbText = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    lbText:SetPoint("LEFT", f.lootBlues, "RIGHT", 2, 0)
    lbText:SetText("Blues too")
    f.lootBlues:SetScript("OnClick", function(self)
        SF.DB().options.lootBlues = self:GetChecked() and true or false
    end)

    -- 4. guild roster (officers): Discord roles follow guild ranks
    local step4 = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    step4:SetPoint("TOPLEFT", f.loot, "BOTTOMLEFT", 0, -12)
    step4:SetText("4. Guild roster (officers)")
    f.roster = Button(f, "Export guild roster", 160)
    f.roster:SetPoint("TOPLEFT", step4, "BOTTOMLEFT", 0, -6)
    f.roster:SetScript("OnClick", function() SF.ExportRoster() end)
    f.roster:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine("Guild roster")
        GameTooltip:AddLine("Sends the guild's members and ranks to Shadowbot, so Discord roles follow guild ranks "
            .. "(officers review the changes). Includes offline members, notes, and mains set in Guildo. "
            .. "Officers' addons export it by themselves a little after logging in, so you only need this button "
            .. "to send it right away. The uploader sends it after a /reload or when you log out, or copy the code.",
            1, 1, 1, true)
        if not SF.IsGuildOfficer() then GameTooltip:AddLine("Only guild officers can export it.", 1, 0.3, 0.3, true) end
        GameTooltip:Show()
    end)
    f.roster:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f.rosterCopy = Button(f, "Copy code", 100)
    f.rosterCopy:SetPoint("LEFT", f.roster, "RIGHT", 8, 0)
    f.rosterCopy:SetScript("OnClick", function() SF.ShowRoster() end)
    f.rosterInfo = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.rosterInfo:SetPoint("LEFT", f.rosterCopy, "RIGHT", 8, 0)
    f.rosterInfo:SetPoint("RIGHT", -16, 0)
    f.rosterInfo:SetJustifyH("LEFT")

    -- 5. guild bank (officers): item and gold log for the website
    local step5 = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    step5:SetPoint("TOPLEFT", f.roster, "BOTTOMLEFT", 0, -12)
    step5:SetText("5. Guild bank log (officers)")
    f.bankInfo = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.bankInfo:SetPoint("TOPLEFT", step5, "BOTTOMLEFT", 0, -6)
    f.bankInfo:SetPoint("RIGHT", -16, 0)
    f.bankInfo:SetJustifyH("LEFT")

    -- Sync log: guildmates' data that reached you (Companion, OneForAll, Guildo)
    f.syncLog = Button(f, "Sync log", 90)
    f.syncLog:SetPoint("BOTTOMLEFT", 12, 8)
    f.syncLog:SetScript("OnClick", function() SF.ShowSyncLog() end)
    f.syncLog:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine("Sync log")
        GameTooltip:AddLine("Whose recipes and professions reached you from guildmates, when, and through which "
            .. "addon (Companion, OneForAll or Guildo). The last 100 are kept.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    f.syncLog:SetScript("OnLeave", function() GameTooltip:Hide() end)

    f:SetScript("OnShow", function() SF.Refresh() end)
    f:Hide()
    return f
end

-- ---------------------------------------------------------------- sync log window
local syncWin
local SYNC_W, SYNC_H = 440, 380

local function CreateSyncWindow()
    local f
    pcall(function() f = CreateFrame("Frame", nil, UIParent, "BasicFrameTemplateWithInset") end)
    if not f then
        f = CreateFrame("Frame", nil, UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
        if f.SetBackdrop then
            f:SetBackdrop({ bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
                            edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
                            tile = true, tileSize = 32, edgeSize = 32,
                            insets = { left = 11, right = 12, top = 12, bottom = 11 } })
        end
        local x = CreateFrame("Button", nil, f, "UIPanelCloseButton")
        x:SetPoint("TOPRIGHT", -4, -4)
        f.CloseButton = x
    end
    if type(f.CloseButton) == "table" and f.CloseButton.SetScript then
        f.CloseButton:SetScript("OnClick", function() f:Hide() end)    -- works in combat too
    end
    _G.ShadowforgedSyncFrame = f
    tinsert(UISpecialFrames, "ShadowforgedSyncFrame")
    f:SetSize(SYNC_W, SYNC_H)
    f:SetFrameStrata("HIGH")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    local title = f.TitleText
    if type(title) ~= "table" then
        title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        title:SetPoint("TOP", 0, -16)
    end
    title:SetText(GOLD .. "Shadowforged|r Sync log")

    f.sub = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.sub:SetPoint("TOPLEFT", 16, -34)
    f.sub:SetPoint("RIGHT", -16, 0)
    f.sub:SetJustifyH("LEFT")
    f.sub:SetText("Guildmates' recipes and professions that reached you, newest first.")

    local bg = CreateFrame("Frame", nil, f)
    bg:SetPoint("TOPLEFT", 12, -54)
    bg:SetPoint("BOTTOMRIGHT", -12, 40)
    Fill(bg:CreateTexture(nil, "BACKGROUND"), 0, 0, 0, 0.35)
    local scroll = CreateFrame("ScrollFrame", nil, bg, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 6, -6)
    scroll:SetPoint("BOTTOMRIGHT", -28, 6)
    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(SYNC_W - 70, 10)
    scroll:SetScrollChild(content)
    f.list = content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.list:SetPoint("TOPLEFT")
    f.list:SetWidth(SYNC_W - 70)
    f.list:SetJustifyH("LEFT")
    f.list:SetSpacing(3)
    f.content = content

    f.chat = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
    f.chat:SetSize(24, 24)
    f.chat:SetPoint("BOTTOMLEFT", 12, 10)
    local chatText = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    chatText:SetPoint("LEFT", f.chat, "RIGHT", 2, 0)
    chatText:SetText("Note it in my chat (only I see it)")
    f.chat:SetScript("OnClick", function(self) SF.SyncChatToggle(self:GetChecked() and true or false) end)
    f.chat:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine("Note it in my chat")
        GameTooltip:AddLine("A short line in your own chat window when guildmates' data reaches you, at most once a "
            .. "minute. It's never sent to guild chat or anyone else.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    f.chat:SetScript("OnLeave", function() GameTooltip:Hide() end)

    f.clear = Button(f, "Clear", 80)
    f.clear:SetPoint("BOTTOMRIGHT", -14, 10)
    f.clear:SetScript("OnClick", function()
        local db = SF.DB()
        if db then db.syncLog = {} end
        SF.RefreshSyncLog()
    end)

    f:SetScript("OnShow", function() SF.RefreshSyncLog() end)
    f:Hide()
    return f
end

function SF.RefreshSyncLog()
    if not syncWin or not syncWin:IsShown() then return end
    local db = SF.DB()
    local log = db and type(db.syncLog) == "table" and db.syncLog or {}
    local lines, day = {}, nil
    for i = #log, 1, -1 do
        local e = log[i]
        local d = date and date("%a %b %d", e.t) or ""
        if d ~= day then
            day = d
            lines[#lines + 1] = (#lines > 0 and "\n" or "") .. GOLD .. d .. "|r"
        end
        lines[#lines + 1] = ("|cff9d9d9d%s|r  |cff80c0ff%s|r  %s"):format(date and date("%H:%M", e.t) or "",
            SF.SYNC_SOURCES[e.src] or "?", SF.SyncLine(e))
    end
    syncWin.list:SetText(#lines > 0 and table.concat(lines, "\n")
        or "|cff9d9d9dNothing has synced to you yet. Entries show up here when a guildmate's Companion, OneForAll "
        .. "or Guildo passes you recipes or professions you didn't have.|r")
    syncWin.content:SetHeight(syncWin.list:GetStringHeight() + 4)
    syncWin.chat:SetChecked(db and db.options and db.options.syncChat or false)
end

function SF.ShowSyncLog()
    syncWin = syncWin or CreateSyncWindow()
    if syncWin:IsShown() then syncWin:Hide() return end
    syncWin:ClearAllPoints()
    if main and main:IsShown() then
        syncWin:SetPoint("TOPLEFT", main, "TOPRIGHT", 4, 0)
    else
        syncWin:SetPoint("CENTER")
    end
    syncWin:Show()
end

function SF.Refresh()
    if SF.ldb then SF.ldb.text = SF.Summary() end
    if not main or not main:IsShown() then return end
    local db = SF.DB()
    local inv = db and db.invite
    if inv then
        main.event:SetText(inv.title or "Raid")
        main.sub:SetText(inv.eventId and ("Shadowbot event #" .. inv.eventId) or "")
    else
        main.event:SetText("No SF Invite List yet")
        main.sub:SetText("Get one in Discord from the event's gear button, then paste it below.")
    end

    -- invite list, grouped by status
    local c = SF.Counts()
    local lines = {}
    if inv then
        for _, key in ipairs(ORDER) do
            local look = STATUS[key]
            for _, e in ipairs(inv.list) do
                if (e.status or "waiting") == key then
                    local extra = (key == "joined" and e.online == false) and " |cff808080(offline)|r" or ""
                    local grp = e.group and ("|cffc8a24aG" .. e.group .. "|r  ") or ""
                    lines[#lines + 1] = grp .. look[1] .. e.name .. "|r  |cff9d9d9d" .. look[2] .. "|r" .. extra
                end
            end
        end
    end
    main.list:SetText(#lines > 0 and table.concat(lines, "\n") or "|cff9d9d9dThe sign-up list shows here.|r")
    main.listContent:SetHeight(main.list:GetStringHeight() + 4)

    local bits = {}
    for _, key in ipairs(ORDER) do
        if (c[key] or 0) > 0 then bits[#bits + 1] = STATUS[key][1] .. c[key] .. " " .. STATUS[key][2]:lower() .. "|r" end
    end
    main.counts:SetText(table.concat(bits, "  "))
    local queued = SF.QueueSize()
    local started = inv and (c.joined or 0) + (c.invited or 0) + (c.declined or 0) + (c.notfound or 0)
        + (c.busy or 0) + (c.noanswer or 0) + (c.left or 0) > 1
    main.invite:SetText(queued > 0 and ("Inviting (" .. queued .. ")") or (started and "Re-invite missing" or "Invite all"))
    main.invite:SetEnabled(inv ~= nil)

    main.groups:SetEnabled(SF.HasGroups())
    main.autoGroups:SetChecked(db and db.options and db.options.autoGroups or false)
    main.savePrompt:SetChecked(db and db.options and db.options.savePrompt or false)
    main.lootBlues:SetChecked(db and db.options and db.options.lootBlues or false)
    local nLoot = #SF.LootList()
    local entry = SF.CurrentLog()
    local nSR = entry and entry.softres and #entry.softres.rows or 0
    main.lootInfo:SetText((nLoot > 0 and ("%d item%s"):format(nLoot, nLoot == 1 and "" or "s") or "|cff9d9d9dNo loot yet|r")
        .. (nSR > 0 and (", %d SRs"):format(nSR) or ""))
    local officer = SF.IsGuildOfficer()
    main.roster:SetEnabled(officer and not SF.RosterPending())
    main.roster:SetText(SF.RosterPending() and "Reading..." or "Export guild roster")
    local r = db and db.roster
    main.rosterCopy:SetEnabled(r ~= nil and r.code ~= nil)
    if r and r.exported then
        local seen = math.max(r.exported, r.checked or 0)
        main.rosterInfo:SetText(("%d characters, %s%s"):format(r.count or 0, date and date("%b %d %H:%M", seen) or "",
            db.options.rosterAuto ~= false and officer and " (auto)" or ""))
    else
        main.rosterInfo:SetText(officer and "" or "|cff9d9d9dOfficers only|r")
    end
    local b = db and db.bank
    local when = b and b.scanned and date and date("%b %d %H:%M", b.scanned)
    if SF.BankScanning() then
        main.bankInfo:SetText("Reading the guild vault...")
    else
        main.bankInfo:SetText("Read automatically when an officer opens the guild vault; the uploader sends it."
            .. (when and ("  |cff9d9d9dLast read " .. when .. "|r") or ""))
    end
    local a = db and db.att
    if a and a.tracking then
        main.track:SetText("End raid")
        main.att:SetText(("|cff40ff40Tracking|r for %s. %d people seen, %d bosses killed."):format(
            Minutes(a.total), SF.SeenCount(), #(a.bosses or {})))
    elseif a and next(a.seen or {}) then
        main.track:SetText("Start tracking")
        main.att:SetText(("Raid over: %s, %d people. The uploader sends it when you log out or /reload."):format(
            Minutes(a.total), SF.SeenCount()))
    else
        main.track:SetText("Start tracking")
        main.att:SetText(db and db.options.autoTrack == false
            and "Records who is in the raid. Press Start tracking (automatic start is off: /sfi autotrack)."
            or "Starts by itself when you lead or assist a raid, and stops when the raid ends.")
    end
end

SF.OnChanged = SF.Refresh

function SF.Toggle()
    main = main or CreateMain()
    if main:IsShown() then main:Hide() else main:Show() end
end

-- ---------------------------------------------------------------- minimap + Titan Panel
function SF.SetupUI()
    local LDB = LibStub and LibStub("LibDataBroker-1.1", true)
    if not LDB then return end
    SF.ldb = LDB:NewDataObject("Shadowforged", {
        type = "launcher",      -- Titan Panel: icon only, on the right side by default
        label = "Shadowforged",
        tocname = "Shadowforged",
        text = SF.Summary(),
        icon = ICON,
        OnClick = function(_, button)
            if button == "RightButton" then SF.ShowExport() else SF.Toggle() end
        end,
        OnTooltipShow = function(tt)
            tt:AddLine(GOLD .. "Shadowforged|r Companion")
            tt:AddLine(SF.Summary(), 1, 1, 1)
            local a = SF.DB().att
            if a and a.tracking then tt:AddLine("Tracking attendance (" .. Minutes(a.total) .. ")", 0.25, 1, 0.25) end
            tt:AddLine(" ")
            tt:AddLine("|cffffd100Left-click|r open the window")
            tt:AddLine("|cffffd100Right-click|r export attendance")
        end,
    })
    local icon = LibStub("LibDBIcon-1.0", true)
    if icon then icon:Register("Shadowforged", SF.ldb, SF.DB().minimap) end
end

-- Titan Panel shows a launcher's label by default. Once per character (Titan's settings are per character), turn the
-- label off so only the crest shows, on the right side. After that, the player's own choices stay.
-- This is only done as you log out, and never by calling Titan's own functions: Titan moves Blizzard's bars, and
-- settings an addon changes during play are "tainted", so Titan's next layout would be blamed on Shadowforged
-- ("AddOn 'Shadowforged' tried to call the protected function 'MainActionBar:SetPointBase()'"). Saved settings are
-- loaded clean at the next login, so the crest-only look shows from then on.
function SF.TitanDefaults()
    local db = SF.DB()
    if not db or not TitanGetVar or not TitanSetVar then return end
    local who = (UnitName("player") or "?") .. "-" .. (GetRealmName and GetRealmName() or "")
    if type(db.titanDefaults) ~= "table" then db.titanDefaults = {} end
    if db.titanDefaults[who] then return end
    if TitanGetVar("Shadowforged", "ShowIcon") == nil then return end   -- Titan hasn't registered us (yet)
    TitanSetVar("Shadowforged", "ShowIcon", true)
    TitanSetVar("Shadowforged", "ShowLabelText", false)
    TitanSetVar("Shadowforged", "ShowRegularText", false)
    TitanSetVar("Shadowforged", "DisplayOnRightSide", true)
    db.titanDefaults[who] = true
end

function SF.ToggleMinimap()
    local icon = LibStub and LibStub("LibDBIcon-1.0", true)
    local m = SF.DB().minimap
    m.hide = not m.hide
    if icon then
        if m.hide then icon:Hide("Shadowforged") else icon:Show("Shadowforged") end
    end
    SF.Print(m.hide and "Minimap button hidden. /sfi minimap brings it back." or "Minimap button shown.")
end
