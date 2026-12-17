local M = {}
local Health = require("my_friend_health")
local Storage = require("my_friend_food_storage")

local HEALTH_THRESHOLD = .90
local HUNGER_THRESHOLD = .65
local SANITY_THRESHOLD = .60
local EXPIRING_DAYS = .35
local PERISH_BONUS_DAYS = .75
local FOOD_SUPPLY_HUNGER_THRESHOLD = .85
local FOOD_SUPPLY_MIN_COUNT = 4
local EMERGENCY_THRESHOLD = .15
local MIN_HEALING_RECOVERY = 1
local GetFoodDeltas

local function CanSurviveFood(inst, delta)
    local health = inst.components.health
    return health ~= nil and not health:IsDead()
        and (delta >= 0 or health.currenthealth + delta > 0)
end

local function Clamp(value, minimum, maximum)
    return math.max(minimum, math.min(maximum, value))
end

local function IsSeedFood(food)
    if food == nil then return false end
    local prefab = type(food) == "string" and food or food.prefab
    if type(prefab) == "string" and string.find(prefab, "seeds", 1, true) ~= nil then
        return true
    end
    return type(food) ~= "string" and food.HasTag ~= nil and food:HasTag("seed")
end

function M.IsSeedFood(food)
    return IsSeedFood(food)
end

local FORBIDDEN_FOOD_PREFABS = {
    glommerfuel = true,
    mandrake = true,
    royaljelly = true,
    royal_jelly = true,
    tallbirdegg = true,
}
local AUTONOMOUS_FORBIDDEN_FOOD_PREFABS = {
    deerclops_eyeball = true,
    minotaurhorn = true,
    jellybean = true,
    charcoal = true,
    ash = true,
}

function M.IsForbiddenFood(food)
    if food == nil then return false end
    local prefab = type(food) == "string" and food or food.prefab
    return FORBIDDEN_FOOD_PREFABS[prefab] == true
        or AUTONOMOUS_FORBIDDEN_FOOD_PREFABS[prefab] == true
end

function M.IsNonFoodMaterial(food)
    local prefab = type(food) == "string" and food or food ~= nil and food.prefab or nil
    return prefab == "charcoal" or prefab == "ash"
end

function M.Configure(inst)
    local eater = inst.components.eater
    if eater == nil or eater._my_friend_food_guard then return end
    eater._my_friend_food_guard = true
    local can = eater.CanEat
    eater.CanEat = function(self, food, ...)
        -- AI selection also reserves boss drops. Manual feeding continues to
        -- use the native diet rules; only universally forbidden foods block it.
        local prefab = type(food) == "string" and food or food ~= nil and food.prefab or nil
        return FORBIDDEN_FOOD_PREFABS[prefab] ~= true and can(self, food, ...)
    end
    local eat = eater.Eat
    eater.Eat = function(self, food, feeder, ...)
        -- Health can change after selection or during the eating animation.
        -- Player feeding retains its separate native diet/permission rules.
        if inst:HasTag("my_friend") and (feeder == nil or feeder == inst)
            and not M.CanSafelyEat(inst, food) then return false end
        local previous = inst._my_friend_eating_food
        inst._my_friend_eating_food = food
        local ok, result = pcall(eat, self, food, feeder, ...)
        inst._my_friend_eating_food = previous
        if not ok then error(result, 0) end
        return result
    end
end

local function HasMeaningfulRecovery(health, hunger, sanity)
    return math.max(0, health or 0) >= 5
        or math.max(0, hunger or 0) >= 5
        or math.max(0, sanity or 0) >= 5
end

local function IsWorthEating(food, health, hunger, sanity)
    -- Seasonal candy is a small snack. Keep the normal minimum for food
    -- gathering and reserves, which target substantial supplies.
    return HasMeaningfulRecovery(health, hunger, sanity)
        or food:HasTag("halloweencandy") and (health > 0 or hunger > 0 or sanity > 0)
end

function M.CanSelectFood(inst, food)
    local inv = food ~= nil and food:IsValid() and food.components ~= nil and food.components.inventoryitem or nil
    local eater = inst.components.eater
    if inv == nil or inv.islockedinslot or food.components.edible == nil or IsSeedFood(food)
        or M.IsForbiddenFood(food) or eater == nil or not eater:CanEat(food)
        or not eater:PrefersToEat(food) then return false, 0 end
    local stack = food.components.stackable
    local size = stack ~= nil and stack:StackSize() or 1
    local reserved = Storage.ReservedCount(inst, food, size)
    local portions = size - reserved
    return portions > 0 and (not eater.eatwholestack or reserved == 0), portions
