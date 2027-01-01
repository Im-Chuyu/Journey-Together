local M = {}
local Policy = require("my_friend_policy")
local Commands = require("my_friend_commands")
local Possess = require("my_friend_possess")
local Relay = require("my_friend_body_chat")

local function Safely(fn, player, message, source, whisper)
    local ok, result = pcall(fn, player, message, source, whisper)
    if ok then return result end
    -- An optional command must not abort the client's remaining chat listeners.
    local now = (GetStaticTime or GetTime)()
    if TheWorld ~= nil and now >= (TheWorld._my_friend_chat_warn_after or 0) then
        TheWorld._my_friend_chat_warn_after = now + 30
        print("[MyFriends] Chat command failed (" .. source .. "): "
            .. (tostring(result):match("([^/\\%s]+%.lua:%d+)") or "unknown source"))
    end
    return false
end

function M.SafeDispatch(...)
    return Safely(M.Dispatch, ...)
end

function M.SafeForward(...)
    return Safely(M.Forward, ...)
end

-- The stock Networking_Say handles every incoming message. Observe only the
-- local sender's own echo (including assistant text sent through TheNet:Say).
function M.ObserveLocalChat(world, history)
    if world == nil or world._my_friend_chat_listener or history == nil
        or history.AddChatHistoryListener == nil or history.RemoveChatHistoryListener == nil
        or TheNet:IsDedicated() then return end
    local function OnMessage(entry)
        local player = ThePlayer
        if TheWorld ~= world or player == nil or type(entry) ~= "table" or entry.type ~= ChatTypes.Message
            or not entry.sender_userid or entry.sender_userid ~= player.userid then return end
        M.SafeForward(player, entry.message, "echo", entry.localonly == true)
    end
    world._my_friend_chat_listener = OnMessage
    history:AddChatHistoryListener(OnMessage)
    world:ListenForEvent("onremove", function()
        history:RemoveChatHistoryListener(OnMessage)
        world._my_friend_chat_listener = nil
    end)
end

function M.Forward(player, message, source, whisper)
    if player == nil or player ~= ThePlayer or not player:IsValid()
        or type(message) ~= "string" or message == "" or #message > 2048 then return end
    local previous = player._my_friend_last_chat_forward
    local now = (GetStaticTime or GetTime)()
    if previous ~= nil and previous.message == message and previous.whisper == (whisper == true)
        and previous.source ~= source and now - previous.time < 1 then return end
    player._my_friend_last_chat_forward = {message = message, source = source, whisper = whisper == true, time = now}
    if TheWorld ~= nil and TheWorld.ismastersim then
        return M.Dispatch(player, message, "rpc", whisper == true)
    end
    SendModRPCToServer(GetModRPC("MyFriends", "ChatCommand"), message, whisper == true)
end

function M.Dispatch(player, message, source, whisper)
    if TheWorld == nil or not TheWorld.ismastersim or not Policy.IsLocalPlayer(player)
        or type(message) ~= "string" or message == "" or #message > 2048
        or whisper ~= nil and type(whisper) ~= "boolean" then return false end
    local shard = package.loaded.my_friend_body_shard
    if shard ~= nil and shard.ConsumeEcho(player, message, source, whisper) then return true end
    local friend = Possess.GetCommandTarget(player) or TheWorld._my_friend
    if friend == nil or not friend:IsValid() or friend._my_friend_possess_parked
        or friend.components == nil or friend.components.my_friend_affinity == nil then
        Relay.Forward(player, message, source, whisper)
        return false
    end
    local body = friend._my_friend_body
    -- Assistant input was already accepted with its real player identity.
    -- Its native public echo is presentation, not a second model command.
    if body ~= nil and body.owner == player then
        local clock = (GetStaticTime or GetTime)()
        for _, record in pairs(body.public_echoes or {}) do
            if record.text == message and record.whisper == (whisper == true)
                and clock < record.expires and not record.sources[source or "native"] then
                record.sources[source or "native"] = true
                if not record.confirmed then record.confirmed, record.expires = true, clock + 1 end
                return true
            end
        end
    end
    local previous = player._my_friend_last_chat_command
    local now = GetTime()
    -- Also deduplicate callers that dispatch directly on a listen host.
    if previous ~= nil and previous.message == message and previous.friend == friend
        and previous.whisper == (whisper == true)
        and previous.source ~= source and now - previous.time < 1 then return false end
    player._my_friend_last_chat_command = {
        message = message, friend = friend, source = source, whisper = whisper == true, time = now,
    }
    if (player:HasTag("playerghost") or friend:HasTag("playerghost") or friend._my_friend_ghost_return_pending)
        and Commands.IsGhostMessage(friend, player, message) then
        return Commands.Dispatch(friend, player, message)
    end
    if body ~= nil and (body.ready or body.token) and require("my_friend_body_api").Valid(friend) == body then
        if Commands.IsHoldMessage(friend, message) then
            return Commands.DispatchWheel(friend, player, "hold_position")
        end
        return require("my_friend_body_api").Input(friend, player, message, nil, nil, whisper == true)
    end
    Relay.Forward(player, message, source, whisper)
    return Commands.Dispatch(friend, player, message)
end

return M
