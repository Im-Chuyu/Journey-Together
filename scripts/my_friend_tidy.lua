local Policy = require("my_friend_policy")
local Inventory = require("my_friend_inventory")
local Reserves = require("my_friend_resource_reserves")
local EquipmentReserves = require("my_friend_equipment_reserves")
local M = {}
local EquipSlots = require("my_friend_equip_slots")
local Discovery = require("my_friend_discovery")
local Home = require("my_friend_home")
local Storage = require("my_friend_storage")

local function Count(item)
    return item.components.stackable ~= nil and item.components.stackable:StackSize() or 1
end

local function Totals(inst)
    local counts = {}
    for _, item in ipairs(inst.components.inventory:ReferenceAllItems()) do
        counts[item.prefab] = (counts[item.prefab] or 0) + Count(item)
    end
    return counts
end

function M.IsSeed(item)
    return item.prefab == "seeds" or item.prefab:match("_seeds$") ~= nil
end

local function IsChest(inst, chest)
    if chest == nil or not chest:IsValid() then return false end
    local c = chest.components.container
    return c ~= nil and c.type == "chest" and chest.prefab ~= "bookstation"
        and chest.components.inventoryitem == nil and chest.components.locomotor == nil
        and chest.components.stewer == nil and not chest:HasAnyTag("backpack", "fridge", "saltbox", "fire", "burnt", "INLIMBO")
        and not c.readonlycontainer and not c:IsRestricted(inst) and not c:IsOpenedByOthers(inst)
end

