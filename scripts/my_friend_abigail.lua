local M = {}
local Wendy = require("my_friend_wendy")

-- Abigail belongs to Wendy's ghostlybond. Every entry point is gated on it so
-- that a companion switched to any other character runs none of this code.
function M.IsOwner(inst)
    return inst ~= nil and inst.components ~= nil
        and inst.components.ghostlybond ~= nil
end

local function SkinName(name)
    return type(name) == "string" and name ~= "" and name or nil
end

local function CurrentSkin(inst, ghost)
    if ghost ~= nil and ghost:IsValid() then
        local name = SkinName(ghost.skinname)
        -- Players can also change Abigail through a flower while borrowing Wendy.
        if name ~= nil or not inst:HasTag("my_friend") then
            return name, name ~= nil and ghost.skin_id or nil
        end
    end
    return inst._my_friend_abigail_skin, inst._my_friend_abigail_skin_id
end

local function RestoreSkin(inst, name, id, record)
    local ghost = inst.components.ghostlybond.ghost
    name = SkinName(name) or record ~= nil and SkinName(record.skinname) or nil
    if name == nil and ghost ~= nil and ghost:IsValid() then name = SkinName(ghost.skinname) end
    if name ~= nil and record ~= nil and record.skinname == name then id = id or record.skin_id end
    inst._my_friend_abigail_skin = name
    inst._my_friend_abigail_skin_id = name ~= nil and id or nil
    if name == nil or ghost == nil or not ghost:IsValid() or ghost._playerlink ~= inst then return end
    if ghost.skinname ~= name or id ~= nil and ghost.skin_id ~= id then
        TheSim:ReskinEntity(ghost.GUID, ghost.skinname, name, id)
    else
        -- The native skin is a symbol override, independent of the ghost's
        -- current build (normal, shadow or gestalt). Refresh it after linking.
        local skin = Prefabs ~= nil and Prefabs[name] or nil
        if skin ~= nil and skin.base_prefab == "abigail" and skin.init_fn ~= nil then
            skin.init_fn(ghost)
        end
    end
    if ghost.skinname == name then inst._my_friend_abigail_skin_id = ghost.skin_id or id end
    if inst.components.pethealthbar ~= nil then inst.components.pethealthbar:SetPetSkin(ghost.skinname) end
end

function M.Save(inst, data)
    if not M.IsOwner(inst) then return end
    data.my_friend_abigail_skin, data.my_friend_abigail_skin_id = CurrentSkin(inst, inst.components.ghostlybond.ghost)
    data.my_friend_abigail_resting = inst._my_friend_abigail_resting
    data.my_friend_abigail_next = math.max(0, (inst._my_friend_abigail_next or 0) - GetTime())
end

function M.Load(inst, data)
    if not M.IsOwner(inst) or data == nil then return end
    inst._my_friend_abigail_resting = data.my_friend_abigail_resting
    inst._my_friend_abigail_next = GetTime() + (data.my_friend_abigail_next or 0)
    local ghost = inst.components.ghostlybond.ghost
    if ghost ~= nil and ghost:IsValid() then M.ConfigureGhost(inst, ghost) end
    RestoreSkin(inst, data.my_friend_abigail_skin, data.my_friend_abigail_skin_id,
        data.ghostlybond and data.ghostlybond.ghost)
end

function M.SaveBody(inst)
    if not M.IsOwner(inst) then return end
    if inst._my_friend_pending_abigail ~= nil then
        return deepcopy(inst._my_friend_pending_abigail)
    end
    local bond = inst.components.ghostlybond
    local ghost = bond.ghost
    local hp = ghost ~= nil and ghost:IsValid() and ghost.components.health or nil
    local data = bond:OnSave()
    local skin, skin_id = CurrentSkin(inst, ghost)
    -- Abigail spawns with level-one health before LinkToPlayer sets her level.
    -- Save the maximum too so the native load cannot clamp a level-three HP.
    if hp ~= nil and data.ghost ~= nil and data.ghost.data ~= nil
        and data.ghost.data.health ~= nil then
        data.ghost.data.health.maxhealth = hp.maxhealth
    end
    return {
        bond = data,
        health_percent = hp ~= nil and hp:GetPercent() or nil,
        defensive = ghost ~= nil and ghost.is_defensive,
        skin = skin, skin_id = skin_id,
        resting = inst._my_friend_abigail_resting,
        summon_delay = math.max(0, (inst._my_friend_abigail_next or 0) - GetTime()),
    }
end

