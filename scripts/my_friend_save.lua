-- Save hooks can return live component tables. Only copy branches containing
-- scalar network variables, never replace fields in a running component.
local M = {}
local reported, reports = {}, 0
local function Field(key)
    return type(key) == "string" and key:match("^[%a_][%w_]*$") and not key:match("^KU_") and key or "*"
end

local function Report(path, kind)
    if reports >= 8 then return end
    local label = table.concat(path, ".")
    if not reported[label] then
        reports = reports + 1
        reported[label] = true
        print("[MyFriends] Saved " .. kind .. " by value at " .. label)
    end
end

local function ReadNet(value)
    return value:value()
end

local function Snapshot(value, path, seen)
    if type(value) == "userdata" then
        local kind = tostring(value):match("^(net_[%w_]+)%s*%(")
        if kind ~= nil then
            local ok, scalar = pcall(ReadNet, value)
            local t = type(scalar)
            if ok and (t == "boolean" or t == "string" or t == "number" and scalar == scalar
                and math.abs(scalar) < math.huge) then
                Report(path, kind)
                return scalar
            end
        end
        -- Unknown userdata must not silently disappear from an inventory.
        error("Unsupported save value at " .. table.concat(path, ".") .. " (" .. (kind or "userdata") .. ")")
    end
    if type(value) ~= "table" then return value end
    if seen[value] ~= nil then
        if seen[value] == false then error("Cyclic save data at " .. table.concat(path, ".")) end
        return seen[value]
    end
    seen[value] = false
    local result = value
    for key, item in pairs(value) do
        local t = type(item)
        if type(key) == "userdata" or t == "table" or t == "userdata" then
            path[#path + 1] = Field(key)
            local savedkey = key
            if type(key) == "userdata" then savedkey = Snapshot(key, path, seen) end
            local saved = Snapshot(item, path, seen)
            if saved ~= item or savedkey ~= key then
                if result == value then
                    result = {}
                    for k, v in pairs(value) do result[k] = v end
                end
                if savedkey ~= key then
                    if result[savedkey] ~= nil then error("Duplicate save key at " .. table.concat(path, ".")) end
                    result[key] = nil
                end
                result[savedkey] = saved
            end
            path[#path] = nil
        end
    end
    seen[value] = result
    return result
end

function M.Snapshot(value, name)
    if value ~= nil then return Snapshot(value, {name}, {}) end
end

function M.WorldFields(data)
    for key, value in pairs(data) do
        if type(key) == "string" and key:match("^my_friend_") then
            data[key] = M.Snapshot(value, key)
        end
    end
end

-- Retail DataDumper omits the path in fast mode. Read only its loop keys on
-- failure, while the original stack still exists. Never dump player data.
local function DumpPath()
    local path = {}
    for level = 2, 64 do
        local info = debug.getinfo(level, "S")
        if info == nil then break end
        if info.source:match("dumper%.lua$") or info.source:match("mainfunctions%.lua$") then
            for index = 1, 80 do
                local name, value = debug.getlocal(level, index)
                if name == nil then break end
                if name == "key" then
                    table.insert(path, 1, Field(value))
                    break
                end
            end
        end
    end
    return table.concat(path, ".")
end

local function Traceback(message)
    if type(message) == "string" and message:find("Cannot dump userdata", 1, true) then
        local ok, path = pcall(DumpPath)
        if ok and path ~= "" then message = message .. " [save path: " .. path .. "]" end
    end
    return debug.traceback(message, 2)
end

-- Keep the original failure site even though the prefab name must be restored
-- before propagating an error. Lua 5.1 xpcall takes no forwarded arguments.
function M.Call(fn, ...)
    local args, n = {...}, select("#", ...)
    return xpcall(function() return fn(unpack(args, 1, n)) end, Traceback)
end

return M
