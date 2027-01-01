local Traveller = Class(function(self, inst)
    self.inst = inst
end)

function Traveller:Capture()
    local friend = TheWorld._my_friend
    if self.record ~= nil or friend == nil or not friend:IsValid()
        or friend.components.follower:GetLeader() ~= self.inst then return end
    local owner = require("my_friend_possess").SessionOwner(friend)
    if owner ~= nil and owner ~= self.inst.userid then
        require("my_friend_migration").HoldCompanion(self.inst)
        return
    end
    require("my_friend_commands").Clear(friend)
    local root = friend.brain ~= nil and friend.brain.bt ~= nil and friend.brain.bt.root or nil
    if root ~= nil and root.CancelActive ~= nil then root:CancelActive() end
    if friend.sg ~= nil and friend.sg.statemem.feed ~= nil then friend.sg:GoToState("idle") end
    friend.components.locomotor:Clear()
    friend.components.inventory:CloseAllChestContainers()
    local record = friend:GetSaveRecord()
    if record == nil then return end
    -- The bell's save record already contains the bound beefalo. The source
    -- entity must be removed before the companion leaves this shard, or the
    -- non-persistent beefalo remains in the old world while the destination
    -- shard reconstructs another copy from the bell.
    local inventory = friend.components.inventory
    local removed = {}
    for _, item in ipairs(inventory ~= nil and inventory:ReferenceAllItems() or {}) do
        if item ~= nil and item:IsValid() and item:HasTag("bell")
            and item.GetBeefalo ~= nil then
            local ok, beefalo = pcall(item.GetBeefalo, item)
            if ok and beefalo ~= nil and beefalo:IsValid() and not removed[beefalo] then
                removed[beefalo] = true
                beefalo.persists = false
                local leader = item.components ~= nil and item.components.leader or nil
                local onremove = leader ~= nil and leader.onremovefollower or nil
                if leader ~= nil then leader.onremovefollower = nil end
                beefalo:Remove()
                if leader ~= nil then leader.onremovefollower = onremove end
            end
        end
    end
    self.record = record
    self.userid = self.inst.userid
    self.possession = require("my_friend_possess").CaptureMigration(self.inst, friend)
    require("my_friend_shard_home").MarkDeparture()
    -- The record travels in the player's normal migration session. Remove
    -- the source entity only after the complete carried inventory is captured.
    TheWorld._my_friend_saved = true
    TheWorld._my_friend = nil
    require("my_friend_abigail").RemoveSource(friend)
    friend:Remove()
end

function Traveller:OnSave()
    if self.record ~= nil or self.exchange_route ~= nil or self.return_receipt ~= nil then
        return require("my_friend_save").Snapshot({
            record = self.record, userid = self.userid, possession = self.possession,
            exchange_route = self.exchange_route, return_receipt = self.return_receipt,
        }, "my_friend_traveller")
    end
end

function Traveller:Restore()
    if self.record == nil or self.inst:HasTag("my_friend") then return end
    local existing = TheWorld._my_friend
    if existing ~= nil and existing:IsValid() then
        if self.possession ~= nil and not require("my_friend_possess").RestoreMigration(
            self.inst, self.possession, existing) then return end
        -- The live companion is the truth. Keeping the record around used to
        -- spawn a stale duplicate later, whenever the live one was away.
        print("[MyFriends] Dropping a travelling record: a companion is already here")
        self.record, self.userid, self.possession = nil, nil, nil
        return
    end
    local migration = require("my_friend_migration")
    if migration.ConfigureFriend == nil then return end
    migration.SelectWorldMemory(self.record.data)
    local friend = SpawnSaveRecord(self.record)
    if friend == nil then return end
    migration.ConfigureFriend(friend)
    if self.possession ~= nil then
        if not require("my_friend_possess").RestoreMigration(self.inst, self.possession, friend) then
            if friend.components.inventory ~= nil then friend.components.inventory:DestroyContents() end
            friend:Remove()
            return
        end
        self.possession = nil
    end
    self.record = nil
    TheWorld._my_friend_saved = true
    if self.inst.migrationpets ~= nil then
        self.inst.migrationpets[#self.inst.migrationpets + 1] = friend
    end
    self.inst:DoTaskInTime(0, function(player)
        if not friend:IsValid() or not player:IsValid() then return end
        local point = player:GetPosition()
        local offset = FindWalkableOffset(point, math.random() * 2 * math.pi, 2, 8, true, false)
        point = offset ~= nil and point + offset or point
        friend.Physics:Teleport(point:Get())
        require("my_friend_abigail").Place(friend)
        friend.components.my_friend_affinity.staying = false
        friend.components.my_friend_affinity:RequestFollow(player)
        friend._my_friend_follow_requested_until = GetTime() + 30
        friend._my_friend_replan_requested = true
    end)
end

function Traveller:OnLoad(data)
    if data ~= nil then
        self.exchange_route = data.exchange_route
        self.return_receipt = data.return_receipt
    end
    if data == nil or type(data.record) ~= "table"
        or not require("my_friend_characters").IsCharacter(data.record.prefab)
        or data.record.data == nil or data.record.data.my_friend_companion ~= true then return end
    self.record, self.userid, self.possession = data.record, data.userid, data.possession
    -- Snapshot sessions replayed during world load are removed again right
    -- away; the real join runs OnLoad a second time and restores then.
    if TheWorld._my_friend_loading then return end
    self:Restore()
    if self.record ~= nil then self.inst:DoTaskInTime(1, function() self:Restore() end) end
end

return Traveller