function M.LoadBody(inst, data)
    if not M.IsOwner(inst) or data == nil or data.bond == nil then return end
    if type(POSTACTIVATEHANDSHAKE) == "table" and POSTACTIVATEHANDSHAKE.READY ~= nil
        and inst.userid ~= nil and not inst:HasTag("my_friend")
        and inst._PostActivateHandshakeState_Server ~= POSTACTIVATEHANDSHAKE.READY then
        inst._my_friend_pending_abigail = data
        if inst._my_friend_abigail_ready_fn == nil then
            inst._my_friend_abigail_ready_fn = function()
                local pending = inst._my_friend_pending_abigail
                inst._my_friend_pending_abigail = nil
                inst:RemoveEventCallback("ms_skilltreeinitialized", inst._my_friend_abigail_ready_fn)
                inst._my_friend_abigail_ready_fn = nil
                M.LoadBody(inst, pending)
            end
            inst:ListenForEvent("ms_skilltreeinitialized", inst._my_friend_abigail_ready_fn)
        end
        return
    end
    local bond = inst.components.ghostlybond
    M.RemoveSource(inst)
    -- OnLoad can restore an already summoned ghost without calling Summon.
    -- Drop the provisional ghost's flags before the bond sets the saved ones.
    bond.summoned, bond.notsummoned = false, false
    bond:OnLoad(deepcopy(data.bond))
    inst._my_friend_abigail_resting = data.resting
    inst._my_friend_abigail_next = GetTime() + (data.summon_delay or 0)
    local ghost = bond.ghost
    if ghost == nil or not ghost:IsValid() then
        bond:SpawnGhost()
        bond:SetBondLevel(data.bond.bondlevel or 1, data.bond.elapsedtime, true)
        ghost = bond.ghost
    end
    if inst._bondlevel ~= nil then inst._bondlevel:set(bond.bondlevel) end
    RestoreSkin(inst, data.skin, data.skin_id, data.bond.ghost)
    if data.health_percent ~= nil and ghost.components.health ~= nil then
        ghost.components.health:SetPercent(data.health_percent, true, "file_load")
    end
    if data.defensive == false then ghost:BecomeAggressive() end
    local skills = inst.components.skilltreeupdater
    if skills ~= nil and skills:IsActivated("wendy_sisturn_3") and ghost.updatehealingbuffs ~= nil then
        local registry = TheWorld.components.sisturnregistry
        if registry ~= nil and registry:IsBlossom() then ghost:AddTag("player_damagescale") end
        ghost:updatehealingbuffs()
    end
    if inst:HasTag("my_friend") then M.ConfigureGhost(inst, ghost) end
    M.Place(inst)
end

-- The Clean Sweeper only reskins a pet whose _playerlink is the caster. The
-- companion's Abigail is linked to the companion, so the vanilla check is
-- lifted for players the companion likes (same 50 affinity as its own outfit).
M.RESKIN_AFFINITY = 50

function M.CanPlayerReskin(inst, player)
    local affinity = inst ~= nil and inst.components ~= nil
        and inst.components.my_friend_affinity or nil
    return affinity ~= nil and require("my_friend_policy").IsLocalPlayer(player)
        and affinity:Get(player) >= M.RESKIN_AFFINITY
end

function M.IsCompanionGhost(ghost)
    local owner = ghost ~= nil and ghost._playerlink or nil
    return owner ~= nil and owner.IsValid ~= nil and owner:IsValid()
        and owner:HasTag("my_friend") and M.IsOwner(owner)
        and owner.components.ghostlybond.ghost == ghost and owner or nil
end

-- Wraps a reskin_tool callback: while it runs, the ghost pretends its owner
-- is the caster so the vanilla ownership test passes.
function M.WrapReskin(fn, spell)
    return function(tool_or_doer, a, b, c)
        -- spell fn is (tool, target, pos, caster); can_cast is (doer, target, pos, tool)
        local target = a
        local caster = spell and c or tool_or_doer
        local owner = M.IsCompanionGhost(target)
        if owner == nil or caster == nil or not M.CanPlayerReskin(owner, caster) then
            return fn(tool_or_doer, a, b, c)
        end
        local link = target._playerlink
        target._playerlink = caster
        local ok, result, reason = pcall(fn, tool_or_doer, a, b, c)
        target._playerlink = link
        if not ok then error(result, 0) end
        if spell then
            -- The native tool applies its choice in a zero-delay task and
            -- may abort if it loses its owner. Read the actual resulting skin.
            target:DoTaskInTime(2 * FRAMES, function(ghost)
                if not ghost:IsValid() or M.IsCompanionGhost(ghost) ~= owner then return end
                local name = SkinName(ghost.skinname)
                owner._my_friend_abigail_skin = name
                owner._my_friend_abigail_skin_id = name ~= nil and ghost.skin_id or nil
                if owner.components.pethealthbar ~= nil then owner.components.pethealthbar:SetPetSkin(name) end
            end)
        end
        return result, reason
    end
end