end

function M.IsUsableFood(inst, food)
    if not M.CanSelectFood(inst, food) then return false end
    local health, hunger, sanity = GetFoodDeltas(inst, food)
    return HasMeaningfulRecovery(health, hunger, sanity)
end

local function GetMaximum(component, fallback)
    return component.GetMaxWithPenalty ~= nil and component:GetMaxWithPenalty()
        or component.max or component.maxhealth or fallback
end

local function IsSafeHealthDelta(inst, delta)
    if not CanSurviveFood(inst, delta) then return false end
    if delta >= 0 then return true end
    local health = inst.components.health
    local maximum = math.max(1, GetMaximum(health, health.currenthealth))
    return health.currenthealth / maximum > .35
        and health.currenthealth + delta > math.max(1, maximum * .10)
end

function M.CanHealWithFood(inst)
    return inst ~= nil and inst.prefab ~= "wormwood" and Health.CanReceiveHealing(inst)
end

local function GetStats(inst)
    local health = inst.components.health
    local hunger = inst.components.hunger
    local sanity = inst.components.sanity
    if health == nil or hunger == nil or sanity == nil then return end
    local hpmax = math.max(1, GetMaximum(health, health.currenthealth))
    local hungermax = math.max(1, GetMaximum(hunger, hunger.current))
    local sanitymax = math.max(1, GetMaximum(sanity, sanity.current))
    local food_heals = M.CanHealWithFood(inst)
    return {
        health = food_heals and health.currenthealth or hpmax,
        healthmax = hpmax,
        healthpercent = food_heals and Clamp(health.currenthealth / hpmax, 0, 1) or 1,
        hunger = hunger.current,
        hungermax = hungermax,
        hungerpercent = Clamp(hunger.current / hungermax, 0, 1),
        sanity = sanity.current,
        sanitymax = sanitymax,
        sanitypercent = Clamp(sanity.current / sanitymax, 0, 1),
    }
end

function M.GetStats(inst) return GetStats(inst) end

function M.GetMealHealthDeficit(inst, stats)
    stats = stats or GetStats(inst)
    if stats ~= nil and stats.healthpercent < HEALTH_THRESHOLD and stats.hungerpercent > .35 then
        return stats.healthmax - stats.health
    end
end

function M.MealMatchesRecovery(inst, food, stats)
    stats = stats or GetStats(inst)
    if stats == nil or not M.NeedsRecipeRecovery(inst, stats) then return true end
    local recovery, _, health, hunger, sanity = M.Evaluate(inst, food, stats)
    local missing = M.GetMealHealthDeficit(inst, stats)
    if missing ~= nil then
        return recovery ~= nil and health >= math.min(20, missing)
    end
    if recovery == nil then return false end
    if stats.sanitypercent < SANITY_THRESHOLD and stats.hungerpercent >= HUNGER_THRESHOLD
        and not M.NeedsFoodSupply(inst) then
        return sanity >= math.min(10, stats.sanitymax - stats.sanity)
    end
    return true
end

function M.NeedsRecipeRecovery(inst, stats)
    stats = stats or GetStats(inst)
    return stats ~= nil and (stats.healthpercent < .90
        or stats.hungerpercent < .65 or stats.sanitypercent < .60)
end

local SUGAR_SCAN_COOLDOWN = 4 * 60
local function IsSugar(item)
    return item ~= nil and item:IsValid() and item.prefab == "jellybean"
        and item.components ~= nil and item.components.edible ~= nil
        and item.components.inventoryitem ~= nil
end

local function CanEatSugar(inst, item)
    local eater = inst.components.eater
    local ii = item ~= nil and item.components ~= nil and item.components.inventoryitem or nil
    return IsSugar(item) and ii ~= nil and not ii.islockedinslot
        and eater ~= nil and eater:CanEat(item) and eater:PrefersToEat(item)
        and not require("my_friend_food_storage").IsReserved(inst, item)
end

