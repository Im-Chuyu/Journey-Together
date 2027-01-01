-- A temporary waiting point takes precedence for movement only. The real
-- home and construction state stay available to saves and base queries.
local M = {}

M.WANDER_RADIUS = 32
M.RETURN_DISTANCE = 30
M.MANUAL_BASE_RADIUS = 48
M.AUTO_BASE_STRUCTURE_RANGE = 34
M.AUTO_BASE_RETURN_DISTANCE = 12
M.LATE_JOIN_DAY = 200
M.ASK_COOLDOWN = 150
M.ASK_RANGE = 12
M.ASK_PLAYER_RANGE = 20

local ALLOWED_PREFABS = {
    cutgrass = true,
    twigs = true,
}

local ASK_CANT_TAGS = {
    "INLIMBO", "NOCLICK", "catchable", "fire", "heavy", "irreplaceable",
    "mineactive", "outofreach", "playerghost",
}

function M.Get(inst)
    local home = inst ~= nil and (inst._my_friend_hold_point or inst._my_friend_home) or nil
    if home == nil or type(home.x) ~= "number" or type(home.z) ~= "number" then return end
    return Vector3(home.x, 0, home.z)
end

function M.Mode(inst)
    if inst ~= nil and inst._my_friend_hold_point ~= nil then return "hold" end
    local home = inst ~= nil and inst._my_friend_home or nil
    return home ~= nil and home.mode or nil
end

function M.Radius(inst)
    return M.Mode(inst) == "base" and M.MANUAL_BASE_RADIUS or M.WANDER_RADIUS
end

function M.ReturnDistance(inst)
    return M.Radius(inst) - (M.WANDER_RADIUS - M.RETURN_DISTANCE)
end

-- "hold" and "base" were chosen by a player: the companion must stay inside
-- its home circle. "roam" is the automatic home of a late joiner, which may
-- still leave to look for food when there is none around.
function M.IsStrict(inst)
    local mode = M.Mode(inst)
    return mode == "hold" or mode == "base"
end

-- Manual bases use the exact selected circle. Preserve the legacy margin
-- for "wait here", whose behaviour is independent of setting a base.
function M.TravelLimit(inst)
    return M.Radius(inst) + (M.Mode(inst) == "base" and 0 or 8)
end

function M.IsPointInRange(inst, point)
    if not M.IsStrict(inst) then return true end
    local home = M.Get(inst)
    if home == nil or point == nil then return true end
    local limit = M.TravelLimit(inst)
    return (point.x - home.x)^2 + (point.z - home.z)^2 <= limit * limit
end

local function BaseSite(inst)
    local site = inst._my_friend_home
    local manual = site ~= nil and site.mode == "base"
    local base = manual and site or site == nil and inst._my_friend_base or nil
    if base ~= nil and type(base.x) == "number" and type(base.z) == "number" then
        return base, manual, manual and M.MANUAL_BASE_RADIUS or M.AUTO_BASE_STRUCTURE_RANGE
    end
end

function M.IsInBase(inst, point)
    local base, manual, radius = BaseSite(inst)
    if base == nil or not manual and not base.complete then return false end
    return (point.x - base.x)^2 + (point.z - base.z)^2 <= radius^2
end

-- Read current-shard scalar memory only: observation must never create a home
-- or invoke construction/discovery. Waiting and roaming circles are not bases.
function M.Status(inst)
    local point, mode = M.Get(inst), M.Mode(inst)
    local base = inst._my_friend_base
    local position = inst:GetPosition()
    local home = {known=point~=nil}
    if point~=nil then
        local distance=math.sqrt((position.x-point.x)^2+(position.z-point.z)^2)
        local radius = M.Radius(inst)
        home={known=true,mode=mode,position={x=point.x,z=point.z},radius=radius,
            distance=distance,within_range=distance<=radius,strict=M.IsStrict(inst)}
    end
    local centre, manual, radius = BaseSite(inst)
    if centre == nil then return {known=false},home end
    local distance=math.sqrt((position.x-centre.x)^2+(position.z-centre.z)^2)
    return {known=true,source=manual and "manual" or "automatic",position={x=centre.x,z=centre.z},
        radius=radius,distance=distance,at_base=distance<=radius,
        return_distance=manual and radius - (M.WANDER_RADIUS - M.RETURN_DISTANCE) or M.AUTO_BASE_RETURN_DISTANCE,
        phase=base~=nil and base.phase or nil,complete=base~=nil and base.complete==true},home
end