function M.ConfigureGhost(inst, ghost)
    ghost._my_friend_abigail_owner = inst._my_friend_id
    -- Abigail is a companion of Wendy. Keep her out of companion target
    -- scans and make vanilla combat treat her as a friendly companion too.
    if not ghost:HasTag("companion") then ghost:AddTag("companion") end
    if not ghost:HasTag("my_friend") then ghost:AddTag("my_friend") end
    ghost.reskin_tool_cannot_target_this = nil
    if ghost._my_friend_leash_owner ~= inst then
        ghost._my_friend_leash_owner = inst
        if inst.components.leader ~= nil then inst.components.leader:SetForceLeash() end
        local follower = ghost.components.follower
        if follower ~= nil then
            if follower:GetLeader() ~= inst then follower:SetLeader(inst) end
            follower:EnableLeashing()
            follower:StartLeashing()
        end
    end
end

function M.Update(inst)
    if not M.IsOwner(inst) then return end
    local bond = inst.components.ghostlybond
    local ghost = bond ~= nil and bond.ghost or nil
    if ghost == nil or not ghost:IsValid() or inst:HasTag("playerghost")
        or inst.components.health:IsDead() then return end
    local hp = ghost.components.health
    if hp == nil then return end
    M.ConfigureGhost(inst, ghost)
    -- Wendy's companion uses the same native Abigail behaviour switch as the
    -- real player. Manual commands temporarily override this automatic mode.
    Wendy.Update(inst)
    -- A companion is not an online player. Keep its summoned ghost simulating
    -- outside player range so the native Abigail brain can fly back normally.
    ghost.entity:SetCanSleep(not bond.summoned)
    if bond.summoned and not ghost:IsInLimbo()
        and ghost:GetDistanceSqToInst(inst) > 40^2 then
        if ghost.components.combat ~= nil then ghost.components.combat:SetTarget(nil) end
    end
    local calm = not require("my_friend_policy").IsBusy(inst)
        and not inst._my_friend_under_threat and inst.components.combat.target == nil
        and not require("my_friend_light_ai").IsDark(inst)
        and GetTime() >= (inst._my_friend_hurt_until or 0)
    if not calm then return end
    if bond.summoned and hp:GetPercent() < .2 then
        inst._my_friend_abigail_resting = true
        bond:Recall()
        return
    end
    if inst._my_friend_abigail_resting then
        if hp:GetPercent() <= .5 then return end
        inst._my_friend_abigail_resting = nil
    end
    local decision = inst._my_friend_decision
    if bond.notsummoned and (decision == nil or (decision.score or 0) <= 40)
        and GetTime() >= (inst._my_friend_abigail_next or 0) then
        inst._my_friend_abigail_next = GetTime() + 30
        -- linked_skinname is what a skinned Abigail's flower would carry.
        bond:Summon({skin_id = inst._my_friend_abigail_skin_id, linked_skinname = inst._my_friend_abigail_skin},
            inst:GetPosition())
    end
end

function M.CleanupDuplicates(inst)
    if not M.IsOwner(inst) then return end
    local bond = inst.components.ghostlybond
    if bond == nil or inst._my_friend_id == nil then return end
    for _, entity in pairs(Ents) do
        if entity.prefab == "abigail" and entity ~= bond.ghost and entity:IsValid()
            and entity._my_friend_abigail_owner == inst._my_friend_id
            and (entity._playerlink == nil or not entity._playerlink:IsValid()) then
            entity:Remove()
        end
    end
end

-- Capture first, then destroy only the source owner's bonded ghost. Native
-- OnRemoveEntity otherwise leaves a summoned ghost behind and may respawn it.
function M.RemoveSource(inst)
    if not M.IsOwner(inst) then return end
    local bond = inst.components.ghostlybond
    if bond == nil then return end
    if bond.spawnghosttask ~= nil then
        bond.spawnghosttask:Cancel()
        bond.spawnghosttask = nil
    end
    local ghost = bond.ghost
    if ghost ~= nil and ghost:IsValid() then
        inst:RemoveEventCallback("onremove", bond._ghost_onremove, ghost)
        inst:RemoveEventCallback("death", bond._ghost_death, ghost)
        bond.ghost = nil
        ghost:Remove()
    end
end

function M.Place(inst)
    if not M.IsOwner(inst) then return end
    local bond = inst.components.ghostlybond
    local ghost = bond ~= nil and bond.ghost or nil
    if ghost ~= nil and ghost:IsValid() and not bond.notsummoned then
        ghost.Transform:SetPosition(inst.Transform:GetWorldPosition())
    end
end

function M.Recall(inst, duration)
    if not M.IsOwner(inst) then return false end
    local bond = inst.components.ghostlybond
    if bond == nil then return false end
    if bond.summoned then bond:Recall() end
    inst._my_friend_abigail_next = GetTime() + (duration or 480)
    inst._my_friend_abigail_resting = nil
    return true
end

return M