local function HasEnoughHealingFood(inst, stats)
    local cached = inst._my_friend_sugar_healing_cache
    if cached ~= nil and GetTime() < cached.untiltime then return cached.enough end
    local deficit = math.max(0, stats.healthmax - stats.health)
    if deficit <= 0 then
        inst._my_friend_sugar_healing_cache = {enough = true, untiltime = GetTime() + 1.5}
        return true
    end
    local total = 0
    for _, item in ipairs(require("my_friend_food_storage").ReferenceItems(inst)) do
        if item ~= nil and item:IsValid() and not M.IsForbiddenFood(item)
            and item.components ~= nil and item.components.edible ~= nil
            and item.components.inventoryitem ~= nil
            and not item.components.inventoryitem.islockedinslot
            and item.components.inventoryitem:GetGrandOwner() == inst
            and not require("my_friend_food_storage").IsReserved(inst, item)
            and inst.components.eater:CanEat(item)
            and inst.components.eater:PrefersToEat(item) then
            local health = GetFoodDeltas(inst, item)
            if health > 0 then
                local stack = item.components.stackable
                local count = not inst.components.eater.eatwholestack and stack ~= nil and stack:StackSize() or 1
                total = total + health * count
            end
        end
    end
    local enough = total >= deficit
    inst._my_friend_sugar_healing_cache = {enough = enough, untiltime = GetTime() + 1.5}
    return enough
end

local function CanSugarSource(inst, source)
    return source ~= nil and source:IsValid() and source.components ~= nil
        and source.components.container ~= nil
        and not source:HasAnyTag("INLIMBO", "burnt", "fire")
        and not source.components.container.readonlycontainer
        and not source.components.container:IsRestricted(inst)
        and not source.components.container:IsOpenedByOthers(inst)
        and require("my_friend_inventory").CanWithdrawFrom(inst, source)
        and require("my_friend_policy").InRange(inst, source)
        and inst:GetCurrentPlatform() == source:GetCurrentPlatform()
end

local function FindCarriedSugar(inst)
    for _, item in ipairs(require("my_friend_food_storage").ReferenceItems(inst)) do
        if CanEatSugar(inst, item) and item.components.inventoryitem:GetGrandOwner() == inst then
            return item
        end
    end
end

local function FindSugar(inst)
    local carried = FindCarriedSugar(inst)
    if carried ~= nil then return carried, inst end
    if TheSim == nil or inst.Transform == nil then return end
    local x, y, z = inst.Transform:GetWorldPosition()
    for _, entity in ipairs(require("my_friend_discovery").Find(x, y, z, 20, nil,
        {"INLIMBO", "burnt", "fire"})) do
        local inventoryitem = entity.components ~= nil and entity.components.inventoryitem or nil
        if CanEatSugar(inst, entity) and inventoryitem.owner == nil and inventoryitem.canbepickedup
            and entity:HasTag("_inventoryitem")
            and entity:GetCurrentPlatform() == inst:GetCurrentPlatform()
            and require("my_friend_policy").InRange(inst, entity) then
            return entity, nil
        end
        if CanSugarSource(inst, entity) then
            for _, item in ipairs(entity.components.container:GetAllItems()) do
                if CanEatSugar(inst, item) and item.components.inventoryitem.owner == entity then
                    return item, entity
                end
            end
        end
    end
end

function M.AnswerSugar(inst, player, text)
    local pending = inst ~= nil and inst._my_friend_sugar_question or nil
    if pending == nil or pending.player ~= player
        or require("my_friend_policy").GetLeader(inst) ~= player
        or GetTime() >= pending.deadline then return false end
    local answer = require("my_friend_chat_replies").Match("sugar", text)
    if answer == "yes" then
        inst._my_friend_sugar_question = nil
        inst._my_friend_sugar_approved = pending
        pending.deadline = GetTime() + 30
        require("my_friend_dialogue").RandomReply(inst, "sugar_accept")
        inst._my_friend_replan_requested = true
        return true
    elseif answer == "no" then
        inst._my_friend_sugar_question = nil
        inst._my_friend_sugar_approved = nil
        require("my_friend_dialogue").RandomReply(inst, "sugar_decline")
        inst._my_friend_replan_requested = true
        return true
    end
    return false
end

