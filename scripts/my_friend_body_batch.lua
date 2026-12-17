local Discovery = require("my_friend_discovery")
-- One bounded discovery, then sequential vanilla actions; only the parent publishes receipts.
local Observation = require("my_friend_body_observation")
local M = {}
M.SKILLS = {work_many = true, pickup_many = true, move_items = true}
local BATCH_FIELDS = {targets = true, radius = true, filter = true}
local WORK_FIELDS = {action = true, target_type = true, count = true}
local MOVE_FIELDS = {mode = true, prefab = true, count = true, destination = true, radius = true}
local function API() return require("my_friend_body_api") end
function M.Eligible(inst, job, target)
    if target == nil or not target:IsValid() or target == inst then return false end
    local c = target.components
    if job.skill == "move_items" then
        local item = c.inventoryitem
        if target.prefab ~= job.args.prefab or item == nil or item.islockedinslot or c.stackable == nil
            or c.equippable ~= nil or item.cangoincontainer == false or target:HasTag("heavy") then return false end
        if job.deliver then
            return item:GetGrandOwner() == inst and item.owner ~= nil and item.owner.GUID ~= job.destination
                and (item.owner == inst or require("my_friend_inventory").CanWithdrawFrom(inst, item.owner))
                and not require("my_friend_food_storage").IsReserved(inst, target)
        end
    end
    if target:HasAnyTag("INLIMBO", "FX", "burnt", "fire")
        or (target:GetPosition().x - job.origin.x)^2 + (target:GetPosition().z - job.origin.z)^2 > job.radius^2
        or job.args.targets == nil and target:GetCurrentPlatform() ~= inst:GetCurrentPlatform() then return false end
    if job.skill ~= "work_many" then
        return not target:HasTag("heavy") and c.inventoryitem ~= nil and c.inventoryitem.owner == nil and c.inventoryitem.canbepickedup == true
            and not c.inventoryitem.islockedinslot
    end
    return Observation.MatchesWork(target, job.args.action, job.args.target_type)
