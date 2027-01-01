-- Send companion lines on a private channel. The local talker draws bubbles
-- and ChatHistory applies the player's normal NPC chat preferences.
local Language = require("my_friend_strings")
local LanguageFiles = require("my_friend_language")

local M = {}

M.TABLE = "MY_FRIEND_SPEECH"
M.MAX_DURATION = 7
M.CHAT_ICON = "profileflair_yule_glommer"
function M.SetChatIcon(icon)
    if type(icon) == "string" and #icon <= 100 and icon:match("^profileflair_[%w_]+$") then
        M.CHAT_ICON = icon
    end
end
local SEPARATOR = "\1"
local ARGUMENT_TOKEN = "{1}"
-- Per character overrides are stored under "<character>/<key>"; a bare
-- "<key>" is the shared default. See M.Key.
local CHARACTER_SEPARATOR = "/"

local function Priority()
    return CHATPRIORITIES ~= nil and CHATPRIORITIES.LOW or 1
end

local function Register(strings, prefix, source)
    for key, group in pairs(type(source.lines) == "table" and source.lines or {}) do
        local resolved = {}
        for _, line in ipairs(group) do
            if type(line) == "table" and type(line[1]) == "string" then
                resolved[#resolved + 1] = line[2] ~= nil
                    and Language.Text(line[1], line[2]) or line[1]
            end
        end
        if #resolved > 0 then strings[prefix .. key] = resolved end
    end
    for key, line in pairs(type(source.replies) == "table" and source.replies or {}) do
        if type(line) == "table" then
            local resolved = {}
            for _, entry in ipairs(line) do
                if type(entry) == "string" then
                    resolved[#resolved + 1] = entry
                elseif type(entry) == "table" and type(entry[1]) == "string" then
                    resolved[#resolved + 1] = entry[2] ~= nil
                        and Language.Text(entry[1], entry[2]) or entry[1]
                end
            end
            if #resolved > 0 then strings[prefix .. key] = resolved end
        end
    end
end

local function RegisterVoiceIndex(voice_index, prefix, source)
    local order = type(source.voice_order) == "table" and source.voice_order or {}
    for sequence, entry in ipairs(order) do
        if type(entry) == "table" and type(entry[1]) == "string"
            and type(entry[2]) == "number" then
            -- The third field is an optional permanent fn number. Older
            -- two-field entries keep their historical sequential numbering.
            local number = type(entry[3]) == "number" and entry[3] or sequence
            if number > 0 and number == math.floor(number) then
                voice_index[prefix .. entry[1] .. ":" .. tostring(entry[2])] = number
            end
        end
    end
end

-- Resolved once per language so the networked id stays a plain array index.
--
-- All shared and character-specific keys are kept in the selected language
-- file, so contributors only need to submit one dialogue file per language.
function M.BuildStrings()
    local strings = {}
    local voice_index = {}
    local lines = LanguageFiles.DialogueLines(Language.language, "wendy")
    Register(strings, "", lines)
    RegisterVoiceIndex(voice_index, "", lines)
    for _, character in ipairs({"wendy", "wickerbottom", "warly", "wathgrithr"}) do
        local source = LanguageFiles.DialogueLines(Language.language, character)
        Register(strings, character .. CHARACTER_SEPARATOR, source)
        RegisterVoiceIndex(voice_index, character .. CHARACTER_SEPARATOR,
            source)
    end
    STRINGS[M.TABLE] = strings
    STRINGS.MY_FRIEND_VOICE_INDEX = voice_index
    return strings
end

local function Group(key)
    local strings = STRINGS[M.TABLE]
    return strings ~= nil and strings[key] or nil
end

-- The key actually spoken: the speaker's own line when it has one, otherwise
-- the shared default. This resolved key is what travels over the wire, so
-- clients need no knowledge of who is speaking.
function M.Key(inst, key)
    local character = inst ~= nil and inst.prefab or nil
    if character ~= nil and Group(character .. CHARACTER_SEPARATOR .. key) ~= nil then
        return character .. CHARACTER_SEPARATOR .. key
    end
    return key
end

function M.Count(key)
    local group = Group(key)
    return group ~= nil and #group or 0
end

function M.CountFor(inst, key)
    return M.Count(M.Key(inst, key))
end

function M.Text(key, index, argument)
    local group = Group(key)
    local line = group ~= nil and group[index or 1] or nil
    if line == nil then return end
    if argument ~= nil and argument ~= "" then
        if line:find(ARGUMENT_TOKEN, 1, true) ~= nil then
            line = line:gsub(ARGUMENT_TOKEN, function() return argument end)
        else
            line = argument .. Language.Text("，", ", ") .. line
        end
    end
    return line
end

local function IsDynamicKey(key)
    return key == "ai_dynamic" or key:match("^[^/]+/ai_dynamic$") ~= nil
end

-- NPC chatter uses a separate atlas. Only our badge reads the shared player
-- flair atlas; the native fallback texture remains available on older clients.
function M.InstallChatIcon()
    local templates = require("widgets/redux/templates")
    if templates._my_friend_chat_icon then return end
    local create = templates.ChatterMessageBadge
    templates.ChatterMessageBadge = function(...)
        local badge = create(...)
        local set = badge.SetFlair
        badge.SetFlair = function(self, icon, ...)
            if icon == M.CHAT_ICON then
                self.profileflair = icon
                self.flair_img:SetTexture("images/profileflair.xml", icon .. ".tex", "profileflair_none.tex")
                return
            end
            return set(self, icon, ...)
        end
        return badge
    end
    templates._my_friend_chat_icon = true
end

local function Show(inst, key, index, duration, argument, echo)
    local talker = inst.components.talker
    if talker == nil or not inst:HasTag("my_friend") then return false end
    local text = M.Text(key, index, argument)
    if text == nil then return false end
    -- The private channel carries the bubble. Do not broadcast it a second time.
    talker:Say(text, duration, true, true, true)
    if echo and ThePlayer ~= nil and ThePlayer.HUD ~= nil and ChatHistory ~= nil
        and ChatHistory.OnChatterMessage ~= nil
        and ThePlayer:GetDistanceSqToInst(inst) <= PLAYER_CAMERA_SEE_DISTANCE_SQ then
        if not inst:HasTag("monkey") and ThePlayer:HasTag("wonkey") then text = CraftGiberish() end
        local name, colour = talker.name_colour, talker.colour
        local silent = not IsDynamicKey(key) and TheFocalPoint ~= nil
            and TheFocalPoint:GetDistanceSqToInst(inst) <= 8 * 8
        ChatHistory:OnChatterMessage(inst, name and {name.x, name.y, name.z, 1} or nil,
            text, colour and {colour.x, colour.y, colour.z, 1} or {1, 1, 1, 1},
            M.CHAT_ICON, "playericon_bg_none", Priority(), silent)
    end
    return true
end

local function OnSpeechDirty(inst)
    local payload = inst._my_friend_speech_net:value()
    if payload == nil or payload == "" or not inst:HasTag("my_friend") then return end
    local index, duration, echo, key, argument = payload:match("^(%d+):([1-7]):([01]):([^\1]+)\1(.*)$")
    if key ~= nil then Show(inst, key, tonumber(index), tonumber(duration), argument, echo == "1") end
end

-- Netvars must be registered in the same order before the companion's tags
-- replicate. Keep them out of the vanilla talker component on every character.
function M.Configure(inst)
    if inst._my_friend_speech_net ~= nil then return end
    inst._my_friend_speech_net = net_string(inst.GUID, "my_friends.speech", "my_friends_speech_dirty")
    if not TheWorld.ismastersim then
        inst:ListenForEvent("my_friends_speech_dirty", OnSpeechDirty)
    end
end

local function ClearSpeech(inst)
    inst._my_friend_speech_reset = nil
    if inst:IsValid() then inst._my_friend_speech_net:set_local("") end
end

function M.Say(inst, key, index, duration, argument, quiet, chat_echo)
    if inst == nil or not inst:IsValid() or not inst:HasTag("my_friend")
        or TheWorld == nil or not TheWorld.ismastersim then return false end
    index = math.max(1, math.min(255, math.floor(index or 1)))
    duration = math.max(1, math.min(M.MAX_DURATION, math.floor(duration or 3)))
    key = M.Key(inst, key)
    local echo = chat_echo ~= false
    if not Show(inst, key, index, duration, argument, echo) then return false end
    local channel = inst._my_friend_speech_net
    if channel ~= nil then
        local payload = index .. ":" .. duration .. (echo and ":1:" or ":0:")
            .. key .. SEPARATOR .. (argument or "")
        channel:set_local("")
        channel:set(payload)
        -- Like native chatter, do not replay an old line on entering range.
        if inst._my_friend_speech_reset ~= nil then inst._my_friend_speech_reset:Cancel() end
        inst._my_friend_speech_reset = inst:DoTaskInTime(1, ClearSpeech)
    end
    require("my_friend_voice").PlayLine(inst, key, index)
    return true
end

-- Convenience wrapper for the fixed one-line replies.
function M.Reply(inst, key, argument, chat_echo)
    return M.Say(inst, key, 1, M.MAX_DURATION, argument, nil, chat_echo)
end

function M.Random(inst, key, duration, argument, quiet)
    local count = M.CountFor(inst, key)
    if count == 0 then return false end
    return M.Say(inst, key, math.random(count), duration, argument, quiet)
end

return M