function M.GetSugarAction(inst)
    local stats = GetStats(inst)
    if stats == nil or stats.healthpercent >= .20 or HasEnoughHealingFood(inst, stats) then
        inst._my_friend_sugar_question, inst._my_friend_sugar_approved = nil, nil
        return
    end
    local now = GetTime()
    local policy = require("my_friend_policy")
    local leader = policy.GetLeader(inst)
    if not policy.IsLocalPlayer(leader) or policy.DistanceSq(inst, leader) > 20^2 then
        inst._my_friend_sugar_question, inst._my_friend_sugar_approved = nil, nil
        return
    end
    local pending = inst._my_friend_sugar_question
    if pending ~= nil and (now >= pending.deadline or pending.player ~= leader
        or not CanEatSugar(inst, pending.item)) then
        inst._my_friend_sugar_question = nil
        pending = nil
    end
    local approved = inst._my_friend_sugar_approved
    if approved ~= nil and (now >= approved.deadline or approved.player ~= leader) then
        inst._my_friend_sugar_approved = nil
        approved = nil
    end
    if approved == nil and pending ~= nil then return end
    if approved == nil then
        if now < (inst._my_friend_sugar_scan_after or 0) then return end
        inst._my_friend_sugar_scan_after = now + SUGAR_SCAN_COOLDOWN
        local item, source = FindSugar(inst)
        if item == nil then return end
        inst._my_friend_sugar_question = {player = leader, item = item, source = source,
            deadline = now + 30}
        require("my_friend_dialogue").RandomReply(inst, "sugar_ask", leader:GetDisplayName())
        return
    end
    local item, source = approved.item, approved.source
    if not CanEatSugar(inst, item) then inst._my_friend_sugar_approved = nil; return end
    if source == inst and item.components.inventoryitem:GetGrandOwner() == inst then
        local action = BufferedAction(inst, nil, ACTIONS.EAT, item)
        action.validfn = function()
            local current = GetStats(inst)
            return current ~= nil and current.healthpercent < .20
                and inst._my_friend_sugar_approved == approved and GetTime() < approved.deadline
                and policy.GetLeader(inst) == approved.player
                and CanEatSugar(inst, item) and item.components.inventoryitem:GetGrandOwner() == inst
        end
        action:AddSuccessAction(function()
            inst._my_friend_sugar_approved = nil
            inst._my_friend_sugar_healing_cache = nil
        end)
        action:AddFailAction(function()
            inst._my_friend_sugar_approved = nil
            inst._my_friend_sugar_healing_cache = nil
        end)
        return action
    end
    if source == nil then
        local action = BufferedAction(inst, item, ACTIONS.PICKUP)
        action.validfn = function()
            return inst._my_friend_sugar_approved == approved and GetTime() < approved.deadline
                and policy.GetLeader(inst) == approved.player
                and CanEatSugar(inst, item) and item.components.inventoryitem.owner == nil
                and item.components.inventoryitem.canbepickedup
        end
        action:AddSuccessAction(function()
            if inst._my_friend_sugar_approved == approved
                and item.components.inventoryitem:GetGrandOwner() == inst then
                approved.source = inst
            end
        end)
        action:AddFailAction(function() inst._my_friend_sugar_approved = nil end)
        return action
    end
    if not CanSugarSource(inst, source) then inst._my_friend_sugar_approved = nil; return end
    if inst.components.inventory:CanAcceptCount(item, 1) < 1 then return end
    local action = BufferedAction(inst, source, ACTIONS.MY_FRIEND_WITHDRAW, item)
    action._my_friend_withdraw_count = 1
    action.validfn = function()
        return inst._my_friend_sugar_approved == approved and GetTime() < approved.deadline
            and policy.GetLeader(inst) == approved.player
            and CanEatSugar(inst, item) and CanSugarSource(inst, source)
            and item.components.inventoryitem.owner == source
    end
    action:AddSuccessAction(function()
        if inst._my_friend_sugar_approved == approved then
            local carried = FindCarriedSugar(inst)
            if carried ~= nil then approved.item, approved.source = carried, inst
            else inst._my_friend_sugar_approved = nil end
        end
    end)
    action:AddFailAction(function() inst._my_friend_sugar_approved = nil end)
    return action
end

function M.IsEmergency(inst, stats)
    stats = stats or GetStats(inst)
    return stats ~= nil and (stats.hungerpercent <= EMERGENCY_THRESHOLD
        or stats.healthpercent <= EMERGENCY_THRESHOLD)
end

