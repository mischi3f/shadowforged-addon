-- Short codes shared with Shadowbot, like Gargul's import strings:
--   "!SF:" .. base64(raw deflate(payload))
-- SF Invite List payload:  "I\t<event id>\t<title>" then one line per player "<name>\t<raid group 0-8>"
-- Attendance payload:      "A\t<event id>\t<minutes tracked>" then "<name>\t<minutes>"
local ADDON, SF = ...

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local DEC = {}
for i = 1, 64 do DEC[B64:byte(i)] = i - 1 end

local function b64encode(data)
    local out, n = {}, #data
    for i = 1, n, 3 do
        if i % 6144 == 1 and SF.Yield then SF.Yield() end
        local a, b, c = data:byte(i, i + 2)
        local v = a * 65536 + (b or 0) * 256 + (c or 0)
        local c1, c2 = math.floor(v / 262144) % 64, math.floor(v / 4096) % 64
        local c3, c4 = math.floor(v / 64) % 64, v % 64
        out[#out + 1] = B64:sub(c1 + 1, c1 + 1) .. B64:sub(c2 + 1, c2 + 1)
            .. (b and B64:sub(c3 + 1, c3 + 1) or "=") .. (c and B64:sub(c4 + 1, c4 + 1) or "=")
    end
    return table.concat(out)
end

local function b64decode(text)
    text = text:gsub("[^%w%+/]", "")             -- drop padding, spaces and line breaks
    if #text % 4 == 1 then return nil end
    local out = {}
    for i = 1, #text, 4 do
        local v, count = 0, 0
        for j = i, math.min(i + 3, #text) do
            local d = DEC[text:byte(j)]
            if not d then return nil end
            v, count = v * 64 + d, count + 1
        end
        for _ = count + 1, 4 do v = v * 64 end
        local b1, b2, b3 = math.floor(v / 65536) % 256, math.floor(v / 256) % 256, v % 256
        out[#out + 1] = string.char(b1)
        if count >= 3 then out[#out + 1] = string.char(b2) end
        if count >= 4 then out[#out + 1] = string.char(b3) end
    end
    return table.concat(out)
end

-- Our own copy (Deflate.lua) can pause between frames inside a background job; it makes the same codes.
local function Deflate()
    return SF.Deflate or (LibStub and LibStub("LibDeflate", true)) or _G.LibDeflate
end

-- level: 9 (smallest, slowest) for the short codes people paste. The big exports the uploader sends (crafters, GRM,
-- guild bank) use SF.BULK: about a quarter of the time for a few percent more size, so logging out stays quick.
SF.BULK = 5
function SF.Encode(payload, level)
    return "!SF:" .. b64encode(Deflate():CompressDeflate(payload, { level = level or 9 }))
end

-- Find a "!SF:" code in pasted text and return its payload (nil if there isn't a valid one).
-- Spaces and line breaks inside the code are fine; words after it are ignored.
function SF.Decode(text)
    if type(text) ~= "string" then return nil end
    local start = text:find("!SF:", 1, true)
    if not start then return nil end
    local rest = text:sub(start + 4):match("^[%w%+/=%s]*") or ""
    local tokens = {}
    for tok in rest:gmatch("%S+") do tokens[#tokens + 1] = tok end
    local LD = Deflate()
    for n = #tokens, 1, -1 do
        local raw = b64decode(table.concat(tokens, "", 1, n))
        local payload = raw and LD:DecompressDeflate(raw)
        if payload then return payload end
    end
end

-- payload -> kind ("I" or "A"), header fields, rows of fields
function SF.SplitPayload(payload)
    local lines = {}
    for line in (payload .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = line end
    local function fields(line)
        local f = {}
        for v in (line .. "\t"):gmatch("([^\t]*)\t") do f[#f + 1] = v end
        return f
    end
    local head = fields(lines[1] or "")
    local rows = {}
    for i = 2, #lines do
        if lines[i]:find("%S") then rows[#rows + 1] = fields(lines[i]) end
    end
    return head[1], head, rows
end

SF.b64encode, SF.b64decode = b64encode, b64decode