-- A manual home replaces the automatic site outright; the companion keeps
-- whatever it already built but never lays out a new base again.
function M.Apply(inst)
    local point = inst._my_friend_home
    if point == nil or point.mode == "hold" then return end
    inst._my_friend_base = {
        x = point.x,
        z = point.z,
        planted_grass = 0,
        planted_sapling = 0,
        site_version = 2,
        phase = "complete",
        complete = true,
        manual = true,
        visited_nodes = {},
        fertilizer_regions = {},
    }
    inst._my_friend_base_site_retry = nil
end

function M.Facilities(inst)
    local home = M.Get(inst)
    if home == nil then return {} end
    local radius = M.Radius(inst)
    local entities = require("my_friend_discovery").Query(inst, "home_facilities", "structures",
        home.x, 0, home.z, radius, {"structure"}, {"INLIMBO", "burnt", "fire"})
    local result = {}
    for _, entity in ipairs(entities) do
        if entity:IsValid() and not entity:HasAnyTag("INLIMBO", "burnt", "fire") then
            local point = entity:GetPosition()
            if (point.x - home.x)^2 + (point.z - home.z)^2 <= radius^2 then
                result[#result + 1] = entity
            end
        end
    end
    return result
end

function M.Set(inst, point, mode)
    if inst == nil or point == nil then return false end
    if mode == "hold" then return M.Hold(inst, point) end
    -- A chosen home retires automatic construction. Combat interruptions do
    -- not pass here and may still resume their unfinished prototype trip.
    inst._my_friend_pending_recipe = nil
    inst._my_friend_hold_point = nil
    inst._my_friend_home = {x = point.x, z = point.z, mode = mode or "base"}
    M.Apply(inst)
    if M.Mode(inst) == "base" then
        -- Record facilities without moving the centre or claiming ownership
        -- of player-built containers. Reuse this first scan for bookshelves.
        local facilities = M.Facilities(inst)
        if inst.prefab == "wickerbottom" then
            require("my_friend_wickerbottom").RememberBase(inst, point, facilities)
        end
    end
    inst._my_friend_replan_requested = true
    return true
end

function M.Hold(inst, point, automatic)
    point = point or inst:GetPosition()
    inst._my_friend_hold_point = {x = point.x, z = point.z, automatic = automatic == true}
    inst._my_friend_hold_retry = nil
    inst._my_friend_world_resource_query = nil
    inst._my_friend_pending_recipe = nil
    inst._my_friend_replan_requested = true
    return true
end

function M.Resume(inst)
    if inst._my_friend_hold_point == nil then return end
    inst._my_friend_hold_point = nil
    inst._my_friend_world_resource_query = nil
    inst._my_friend_replan_requested = true
end

function M.IsLateJoin(inst)
    return inst ~= nil and inst._my_friend_late_join == true
end

-- True when the companion must not run the base construction planner.
function M.NoConstruction(inst)
    return inst ~= nil and (inst._my_friend_hold_point ~= nil or inst._my_friend_home ~= nil or M.IsLateJoin(inst))
end

function M.IsPickupPermitted(inst)
    return inst ~= nil and inst._my_friend_pickup_permitted == true
end

-- A late joining companion only takes grass, twigs and food until a player
-- tells it that picking other things up is fine.
function M.IsRestricted(inst)
    return M.IsLateJoin(inst) and not M.IsPickupPermitted(inst)
end

function M.AllowsPrefab(inst, prefab)
    if not M.IsRestricted(inst) then return true end
    return prefab ~= nil and ALLOWED_PREFABS[prefab] == true
end

local function IsFoodEntity(entity)
    if entity == nil then return false end
    if entity.components ~= nil and entity.components.edible ~= nil then return true end
    if entity.components ~= nil and entity.components.crop ~= nil then return true end
    local pickable = entity.components ~= nil and entity.components.pickable or nil
    if pickable ~= nil and pickable.product ~= nil then
        if require("my_friend_behavior_ai").IsFoodProduct(pickable.product) then return true end
    end
    return false
end

-- Targets the companion may still collect while restricted. An explicit work
-- command always lifts the restriction.
function M.AllowsTarget(inst, entity)
    if not M.IsRestricted(inst) or inst._my_friend_command ~= nil then return true end
    if entity == nil then return false end
    if IsFoodEntity(entity) then return true end
    if ALLOWED_PREFABS[entity.prefab] then return true end
    local pickable = entity.components ~= nil and entity.components.pickable or nil
    return pickable ~= nil and ALLOWED_PREFABS[pickable.product] == true
end

function M.GrantPickup(inst, player)
    if inst == nil or not M.IsLateJoin(inst) then return false end
    if M.IsPickupPermitted(inst) then return false end
    inst._my_friend_pickup_permitted = true
    inst._my_friend_pickup_ask_after = nil
    inst._my_friend_pickup_ask_until = nil
    require("my_friend_dialogue").Say(inst, "pickup_allowed", player)
    return true
end

M.ASK_ANSWER_TIME = 90

-- "yes" only counts as an answer for a while after the companion asked.
function M.IsAskPending(inst)
    return inst ~= nil and GetTime() < (inst._my_friend_pickup_ask_until or 0)
end

local function FindNearbyPlayer(inst, range)
    local closest, best
    for _, player in ipairs(AllPlayers or {}) do
        if require("my_friend_policy").IsLocalPlayer(player)
            and not player:HasTag("playerghost") then
            local distance = inst:GetDistanceSqToInst(player)
            if distance <= range * range and (best == nil or distance < best) then
                closest, best = player, distance
            end
        end
    end
    return closest
end

-- Periodic. Asks whoever is nearby whether loose materials may be collected.
function M.UpdateAsk(inst)
    if inst == nil or not inst:IsValid() or not M.IsRestricted(inst) then return end
    if inst:HasTag("playerghost") or inst.components.health == nil
        or inst.components.health:IsDead() or inst._my_friend_under_threat
        or inst._my_friend_command ~= nil
        or require("my_friend_policy").IsBusy(inst) then return end
    local now = GetTime()
    if now < (inst._my_friend_pickup_ask_after or 0) then return end
    local player = FindNearbyPlayer(inst, M.ASK_PLAYER_RANGE)
    if player == nil then return end
    local x, y, z = inst.Transform:GetWorldPosition()
    local found = false
    for _, entity in ipairs(TheSim:FindEntities(x, y, z, M.ASK_RANGE,
        {"_inventoryitem"}, ASK_CANT_TAGS)) do
        local inventoryitem = entity.components ~= nil and entity.components.inventoryitem or nil
        if entity ~= inst and inventoryitem ~= nil and inventoryitem.owner == nil
            and inventoryitem.canbepickedup and not M.AllowsTarget(inst, entity) then
            found = true
            break
        end
    end
    if not found then return end
    inst._my_friend_pickup_ask_after = now + M.ASK_COOLDOWN
    inst._my_friend_pickup_ask_until = now + M.ASK_ANSWER_TIME
    require("my_friend_dialogue").Say(inst, "ask_pickup", player)
end

function M.Save(inst, data)
    data.my_friend_hold_point = inst._my_friend_hold_point
    local home = inst._my_friend_home
    if home ~= nil and type(home.x) == "number" and type(home.z) == "number" then
        data.my_friend_home = {x = home.x, z = home.z, mode = home.mode}
    end
    if M.IsLateJoin(inst) then data.my_friend_late_join = true end
    if M.IsPickupPermitted(inst) then data.my_friend_pickup_permitted = true end
end

-- Older saves used a synthetic base while waiting. Only automatic waits
-- carried a backup. Never promote the synthetic coordinates to a real base.
function M.SavedSites(data)
    if data == nil then return end
    local home = data.my_friend_home
    if type(home) == "table" and home.mode == "hold" then
        local saved = type(data.my_friend_hold_memory) == "table" and data.my_friend_hold_memory or {}
        return saved.my_friend_base, saved.my_friend_home, {x = home.x, z = home.z,
            automatic = data.my_friend_hold_memory ~= nil}
    end
    return data.my_friend_base, home, data.my_friend_hold_point
end

function M.Load(inst, data)
    local _, home, hold = M.SavedSites(data)
    inst._my_friend_hold_point = nil
    if type(hold) == "table" and type(hold.x) == "number" and type(hold.z) == "number"
        and math.abs(hold.x) < math.huge and math.abs(hold.z) < math.huge then
        inst._my_friend_hold_point = {x = hold.x, z = hold.z, automatic = hold.automatic == true}
    end
    if type(home) == "table" and type(home.x) == "number" and type(home.z) == "number"
        and home.x == home.x and home.z == home.z then
        inst._my_friend_home = {x = home.x, z = home.z,
            mode = home.mode == "roam" and "roam" or "base"}
    else
        inst._my_friend_home = nil
    end
    inst._my_friend_late_join = data ~= nil and data.my_friend_late_join == true or nil
    inst._my_friend_pickup_permitted = data ~= nil and data.my_friend_pickup_permitted == true or nil
    -- Runs after my_friend_base_ai.OnLoad so the manual site wins.
    M.Apply(inst)
end

return M