GetFoodDeltas = function(inst, food)
    local eater = inst.components.eater
    local edible = food.components.edible
    local memorymult = inst.components.foodmemory ~= nil
        and inst.components.foodmemory:GetFoodMultiplier(food.prefab) or 1
    local stackmult = eater.eatwholestack and edible:GetStackMultiplier() or 1
    local health, hunger, sanity = 0, 0, 0
    if edible.healthvalue >= 0 or eater:DoFoodEffects(food) then
        health = edible:GetHealth(inst) * memorymult * eater.healthabsorption
    end
    hunger = edible:GetHunger(inst) * memorymult * eater.hungerabsorption
    if edible.sanityvalue >= 0 or eater:DoFoodEffects(food) then
        sanity = edible:GetSanity(inst) * memorymult * eater.sanityabsorption
    end
    if eater.custom_stats_mod_fn ~= nil then
        health, hunger, sanity = eater.custom_stats_mod_fn(
            inst, health, hunger, sanity, food, inst)
    end
    if health > 0 and not M.CanHealWithFood(inst) then health = 0 end
    return health * stackmult, hunger * stackmult, sanity * stackmult
end

function M.CanSafelyEat(inst, food)
    if food == nil or not food:IsValid() or food.components == nil
        or food.components.edible == nil or inst.components.eater == nil then return false end
    return IsSafeHealthDelta(inst, GetFoodDeltas(inst, food))
end

-- A soul uses the native souleater branch of EAT and has no edible component.
function M.CanEatCarried(inst, item)
    if item ~= nil and item.prefab == "wortox_soul" then
        return require("my_friend_wortox").FindHungerSoul(inst, item) == item
    end
    return M.CanSelectFood(inst, item) and M.CanSafelyEat(inst, item)
        and item.components.inventoryitem:GetGrandOwner() == inst
end

function M.CanForageFood(inst, item)
    if not M.CanSelectFood(inst, item) then return false end
    local health, hunger, sanity = GetFoodDeltas(inst, item)
    return HasMeaningfulRecovery(health, hunger, sanity)
        and (inst.components.hunger:GetPercent() >= .25 or hunger > 0 and IsSafeHealthDelta(inst, health))
end

function M.CanForageCrop(inst, prefab)
    if type(prefab) ~= "string" or IsSeedFood(prefab) or M.IsForbiddenFood(prefab) then return false end
    if inst.components.hunger:GetPercent() >= .25 then return true end
    -- The bush has no edible component. Check the actual product against the
    -- character's diet; share the verdict between local and distant searches.
    local cache, now = inst._my_friend_forage_foods, GetTime()
    local hp = inst.components.health.currenthealth
    if cache == nil or now >= cache.untiltime or cache.health ~= hp then
        cache = {untiltime = now + 10, health = hp, products = {}}
        inst._my_friend_forage_foods = cache
    end
    if cache.products[prefab] == nil then
        local sample = SpawnPrefab(prefab)
        local useful = false
        if sample ~= nil then
            local ok, result = pcall(M.CanForageFood, inst, sample)
            sample:Remove()
            if not ok then error(result, 0) end
            useful = result
        end
        cache.products[prefab] = useful
    end
    return cache.products[prefab]
end

local function IsInBeargerSack(item)
    local inventoryitem = item ~= nil and item.components ~= nil
        and item.components.inventoryitem or nil
    local owner = inventoryitem ~= nil and inventoryitem.owner or nil
    return owner ~= nil and owner.prefab == "beargerfur_sack"
end

local function ScoreDelta(delta, current, maximum, gainweight, harmweight)
    if delta > 0 then
        if gainweight == 0 then return 0 end
        local usable = math.min(delta, math.max(0, maximum - current))
        local wasted = delta - usable
        return usable / maximum * 100 * gainweight
            - wasted / maximum * 25
    elseif delta < 0 then
        return delta / maximum * 100 * harmweight
    end
    return 0
end

local function GetPerishData(food)
    local perishable = food.components.perishable
    if perishable == nil or perishable.perishremainingtime == nil then return nil, 0 end
    local day = TUNING.TOTAL_DAY_TIME
    local days = perishable.perishremainingtime / day
    local bonus = Clamp((PERISH_BONUS_DAYS - days) / PERISH_BONUS_DAYS, 0, 1) * 12
    return days, bonus
end