local function Chests(player, inst)
    local p = player:GetPosition()
    local result = {}
    for _, entity in ipairs(Discovery.Find(p.x, 0, p.z, 32, {"_container"}, {"INLIMBO", "burnt"})) do
        if IsChest(inst, entity) then result[#result + 1] = entity end
    end
    return result
end

function M.IsUnderPressure(inst)
    local inventory = inst.components.inventory
    if inventory == nil then return false end
    local free = inventory:GetNumSlots() - inventory:NumItems()
    local overflow = inventory:GetOverflowContainer()
    if overflow ~= nil then free = free + overflow:GetNumSlots() - overflow:NumItems() end
    return free <= 2
end

function M.Score(inst, context)
    if context.threat or context.dark or context.thermal or inst._my_friend_command ~= nil
        or inst._my_friend_recover_death_drops or inst._my_friend_chest_transfer ~= nil then return 0 end
    if context.leader == nil then
        if not Home.IsStrict(inst) and not Home.IsInBase(inst, inst:GetPosition()) then return 0 end
        -- Let the automatic camp use its own stores first.
        return context.full and 87 or 58
    end
    return context.full and 103 or 58
end

local function Relaxed(inst, executing, pressure)
    local hunger = inst.components.hunger
    return not inst._my_friend_under_threat
        and inst._my_friend_command == nil
        and (pressure or inst._my_friend_work_target == nil)
        and (inst._my_friend_storage_action == nil or inst._my_friend_storage_action == executing)
        and (executing ~= nil or not Policy.IsBusy(inst))
        and (hunger == nil or hunger:GetPercent() >= (pressure and .4 or .5))
end

local function IsEquipped(inst, item)
    return EquipSlots.IsEquipped(inst.components.inventory, item)
end

-- Several non-food resources are edible to specific creatures (including
-- gems and gears). Keep actual provisions and the current character's diet.
local MATERIAL_TYPES = {
    ELEMENTAL = true, GEARS = true, WOOD = true, NITRE = true, BURNT = true,
    LUNAR_SHARDS = true, ROUGHAGE = true,
}

local function IsTidyItem(inst, item)
    if item == nil or not item:IsValid() or IsEquipped(inst, item)
        or Inventory.IsPlayerProtected(item) or EquipmentReserves.IsCharacterEquipment(inst, item)
        or Storage.IsCargo(inst, item) or item.prefab == "beefalofeed"
        or item:HasAnyTag("irreplaceable", "heavy", "backpack", "heatrock", "reviver", "bundle", "bell") then return false end
    local c = item.components
    if c.edible ~= nil then
        local eater = inst.components.eater
        if not MATERIAL_TYPES[c.edible.foodtype] or c.perishable ~= nil
            or eater ~= nil and eater:CanEat(item) and eater:PrefersToEat(item) then return false end
    end
    return c.healer == nil and (c.deployable == nil or c.fertilizer ~= nil) and c.container == nil and c.book == nil
        and c.leader == nil and c.inventoryitem ~= nil and not c.inventoryitem.islockedinslot
end

local function CanStore(inst, chest)
    local c = chest ~= nil and chest:IsValid() and chest.components.container or nil
    return c ~= nil and Inventory.StorageReady(inst, chest) and c.canbeopened and not c.readonlycontainer
        and not c:IsRestricted(inst) and not c:IsOpenedByOthers(inst)
        and not chest:HasAnyTag("INLIMBO", "burnt", "fire")
end

local function StorePlan(inst, chest, keep, eligible)
    if not CanStore(inst, chest) then return {} end
    local plan, remaining = {}, Totals(inst)
    local equipment = EquipmentReserves.GetKeep(inst)
    for prefab, count in pairs(remaining) do remaining[prefab] = math.max(0, count - (keep[prefab] or 0)) end
    for _, item in ipairs(inst.components.inventory:ReferenceAllItems()) do
        local ii = item.components.inventoryitem
        if item:IsValid() and ii ~= nil and not ii.islockedinslot and ii:GetGrandOwner() == inst
            and not IsEquipped(inst, item) and (eligible == nil or eligible(inst, item))
            and chest.components.container:CanTakeItemInSlot(item) then
            local count = math.min(Count(item), remaining[item.prefab] or 0,
                math.max(0, Count(item) - (equipment[item] or 0)),
                chest.components.container:CanAcceptCount(item, Count(item)))
            if count > 0 then
                plan[#plan + 1] = {item = item, count = count}
                remaining[item.prefab] = remaining[item.prefab] - count
            end
        end
    end
    return plan
end

local function StoreAction(inst, chest, plan, keep, eligible, allowed, radius)
    if #plan == 0 then return end
    local action = BufferedAction(inst, chest, ACTIONS.MY_FRIEND_STORE, plan[1].item)
    action.arrivedist = Inventory.ContainerReach(inst, chest)
    action._my_friend_store_plan = plan
    action.validfn = function()
        if not allowed(action) then return false end
        -- Inventory may change while walking. Recheck the total reserve across
        -- every stack before the existing store action opens the chest once.
        action._my_friend_store_plan = StorePlan(inst, chest, keep, eligible)
        return #action._my_friend_store_plan > 0
    end
    action:AddFailAction(function()
        if inst._my_friend_storage_action == action then inst._my_friend_storage_action = nil end
        if not action._my_friend_cancelled then Inventory.StorageResult(inst, chest, false) end
    end)
    return Policy.GuardAction(inst, action, radius)
end

-- Store a caller-selected set of carried items in one container interaction.
-- The action is deliberately shared with normal tidy behavior so the chest is
-- opened once and the complete plan is transferred before it is closed.
function M.StoreItemsInto(inst, chest, eligible, radius)
    if not CanStore(inst, chest) then return end
    local plan = StorePlan(inst, chest, {}, eligible)
    if #plan == 0 then return end
    return StoreAction(inst, chest, plan, {}, eligible,
        function(action) return CanStore(inst, chest) end, radius or 32)
end

-- Decide per item so visiting a gem chest first does not also empty all
-- the wood into it when there is already a wood chest nearby.
local function ChooseChest(inst, chests, keep)
    if #chests == 0 then return end
    local totals, equipment = Totals(inst), EquipmentReserves.GetKeep(inst)
    local destinations, best, best_distance = {}
    for _, item in ipairs(inst.components.inventory:ReferenceAllItems()) do
        if totals[item.prefab] > (keep[item.prefab] or 0)
            and Count(item) > (equipment[item] or 0) and IsTidyItem(inst, item) then
            local destination, best_rank, nearest
            for _, chest in ipairs(chests) do
                local c = chest.components.container
                if c:CanTakeItemInSlot(item) and c:CanAcceptCount(item, 1) > 0 then
                    local rank = 0
                    for _, stored in pairs(c.slots) do
                        if Inventory.CanMerge(stored, item) then rank = 2 break end
                        if stored.prefab == item.prefab then rank = 1 end
                    end
                    local distance = inst:GetDistanceSqToInst(chest)
                    if best_rank == nil or rank > best_rank or rank == best_rank and distance < nearest then
                        destination, best_rank, nearest = chest, rank, distance
                    end
                end
            end
            destinations[item] = destination
            if destination ~= nil and (best == nil or nearest < best_distance) then
                best, best_distance = destination, nearest
            end
        end
    end
    if best == nil then return end
    local function Eligible(actor, item)
        return destinations[item] == best and IsTidyItem(actor, item)
    end
    return best, StorePlan(inst, best, keep, Eligible), Eligible
end

function M.GetNearbyRelaxedAction(inst)
    local pressure = M.IsUnderPressure(inst)
    if not Relaxed(inst, nil, pressure) then return end
    local leader = Policy.GetLeader(inst)
    local home = leader == nil and Home.Mode(inst) == "base" and Home.Get(inst) or nil
    local range = home ~= nil and Home.Radius(inst) or Policy.ACTIVITY_RANGE
    local origin = home or inst:GetPosition()
    local x, y, z = origin:Get()
    local chests, discovery = Discovery.Query(inst, "tidy_chests", "containers", x, y, z, range,
        {"_container"}, {"INLIMBO", "burnt", "fridge", "saltbox", "playerghost"}, nil, home == nil)
    local inventory_revision = inst._my_friend_discovery_inventory or 0
    local thermal = inst._my_friend_temperature_equipment_need
    local late = Reserves.IsLateWorld()
    local center = leader ~= nil and leader:GetPosition() or origin
    if discovery.empty_inventory == inventory_revision and discovery.empty_pressure == pressure
        and discovery.empty_thermal == thermal and discovery.empty_late == late
        and discovery.empty_x == x and discovery.empty_z == z
        and discovery.center_x == center.x and discovery.center_z == center.z
        and GetTime() < discovery.retry_at then return end
    local function WithinArea(chest)
        if not IsChest(inst, chest) or not CanStore(inst, chest)
            or chest:GetDistanceSqToPoint(origin) > range^2 then return false end
        return Policy.InRange(inst, chest, range)
            and (leader ~= nil or Home.IsPointInRange(inst, chest:GetPosition()))
    end
    local available = {}
    for _, chest in ipairs(chests) do
        if WithinArea(chest) and not require("my_friend_navigation").IsBlocked(inst, chest:GetPosition()) then
            available[#available + 1] = chest
        end
    end
    local keep = require("my_friend_base_ai").GetProtectedCounts(inst)
    local best, bestplan, eligible = ChooseChest(inst, available, keep)
    if best == nil then
        discovery.empty_inventory, discovery.empty_pressure, discovery.empty_thermal =
            inventory_revision, pressure, thermal
        discovery.empty_late = late
        discovery.empty_x, discovery.empty_z = x, z
        discovery.center_x, discovery.center_z = center.x, center.z
        discovery.retry_at = Discovery.RetryAt(inst)
        for _, block in pairs(inst._my_friend_unreachable or {}) do
            if block.untiltime > GetTime() then discovery.retry_at = math.min(discovery.retry_at, block.untiltime) end
        end
        for _, item in ipairs(inst.components.inventory:ReferenceAllItems()) do
            for _, field in ipairs({"_my_friend_player_organize_until", "_my_friend_player_equipped_until"}) do
                local deadline = item[field]
                if deadline ~= nil and deadline > GetTime() then
                    discovery.retry_at = math.min(discovery.retry_at, deadline)
                end
            end
        end
        return
    end
    discovery.empty_inventory = nil
    return StoreAction(inst, best, bestplan, keep, eligible, function(action)
        return Relaxed(inst, action, pressure) and Policy.GetLeader(inst) == leader and WithinArea(best)
    end, range)
end

function M.HandOver(inst, command, item, count)
    local action = BufferedAction(inst, command.player, ACTIONS.MY_FRIEND_HANDOVER, item)
    action.arrivedist = 2
    action._my_friend_give_count = count
    return Policy.GuardAction(inst, action, 32)
end

function M.WorkDelivery(inst, command)
    if command.id ~= "grass" and command.id ~= "harvest" then return end
    local totals = Totals(inst)
    for _, item in ipairs(inst.components.inventory:ReferenceAllItems()) do
        local count
        if command.id == "grass" and (item.prefab == "cutgrass" or item.prefab == "twigs") then
            count = math.max(0, (totals[item.prefab] or 0) - 20)
        elseif command.id == "harvest" and (M.IsSeed(item)
            or (command.harvest_products or {})[item.prefab]) then
            count = Count(item)
        end
        if count ~= nil and count > 0 then
            return M.HandOver(inst, command, item, math.min(count, Count(item)))
        end
    end
end

function M.GetAction(inst, command)
    local inv, player = inst.components.inventory, command.player
    command.initial_items = command.initial_items or Totals(inst)
    command.delivered = command.delivered or {}
    command.failed = command.failed or {}
    local chests = command.id == "tidy" and Chests(player, inst) or {}
    if command.id == "tidy" and not command.carried_sorted then
        local available = {}
        for _, chest in ipairs(chests) do
            if CanStore(inst, chest) and GetTime() >= (command.failed[chest.GUID] or 0) then
                available[#available + 1] = chest
            end
        end
        local keep = require("my_friend_base_ai").GetProtectedCounts(inst)
        local best, plan, eligible = ChooseChest(inst, available, keep)
        if best ~= nil then
            local action = StoreAction(inst, best, plan, keep, eligible,
                function() return inst._my_friend_command == command and IsChest(inst, best) end, 32)
            if action ~= nil then return action end
        end
        command.carried_sorted = true
        command.initial_items = Totals(inst)
    end
    local totals = Totals(inst)
    local equipment = EquipmentReserves.GetKeep(inst)
    local cargo, count
    for _, item in ipairs(inv:ReferenceAllItems()) do
        local surplus = (totals[item.prefab] or 0) - (command.initial_items[item.prefab] or 0)
        surplus = math.min(surplus, math.max(0, Count(item) - (equipment[item] or 0)))
        if surplus > 0 and not EquipmentReserves.IsCharacterEquipment(inst, item)
            and (command.id == "tidy" or command.id == "seeds" and M.IsSeed(item)) then
            cargo, count = item, math.min(Count(item), surplus)
            break
        end
    end
    if cargo ~= nil then
        if #chests > 0 then
            local best, score
            for _, chest in ipairs(chests) do
                local c = chest.components.container
                if CanStore(inst, chest) and c:CanTakeItemInSlot(cargo) and c:CanAcceptCount(cargo) > 0
                    and GetTime() >= (command.failed[chest.GUID] or 0) then
                    local matching = false
                    for _, stored in pairs(c.slots) do
                        if stored.prefab == cargo.prefab then matching = true break end
                    end
                    local value = (matching and 1000000 or 0) - inst:GetDistanceSqToInst(chest)
                    if score == nil or value > score then best, score = chest, value end
                end
            end
            if best == nil then require("my_friend_commands").Clear(inst) return end
            local plan = StorePlan(inst, best, command.initial_items)
            local action = StoreAction(inst, best, plan, command.initial_items, nil,
                function() return inst._my_friend_command == command end, 32)
            if action == nil then return end
            action:AddFailAction(function()
                if not action._my_friend_cancelled then command.failed[best.GUID] = GetTime() + 20 end
                if inst._my_friend_storage_action == action then inst._my_friend_storage_action = nil end
            end)
            return action
        end
        local handover = M.HandOver(inst, command, cargo, count)
        local valid = handover.validfn
        handover.validfn = function(act)
            if not cargo:IsValid() or valid ~= nil and not valid(act) then return false end
            local surplus = Count(cargo) - (EquipmentReserves.GetKeep(inst)[cargo] or 0)
            act._my_friend_give_count = math.min(count, surplus)
            return act._my_friend_give_count > 0
        end
        return handover
    end
    local p, best, nearest = player:GetPosition()
    for _, item in ipairs(Discovery.Find(p.x, 0, p.z, 32, {"_inventoryitem"},
        {"INLIMBO", "fire", "NOCLICK"})) do
        local ii = item.components.inventoryitem
        if ii ~= nil and ii.owner == nil and ii.canbepickedup
            and not command.delivered[item.GUID] and not item:HasTag("irreplaceable")
            and GetTime() >= (command.failed[item.GUID] or 0)
            and (command.id ~= "seeds" or M.IsSeed(item))
            and (command.id ~= "equipment"
                or item.components.equippable ~= nil and not item:HasTag("backpack"))
            and (inv:CanAcceptCount(item, 1) > 0
                or item.components.equippable ~= nil
                    and inv:GetEquippedItem(item.components.equippable.equipslot) == nil
                    and require("my_friend_equipment").Allowed(inst, item.components.equippable.equipslot))
            and not (item:HasTag("backpack") and GetTime()
                < (inst._my_friend_backpack_recover_after or 0))
            and not require("my_friend_navigation").IsBlocked(inst, item:GetPosition()) then
            local d = inst:GetDistanceSqToInst(item)
            if nearest == nil or d < nearest then best, nearest = item, d end
        end
    end
    if best == nil then
        local retrying = false
        for _, untiltime in pairs(command.failed) do
            if GetTime() < untiltime then retrying = true break end
        end
        if command.id ~= "seeds" and not retrying then require("my_friend_commands").Clear(inst) end
        return
    end
    local action = BufferedAction(inst, best, ACTIONS.PICKUP)
    action:AddFailAction(function()
        if not action._my_friend_cancelled then command.failed[best.GUID] = GetTime() + 15 end
    end)
    action.validfn = function()
        return best:IsValid() and best.components.inventoryitem.owner == nil
            and (command.id ~= "seeds" or M.IsSeed(best))
            and (command.id ~= "equipment"
                or best.components.equippable ~= nil and not best:HasTag("backpack"))
            and (best.components.equippable == nil
                or inst.components.inventory:GetEquippedItem(best.components.equippable.equipslot) ~= nil
                or require("my_friend_equipment").Allowed(inst, best.components.equippable.equipslot))
            and not (best:HasTag("backpack") and GetTime()
                < (inst._my_friend_backpack_recover_after or 0))
    end
    return Policy.GuardAction(inst, action, 32)
end

return M