end
function M.Prepare(inst, state, job)
    local a = job.args
    local moving = job.skill == "move_items"
    if a.action == "HAMMER" and a.targets == nil then return false, "explicit_hammer_targets_required" end
    -- A misspelled count or filter must never become "work on everything".
    for key in pairs(a) do
        if moving and not MOVE_FIELDS[key] or not moving and not BATCH_FIELDS[key] and not (job.skill == "work_many" and WORK_FIELDS[key]) then
            return false, "invalid_batch_arguments"
        end
    end
    if a.radius ~= nil and (type(a.radius) ~= "number" or a.radius ~= a.radius or a.radius < 1 or a.radius > 32)
        or a.filter ~= nil and (type(a.filter) ~= "string" or #a.filter > 120)
        or a.targets ~= nil and (type(a.targets) ~= "table" or #a.targets > 100)
        or job.skill == "work_many" and (not Observation.ValidWork(a.action, a.target_type) or ACTIONS[a.action] == nil)
        or a.count ~= nil and (type(a.count) ~= "number" or a.count < 1 or a.count > 40 or a.count % 1 ~= 0) then
        return false, "invalid_batch_arguments"
    end
    if moving then
        if a.count == nil or type(a.prefab) ~= "string" or #a.prefab > 80 or not a.prefab:match("^[%w_]+$")
            or a.mode ~= "collect" and a.mode ~= "deliver" then return false, "invalid_batch_arguments" end
        job.deliver = a.mode == "deliver"
        if job.deliver then
            if a.radius ~= nil then return false, "invalid_batch_arguments" end
            local dest = Observation.Resolve(state, a.destination)
            if dest == nil then return false, "unknown_handle:destination" end
            if dest == inst or not (require("my_friend_policy").IsLocalPlayer(dest)
                or require("my_friend_body_storage").Accessible(inst, dest)) then return false, "invalid_destination" end
            job.destination = dest.GUID
        elseif a.destination ~= nil then return false, "invalid_batch_arguments" end
    end
    job.requested = a.count
    job.replace_tree = job.requested ~= nil and a.targets == nil and a.action == "CHOP" and a.target_type == "tree"
    job.radius, job.queue, job.index, job.progress, job.completed_targets, job.skipped, job.failures =
        a.radius or (job.requested ~= nil and 32 or 20), {}, 0, 0, 0, 0, {}
    local candidates, seen = {}, {}
    if job.deliver then
        candidates = Observation.Items(inst)
    elseif a.targets ~= nil then
        for _, handle in ipairs(a.targets) do
            local target = Observation.Resolve(state, handle)
            if target == nil then return false, "unknown_handle:targets" end
            if job.skill=="pickup_many" and target:HasTag("heavy") then return false,"heavy_requires_single_pickup" end
            candidates[#candidates + 1] = target
        end
    else
        local p = job.origin
        candidates = Discovery.Find(p.x, 0, p.z, job.radius, nil, {"INLIMBO", "FX", "burnt", "fire"})
    end
    local matches = {}
    local filter = (a.filter or ""):lower()
    for _, target in ipairs(candidates) do
        if not seen[target.GUID] and M.Eligible(inst, job, target)
            and ((target.prefab or ""):lower():find(filter, 1, true)
                or tostring(Observation.Name(target) or ""):lower():find(filter, 1, true)) then
            seen[target.GUID] = true
            matches[#matches + 1] = {guid = target.GUID, distance = job.deliver and 0 or inst:GetDistanceSqToInst(target)}
        end
    end
    table.sort(matches, function(x, y)
        return x.distance == y.distance and x.guid < y.guid or x.distance < y.distance
    end)
    local limit = (job.replace_tree or moving) and 100 or job.requested or 100
    for i = 1, math.min(#matches, limit) do job.queue[i] = matches[i].guid end
    job.limited = job.requested == nil and #matches > limit
    job.cleanup = function()
        local child = job.child
        if child ~= nil and child.cleanup ~= nil then local fn = child.cleanup; child.cleanup = nil; fn() end
        job.child, job.queue, job.loot = nil, nil, nil
    end
    return true
end
local function Remaining(job)
    return job.requested and job.requested - (job.skill == "move_items" and job.progress or job.completed_targets)
end
local function Result(job)
    local remaining = Remaining(job)
    -- A drop can be picked up, merged or removed before the last tree falls.
    local drops
    if job.loot ~= nil then
        drops = {}
        local seen = {}
        for _, entry in ipairs(job.loot) do
            local item = Ents[entry.guid]
            local inv = item ~= nil and item:IsValid() and item.components.inventoryitem or nil
            if inv and inv.owner == nil and inv.canbepickedup and not inv.islockedinslot and item.prefab
                and not item:IsInLimbo() and not seen[entry.guid] then
                seen[entry.guid] = true
                local list = drops[item.prefab] or {}
                list[#list+1] = entry.handle
                drops[item.prefab] = list
            end
        end
    end
    return {count = job.skill ~= "work_many" and job.progress or nil, prefab = job.args.prefab, mode = job.args.mode,
        drops = drops, drops_limited = job.loot_limited, picked = job.picked,
        work_units = job.skill == "work_many" and job.progress or nil, targets = job.completed_targets,
        requested = job.requested, remaining = remaining, action = job.args.action, target_type = job.args.target_type,
        skipped = job.skipped, failures = job.failures, limited = job.limited or false,
        partial = (remaining or 0) > 0 or remaining == nil and (job.skipped > 0 or #job.failures > 0 or job.limited) or false}
end
function M.PartialResult(job)
    local result = Result(job)
    result.partial = true
    if job.child ~= nil and job.skill == "work_many" then result.work_units = result.work_units + (job.child.progress or 0) end
    if job.child ~= nil and job.skill == "move_items" then
        result.count = result.count + (job.child.total_moved or 0)
        result.remaining = job.requested - result.count
    end
    return result
end
function M.FinishChild(inst, child, status, result, reason)
    local parent = child.parent
    if child.cleanup ~= nil then local fn = child.cleanup; child.cleanup = nil; fn() end
    child.status, child.action = status, nil
    parent.child = nil
    parent.progress = parent.progress + (result ~= nil and (result.count or result.work_units or result.progress) or child.progress or 0)
    if child.skill == "pickup" and result ~= nil and result.prefab and (result.count or 0) > 0 then
        parent.picked = parent.picked or {}
        parent.picked[result.prefab] = (parent.picked[result.prefab] or 0) + result.count
    end
    if status == "completed" and (child.skill == "pickup" or child.skill == "transfer") and result ~= nil and result.count < child.count then
        status, reason = "failed", child.skill == "transfer" and "destination_full" or "inventory_full"
    end
    if status == "completed" then parent.completed_targets = parent.completed_targets + 1
    else
        if #parent.failures < 12 then parent.failures[#parent.failures + 1] = {target = child.args.target or child.args.item, reason = reason} end
        -- Only substitute untouched, automatically selected trees within the original scan.
        if parent.replace_tree and status == "failed" and (child.progress or 0) == 0
            and (reason == "unreachable" or reason == "target_lost" or reason == "target_not_workable" or reason == "wrong_work_action")
            and #parent.failures <= 3 and parent.index < #parent.queue then return end
        if parent.requested ~= nil or reason == "inventory_full" or reason == "inventory_full_or_equipment_slot_occupied"
            or reason == "missing_tool" or status == "interrupted" then
            API().Finish(inst, parent, status, Result(parent), reason)
        end
    end
end
local function NextTarget(inst, job)
    local remaining = Remaining(job)
    if remaining == 0 then return end
    local first = job.index + 1
    if first > #job.queue then return end
    -- Keep the nearest N selected at discovery, but visit from the current position.
    -- A skipped tree admits one replacement, never a new search or a wider radius.
    local last = remaining and math.min(#job.queue, job.index + remaining) or #job.queue
    if not job.deliver and job.args.targets == nil and first < last then
        local best, distance = first, math.huge
        for i = first, last do
            local target = Ents[job.queue[i]]
            if target ~= nil and target:IsValid() then
                local d = inst:GetDistanceSqToInst(target)
                if d < distance then best, distance = i, d end
            end
        end
        job.queue[first], job.queue[best] = job.queue[best], job.queue[first]
    end
    job.index = first
    return job.queue[first]
end
function M.GetAction(inst, state, job)
    for _ = 1, 101 do
        if job.child ~= nil then
            local child = job.child
            local action = child.action or require("my_friend_body_actions").GetAction(inst, state, child)
            if action ~= nil or job.child ~= nil or job.queue == nil then return action end
        end
        local guid = NextTarget(inst, job)
        if guid == nil then
            local failed = job.progress == 0 and #job.failures > 0
            local reason = failed and job.failures[1].reason
                or (Remaining(job) or 0) > 0 and (job.skill == "move_items" and "insufficient_items" or "insufficient_targets") or nil
            API().Finish(inst, job, reason ~= nil and "failed" or "completed", Result(job), reason)
            return
        end
        local target = (Ents or {})[guid]
        if M.Eligible(inst, job, target) then
            local child = {id = job.id, skill = job.skill == "work_many" and "work" or "pickup",
                args = {target = Observation.Handle(state, target), action = job.args.action}, parent = job,
                origin = job.origin, deadline = job.deadline, status = "running", issuer = job.issuer}
            if job.skill == "move_items" then
                if job.deliver then
                    child.skill = "transfer"
                    child.args = {item = child.args.target, destination = job.args.destination}
                end
                child.args.count = math.min(Remaining(job), Observation.Size(target))
            end
            -- Single-target work already finishes the resource when amount is omitted.
            local ok, reason = require("my_friend_body_actions").Prepare(inst, state, child)
            job.child = child
            if ok then return require("my_friend_body_actions").GetAction(inst, state, child) end
            M.FinishChild(inst, child, "failed", nil, reason)
        else job.skipped = job.skipped + 1 end
        if job.queue == nil then return end
    end
end
return M