function M.Evaluate(inst, food, stats)
    if not M.CanSelectFood(inst, food) then return end

    stats = stats or GetStats(inst)
    if stats == nil then return end
    local health, hunger, sanity = GetFoodDeltas(inst, food)
    if not IsSafeHealthDelta(inst, health) then return end
    if not IsWorthEating(food, health, hunger, sanity) then return end
    if M.IsEmergency(inst, stats) then
        -- Actual eater deltas include spoilage, food memory and character
        -- absorption; low-health harm was already rejected above.
        local perishdays = GetPerishData(food)
        local healing = math.min(math.max(0, health), stats.healthmax - stats.health)
        local calories = math.min(math.max(0, hunger), stats.hungermax - stats.hunger)
        -- Low health alone does not make calories a healing resource. In a
        -- hunger emergency a safe serving can still prevent starvation.
        if not (stats.healthpercent < HEALTH_THRESHOLD and health >= MIN_HEALING_RECOVERY and healing > 0
            or stats.hungerpercent < HUNGER_THRESHOLD and calories > 0
            or stats.sanitypercent < SANITY_THRESHOLD and sanity > 0) then return end
        local score = healing * (stats.healthpercent <= EMERGENCY_THRESHOLD and 8 or 2)
            + calories * (stats.hungerpercent <= EMERGENCY_THRESHOLD and 5 or 1)
            + math.min(0, health) * 8 + math.min(0, hunger) * 3 + math.min(0, sanity)
        if stats.healthpercent < .90 and healing > 0 then
            score = score + healing * 100
        end
        return math.max(1, 100 + score), perishdays, health, hunger, sanity
    end
    if require("my_friend_food_rules").NeedsRoasting(inst, food, health)
        and stats.hungerpercent > .2 and stats.healthpercent > .35 then return end
    if hunger < 0 and stats.hunger + hunger <= 0 then return end

    local routine_need = stats.healthpercent < HEALTH_THRESHOLD
        or stats.hungerpercent < HUNGER_THRESHOLD
        or stats.sanitypercent < SANITY_THRESHOLD
    local needhealth = stats.healthpercent < HEALTH_THRESHOLD
    local needhunger = stats.hungerpercent < HUNGER_THRESHOLD
    local needsanity = stats.sanitypercent < SANITY_THRESHOLD
    local perishdays, perishbonus = GetPerishData(food)
    local expiring = perishdays ~= nil and perishdays <= EXPIRING_DAYS
    if not routine_need and not expiring then return end

    -- A fraction of one health point cannot justify a meal for healing alone.
    -- Calories and sanity can still justify it when those stats need recovery.
    if routine_need and not (needhealth and health >= MIN_HEALING_RECOVERY
        or needhunger and hunger > 0 or needsanity and sanity > 0) then return end

    local healthdeficit = math.max(0, stats.healthmax - stats.health)
    local hungerdeficit = math.max(0, stats.hungermax - stats.hunger)
    local sanitydeficit = math.max(0, stats.sanitymax - stats.sanity)
    local usefulhealth = math.min(math.max(0, health), healthdeficit)
    local usefulhunger = math.min(math.max(0, hunger), hungerdeficit)
    local usefulsanity = math.min(math.max(0, sanity), sanitydeficit)
    local wastedhealth = math.max(0, health) - usefulhealth
    local wastedhunger = math.max(0, hunger) - usefulhunger
    local wastedsanity = math.max(0, sanity) - usefulsanity

    -- Health takes precedence over ordinary hunger recovery. When health is
    -- below 90% and hunger is not critical, reject meals that heal only a
    -- small amount while spending a large amount of hunger value. This is
    -- the hard guard that keeps meatballs and similar foods from being used
    -- as emergency healing when a better healing food is available.
    local health_priority = needhealth and stats.hungerpercent > .35
    if health_priority then
        local required_healing = math.min(20, healthdeficit)
        if usefulhealth < required_healing
            and wastedhunger > math.max(12, usefulhealth * 2) then return end
    end

    -- Do not consume a large meal for a tiny single-stat benefit. This is
    -- especially important for meatballs: they add a lot of hunger but only
    -- five sanity, so repeatedly eating them while nearly full wastes food.
    if needsanity and not needhealth and not needhunger
        and (usefulsanity < 10
            and (wastedhunger > math.max(10, usefulsanity * 3)
                or wastedhealth > math.max(10, usefulsanity * 3))
            or usefulsanity < 6
                and (wastedhunger > 4 or wastedhealth > 4)) then return end
    if needhunger and not needhealth and not needsanity
        and (usefulhunger < 12
            and (wastedhealth > math.max(10, usefulhunger * 3)
                or wastedsanity > math.max(10, usefulhunger * 3))
            or usefulhunger < 6
                and (wastedhealth > 4 or wastedsanity > 4)) then return end
    if needhealth and not needhunger and not needsanity
        and (usefulhealth < 10
            and (wastedhunger > math.max(10, usefulhealth * 3)
                or wastedsanity > math.max(10, usefulhealth * 3))
            or usefulhealth < 6
                and (wastedhunger > 4 or wastedsanity > 4)) then return end

    local healthgain = 2.8 + 8.5 * (1 - stats.healthpercent)^2
    local hungergain = 2.2 + 7.5 * (1 - stats.hungerpercent)^2
    local sanitygain = 1.5 + 5 * (1 - stats.sanitypercent)^2
    local score = ScoreDelta(health, stats.health, stats.healthmax,
            routine_need and not needhealth and 0 or healthgain, 8 + 12 * (1 - stats.healthpercent)^2)
        + ScoreDelta(hunger, stats.hunger, stats.hungermax,
            routine_need and not needhunger and 0 or hungergain, 6 + 9 * (1 - stats.hungerpercent)^2)
        + ScoreDelta(sanity, stats.sanity, stats.sanitymax,
            routine_need and not needsanity and 0 or sanitygain, 4 + 6 * (1 - stats.sanitypercent)^2)
        + (routine_need and 0 or perishbonus)

    -- Below 90% health, healing is the primary reason to eat. This keeps a
    -- high-calorie but weak healing food from winning over a proper healing
    -- meal just because hunger is also below its routine threshold.
    if health_priority and usefulhealth > 0 then
        score = score + usefulhealth / stats.healthmax * 600
    end

    score = score - wastedhealth / stats.healthmax * 15
        - wastedhunger / stats.hungermax * 35
        - wastedsanity / stats.sanitymax * 15
    if needsanity and not needhealth and not needhunger then
        score = score - wastedhunger / stats.hungermax * 35
    elseif needhunger and not needhealth and not needsanity then
        score = score - wastedsanity / stats.sanitymax * 20
    end

    local useful = usefulhealth + usefulhunger + usefulsanity
    if useful <= 0 or score <= 0 then return end
    return score, perishdays, health, hunger, sanity
