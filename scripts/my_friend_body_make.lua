-- Plan one requested product from live game data. All writes still go through
-- the regular pickup, transfer and craft jobs with their own execution checks.
local Observation = require("my_friend_body_observation")
local Recipes = require("my_friend_body_recipes")
local Storage = require("my_friend_body_storage")
local Inventory = require("my_friend_inventory")
local M = {}

-- Only ordinary material refinements. Never infer another building,
-- character action or a recipe that charges health/sanity as an intermediate.
local REFINE = {boards=true, cutstone=true, rope=true, papyrus=true, transistor=true}

local function Blocker(plan)
    if plan.prepared then return end
    if not plan.builder_tag_met then return "wrong_character" end
    if not plan.character_resources_ready then return "missing_character_resources" end
    if not plan.can_build_technology and #plan.stations == 0 then return "missing_technology" end
end

local function MergeCost(by_name, items, cost, amount)
    if amount <= 0 then return end
    local item = by_name[cost.prefab]
    if item == nil then
        item = {prefab=cost.prefab, required=0, available_for_crafting=cost.available_for_crafting}
        by_name[item.prefab] = item
        items[#items + 1] = item
    end
    item.required = item.required + amount
    item.missing = math.max(0, item.required - item.available_for_crafting)
end

function M.Plan(inst, state, args)
    local recipe = type(args.recipe) == "string" and GetValidRecipe(args.recipe) or nil
    if not recipe then return nil, "unknown_recipe" end
    local count = args.count == nil and 1 or args.count
    if type(count) ~= "number" or count % 1 ~= 0 or count < 1 or count > 40
        or args.include_storage ~= nil and type(args.include_storage) ~= "boolean"
        or args.allow_stow ~= nil and type(args.allow_stow) ~= "boolean"
        or args.position ~= nil and not recipe.placer then return nil, "invalid_arguments" end
    if recipe.placer and count ~= 1 then return nil, "distinct_placement_steps_required" end
    local storage = args.include_storage == true
    local nearby, steps, refinements = {}, {}, {}
    local goal = {recipe=recipe.name, count=count, storage_checked=storage}
    local plan = Recipes.Craft(inst, recipe, count)
    local craft = {recipe=recipe.name, count=count}
    if recipe.placer then
        local sites, why = require("my_friend_body_sites").Query(inst, state, {
            recipe=recipe.name, position=args.position, exact=args.position ~= nil})
        if not sites then return nil, why, goal end
        if not sites.sites[1] then
            goal.placement = sites.requested_site
            return nil, "placement_blocked", goal
        end
        craft.position = sites.sites[1].position
        goal.position = craft.position
    end
    if plan.prepared or plan.freebuild then
        return {{id="finish", skill="craft", arguments=craft}}, nil, goal
    end
    Recipes.Sources(inst, state, recipe, plan, storage, nearby)
    local why = Blocker(plan)
    if why then return nil, why, plan end
    -- Expand shortfalls one level at a time. Each pass merges shared costs
    -- before querying supply again (e.g. cut stone for both lab and circuits).
    for depth = 1, 6 do
        local costs, items, changed = {}, {}, false
        for _, cost in ipairs(plan.ingredients) do
            local short = plan.unavailable[cost.prefab] or 0
            local sub = short > 0 and REFINE[cost.prefab] and GetValidRecipe(cost.prefab) or nil
            if sub and (sub.product or sub.name) == cost.prefab and not sub.placer
                and not next(sub.character_ingredients or {}) and not next(sub.tech_ingredients or {}) then
                if depth > 5 or #refinements >= 32 then return nil, "refinement_cycle_or_depth", goal end
                local times = math.ceil(short / (sub.numtogive or 1))
                if times > 40 then return nil, "refinement_batch_too_large", goal end
                local part = Recipes.Craft(inst, sub, times)
                Recipes.Sources(inst, state, sub, part, storage, nearby)
                why = Blocker(part)
                if why then return nil, why, part end
                for _, ingredient in ipairs(part.ingredients) do
                    MergeCost(costs, items, ingredient, ingredient.required)
                end
                table.insert(refinements, 1, {id="refine_" .. (#refinements + 1), skill="craft",
                    arguments={recipe=sub.name, count=times}})
                MergeCost(costs, items, cost, cost.required - short)
                changed = true
            else
                MergeCost(costs, items, cost, cost.required)
            end
        end
        if not changed then break end
        plan.ingredients = items
        Recipes.Sources(inst, state, recipe, plan, storage, nearby)
    end
    local missing = {}
    for name, n in pairs(plan.unavailable) do if n > 0 then missing[name] = n end end
    if next(missing) then
        goal.missing = missing
        goal.supplies_limited = plan.supplies_limited
        return nil, "missing_materials", goal
    end
    goal.required = {}
    for _, cost in ipairs(plan.ingredients) do goal.required[cost.prefab] = cost.required end
    for _, step in ipairs(refinements) do goal.required[step.arguments.recipe] = step.arguments.count end
    for _, src in ipairs(plan.sources) do
        local remaining = src.count
        while remaining > 0 do
            if #steps + #refinements >= 63 then return nil, "too_many_material_steps", goal end
            local n = math.min(remaining, 40)
            local params = src.skill == "transfer" and {item=src.item, destination=src.destination, count=n}
                or {target=src.item, container=src.container, count=n}
            steps[#steps + 1] = {id="take_" .. (#steps + 1), skill=src.skill, arguments=params, prefab=src.prefab}
            remaining = remaining - n
        end
    end
    for _, step in ipairs(refinements) do steps[#steps + 1] = step end
    steps[#steps + 1] = {id="finish", skill="craft", arguments=craft}
    return steps, nil, goal
end

-- Free one actual inventory slot without dropping items, opening other
-- players' bags or depositing supplies needed by the unfinished recipe.
local BULK = {log=true, rocks=true, flint=true, twigs=true, cutgrass=true, pinecone=true,
    charcoal=true, cutreeds=true, nitre=true, marble=true, poop=true, ash=true}
local CHEST = {treasurechest=true, dragonflychest=true, scaledchest=true}
function M.CanStow(inst, item, goal)
    if not item or not item:IsValid() or not BULK[item.prefab] or goal.required[item.prefab] then return false end
    local c = item.components
    return c.inventoryitem ~= nil and c.inventoryitem.owner == inst and not c.inventoryitem.islockedinslot
        and c.equippable == nil and c.stackable ~= nil and Observation.Size(item) <= 40
        and inst.components.inventory:GetActiveItem() ~= item and not Inventory.IsPlayerProtected(item)
        and not require("my_friend_food_storage").IsReserved(inst, item)
end

function M.RoomStep(inst, state, job, step)
    local source = Observation.Resolve(state, step.arguments.target)
    local inv = inst.components.inventory
    if not source or source.prefab ~= step.prefab or not source.components.inventoryitem
        or inv:CanAcceptCount(source, step.arguments.count) >= step.arguments.count then return end
    local owner = source.components.inventoryitem.owner
    local opening = Observation.Resolve(state, step.arguments.container)
    local _, expected = Storage.Resolve(opening)
    if owner ~= expected or step.arguments.container and not Storage.Accessible(inst, opening) then return end
    local keep = require("my_friend_equipment_reserves").GetKeep(inst)
    local choices = {}
    for _, item in ipairs(Observation.Items(inst)) do
        if not keep[item] and M.CanStow(inst, item, job.goal) then choices[#choices+1] = item end
    end
    if #choices == 0 then return end
    for _, chest in ipairs(Observation.Nearby(inst, 32)) do
        if CHEST[chest.prefab] and chest:GetCurrentPlatform() == inst:GetCurrentPlatform()
            and Storage.Accessible(inst, chest) then
            for _, item in ipairs(choices) do
                local count = Observation.Size(item)
                if Inventory.CanStoreCount(inst, chest, item, count) >= count then
                    return {id="stow_" .. job.index, skill="transfer", stow=true, arguments={
                        item=Observation.Handle(state,item), count=count, destination=Observation.Handle(state,chest)}}
                end
            end
        end
    end
end

return M
