-- The Shadowforged window, the minimap button and the Titan Panel / LibDataBroker launcher.
local ADDON, SF = ...

local ICON = "Interface\\AddOns\\Shadowforged\\Media\\icon"
local GOLD = "|cffc8a24a"
local W = 420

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
    if not db or not db.invite then return "No invite code loaded" end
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
    f.hint:SetText("Then in Discord: the event's gear button > WoW invite code > Upload attendance")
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
    f:Hide()
    popup = f
    return f
end

function SF.ShowCode(code, title)
    local f = CopyPopup()
    f.code = code
    f.title:SetText(title or "Attendance code: press Ctrl+C to copy")
    f:Show()
    f.box:SetText(code)
    f.box:SetFocus()
    f.box:HighlightText()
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
    end
    _G.ShadowforgedFrame = f
    tinsert(UISpecialFrames, "ShadowforgedFrame")   -- Escape closes it
    f:SetSize(W, 540)
    f:SetPoint("CENTER")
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
    title:SetText(GOLD .. "Shadowforged|r Raid Tools")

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
    step1:SetText("1. Paste the invite code from Shadowbot")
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
        if user and text:find("SFI1;", 1, true) then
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
    where:SetText("Get the code in Discord: the event's gear button > WoW invite code")

    -- 2. invite
    local step2 = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    step2:SetPoint("TOPLEFT", holder, "BOTTOMLEFT", 0, -24)
    step2:SetText("2. Invite")
    f.invite = Button(f, "Invite all", 130)
    f.invite:SetPoint("TOPLEFT", step2, "BOTTOMLEFT", 0, -6)
    f.invite:SetScript("OnClick", function() SF.InviteAll() end)
    f.counts = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.counts:SetPoint("LEFT", f.invite, "RIGHT", 10, 0)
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

    -- 3. attendance
    local step3 = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    step3:SetPoint("TOPLEFT", listBg, "BOTTOMLEFT", 0, -12)
    step3:SetText("3. Attendance")
    f.track = Button(f, "Track only", 130)
    f.track:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine("Attendance tracking")
        GameTooltip:AddLine("Records who is in your raid and for how long, checking every 15 seconds. "
            .. "It starts by itself when you press Invite all. Use this button when you formed the raid "
            .. "without the addon's invites. Press it again to stop.", 1, 1, 1, true)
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
        if IsShiftKeyDown() then SF.Clear() else SF.Print("Shift-click Clear to remove the list and attendance.") end
    end)
    f.att = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.att:SetPoint("TOPLEFT", f.track, "BOTTOMLEFT", 2, -8)
    f.att:SetPoint("RIGHT", -16, 0)
    f.att:SetJustifyH("LEFT")

    f:SetScript("OnShow", function() SF.Refresh() end)
    f:Hide()
    return f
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
        main.event:SetText("No invite code yet")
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
                    lines[#lines + 1] = look[1] .. e.name .. "|r  |cff9d9d9d" .. look[2] .. "|r" .. extra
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

    local a = db and db.att
    if a and a.tracking then
        main.track:SetText("Stop tracking")
        main.att:SetText(("|cff40ff40Tracking|r for %s. %d people seen so far."):format(Minutes(a.total), SF.SeenCount()))
    elseif a and next(a.seen or {}) then
        main.track:SetText("Resume tracking")
        main.att:SetText(("Stopped. %s tracked, %d people seen. Export the code for Shadowbot."):format(
            Minutes(a.total), SF.SeenCount()))
    else
        main.track:SetText("Track only")
        main.att:SetText("Records who is in the raid and for how long. Starts by itself when you press Invite all.")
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
            tt:AddLine(GOLD .. "Shadowforged|r Raid Tools")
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
    SF.TitanDefaults()
end

-- Titan Panel shows a launcher's label by default. Once per character (Titan's settings are per character),
-- turn the label off so only the crest shows, on the right side. After that, the player's own choices stay.
function SF.TitanDefaults()
    local db = SF.DB()
    if not TitanGetVar or not TitanSetVar then return end
    local who = (UnitName("player") or "?") .. "-" .. (GetRealmName and GetRealmName() or "")
    if type(db.titanDefaults) ~= "table" then db.titanDefaults = {} end
    if db.titanDefaults[who] then return end
    local tries, waited = 0, 0
    local f = CreateFrame("Frame")
    f:SetScript("OnUpdate", function(self, elapsed)
        waited = waited + elapsed
        if waited < 1 then return end
        waited, tries = 0, tries + 1
        if TitanGetVar("Shadowforged", "ShowIcon") ~= nil then   -- Titan has registered us
            TitanSetVar("Shadowforged", "ShowIcon", true)
            TitanSetVar("Shadowforged", "ShowLabelText", false)
            TitanSetVar("Shadowforged", "ShowRegularText", false)
            TitanSetVar("Shadowforged", "DisplayOnRightSide", true)
            if TitanPanel_InitPanelButtons then pcall(TitanPanel_InitPanelButtons) end
            if TitanPanelButton_UpdateButton then pcall(TitanPanelButton_UpdateButton, "Shadowforged") end
            db.titanDefaults[who] = true
            self:SetScript("OnUpdate", nil)
        elseif tries >= 30 then
            self:SetScript("OnUpdate", nil)
        end
    end)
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