end

function M.FindBestFood(inst)
    local inventory = inst.components.inventory
    local stats = GetStats(inst)
    if inventory == nil or inst.components.eater == nil or stats == nil then return end
    if inst.prefab == "wortox" then
        local soul = require("my_friend_wortox").FindHungerSoul(inst)
        if soul ~= nil then return soul, 10000 end
    end
    local best, bestscore, bestperish
    for _, food in ipairs(inventory:ReferenceAllItems()) do
        local score, perish
        if not IsInBeargerSack(food) then score, perish = M.Evaluate(inst, food, stats) end
        if score ~= nil and inst.prefab == "wathgrithr" and food.prefab == "meat_dried" then
            score = score + 10000
        end
        if score ~= nil and (bestscore == nil or score > bestscore + .001
            or math.abs(score - bestscore) <= .001
                and (perish or math.huge) < (bestperish or math.huge)) then
            best, bestscore, bestperish = food, score, perish
        end
    end
    return best, bestscore
end

-- Explicit meals ignore fullness, but retain the same health safety guard.
function M.CommandScore(inst, food, positive_only)
    if not M.CanSelectFood(inst, food) then return end
    if M.IsEmergency(inst) then
        local score = M.Evaluate(inst, food)
        return score, score ~= nil
    end
    local health, hunger, sanity = GetFoodDeltas(inst, food)
    if not IsWorthEating(food, health, hunger, sanity) then return end
    if not IsSafeHealthDelta(inst, health) then return end
    if hunger < 0 and inst.components.hunger.current + hunger <= 0 then return end
    local positive = health >= 0 and hunger >= 0 and sanity >= 0
    if positive_only and not positive then return end
    return health * 3 + hunger + sanity * 2, positive
end

function M.FindCommandFood(inst, positive_only)
    if inst.prefab == "wortox" then
        local soul = require("my_friend_wortox").FindHungerSoul(inst)
        if soul ~= nil then return soul end
    end
    local best, score
    for _, food in ipairs(inst.components.inventory:ReferenceAllItems()) do
        local value = not IsInBeargerSack(food)
            and M.CommandScore(inst, food, positive_only) or nil
        if value ~= nil and inst.prefab == "wathgrithr" and food.prefab == "meat_dried" then
            value = value + 10000
        end
        if value ~= nil and (score == nil or value > score) then best, score = food, value end
    end
    return best
end

function M.GetEatAction(inst, commanded_food)
    if commanded_food == nil and inst._my_friend_command ~= nil
        and inst._my_friend_command.id == "food" then return end
    if commanded_food ~= nil and IsSeedFood(commanded_food) then return end
    if commanded_food ~= nil and M.IsForbiddenFood(commanded_food) then return end
    if inst.sg == nil or inst.sg:HasStateTag("busy") or inst:HasTag("playerghost")
        or inst.components.health == nil or inst.components.health:IsDead()
        or inst._my_friend_backpack_target ~= nil or inst._my_friend_backpack_action then return end
    if commanded_food == nil then
        local preferred = inst.prefab == "wortox"
            and require("my_friend_wortox").FindHungerSoul(inst) or nil
        if inst.prefab == "wathgrithr" then
            local best = M.FindBestFood(inst)
            if best ~= nil and best.prefab == "meat_dried" then preferred = best end
        end
        if preferred ~= nil then commanded_food = preferred end
    end
    if commanded_food == nil then
        local action = require("my_friend_container_ai").GetCarriedFoodAction(inst)
        if action ~= nil then return action end
    end
    if inst._my_friend_container_action then return end
    if commanded_food == nil and GetTime() < (inst._my_friend_eat_after or 0)
        and not M.IsEmergency(inst) and inst.components.hunger:GetPercent() >= .2 then return end
    local food = commanded_food or M.FindBestFood(inst)
    if food == nil then return M.GetSugarAction(inst) end
    local function CanEatSelected()
        return M.CanEatCarried(inst, food)
    end
    if not CanEatSelected() then return end
    if commanded_food == nil and food.prefab ~= "meat_dried" and not M.IsEmergency(inst)
        and require("my_friend_recipe_cooking").ShouldReserve(inst, food) then return end
    local action = BufferedAction(inst, nil, ACTIONS.EAT, food)
    action.validfn = CanEatSelected
    action:AddSuccessAction(function()
        inst._my_friend_food_supply_cache = nil
        inst._my_friend_eat_after = GetTime() + 2
        inst._my_friend_next_greeting = GetTime() + 5
    end)
    action:AddFailAction(function() inst._my_friend_eat_after = GetTime() + 1 end)
    return action
end

function M.GetFoodSupply(inst)
    local hunger = inst.components.hunger
    local inventory = inst.components.inventory
    local eater = inst.components.eater
    if hunger == nil or inventory == nil or eater == nil then return 0 end
    local cached = inst._my_friend_food_supply_cache
    if cached ~= nil and GetTime() < cached.untiltime and cached.command == inst._my_friend_command
        and cached.revision == inst._my_friend_discovery_inventory then return cached.supply end
    local supply = inst.prefab == "wortox" and require("my_friend_wortox").GetSoulFoodSupply(inst) or 0
    for _, item in ipairs(Storage.ReferenceItems(inst)) do
        local usable, portions = M.CanSelectFood(inst, item)
        if usable then
            local health, calories, sanity = GetFoodDeltas(inst, item)
            if HasMeaningfulRecovery(health, calories, sanity) and health >= 0 then
                supply = supply + math.max(0, calories) * (eater.eatwholestack and 1 or portions)
            end
        end
    end
    inst._my_friend_food_supply_cache = {supply = supply, untiltime = GetTime() + 1.5,
        command = inst._my_friend_command, revision = inst._my_friend_discovery_inventory}
    return supply
end

function M.NeedsFoodSupply(inst)
    return M.GetFoodSupply(inst) < M.GetFoodSupplyTarget(inst)
end

function M.GetFoodSupplyTarget(inst)
    local follower = inst.components.follower
    local leader = follower ~= nil and follower:GetLeader() or nil
    local days = leader ~= nil and leader:IsValid() and 1 or 2
    if days == 2 and (inst._my_friend_base == nil or not inst._my_friend_base.complete) then
        days = 1
    end
    return M.GetDailyHunger(inst) * days
end

function M.GetDailyHunger(inst)
    local hunger = inst.components.hunger
    local rate = hunger ~= nil and hunger.hungerrate or nil
    return math.max(1, (rate or (75 / TUNING.TOTAL_DAY_TIME))
        * TUNING.TOTAL_DAY_TIME)
end

M.GetFoodDeltas = GetFoodDeltas

function M.NeedsFoodSupplyAtPercent(hungerpercent, foodcount)
    return hungerpercent < FOOD_SUPPLY_HUNGER_THRESHOLD
        and foodcount < FOOD_SUPPLY_MIN_COUNT
end

return M
