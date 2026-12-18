YacaPhone = {
    inCallWith = {},
    phoneSpeakerActive = false,
    phoneHearAroundWhisperTargets = {},
    phoneSpeakerWhisperTargets = {},
}

local function initPhoneModule()
    YacaPhone:registerEvents()
    YacaPhone:registerExports()
    YacaPhone:registerStateBagHandlers()
end

local function withoutOwnClientId(clientIds)
    local ownPlayer = YacaClient:getPlayerByID(YacaCache.serverId)
    local ownClientId = ownPlayer and ownPlayer.clientId

    local commTargets = {}
    for _, clientId in ipairs(clientIds) do
        if clientId ~= ownClientId then
            commTargets[#commTargets + 1] = { clientId = clientId }
        end
    end
    return commTargets
end

local function isMutedOnPhone()
    local ownPlayer = YacaClient:getPlayerByID(YacaCache.serverId)
    return ownPlayer and ownPlayer.mutedOnPhone or false
end

function YacaPhone:registerEvents()
    RegisterNetEvent("client:yaca:phone", function(targetIDs, state, filter)
        filter = filter or YacaFilterEnum.PHONE

        if type(targetIDs) ~= "table" then
            targetIDs = { targetIDs }
        end

        self:enablePhoneCall(targetIDs, state, filter)
    end)

    RegisterNetEvent("client:yaca:phoneHearAround", function(targetClientIds, state)
        if not targetClientIds or #targetClientIds == 0 then return end

        local commTargets = withoutOwnClientId(targetClientIds)
        if #commTargets == 0 then return end

        YacaClient:setPlayersCommType(
            commTargets, YacaFilterEnum.PHONE, state,
            nil, nil, nil, CommDeviceMode.TRANSCEIVER,
            GlobalState[YACA_STATE_GLOBAL_ERROR_LEVEL]
        )
    end)

    RegisterNetEvent("client:yaca:phoneHearAroundWhisper", function(callMemberClientIds, state)
        if not YacaClient.useWhisper or not callMemberClientIds or #callMemberClientIds == 0 then return end

        local commTargets = withoutOwnClientId(callMemberClientIds)
        if #commTargets == 0 then return end

        for _, commTarget in ipairs(commTargets) do
            self.phoneHearAroundWhisperTargets[commTarget.clientId] = state or nil
        end

        local ownMode = nil
        if state or next(self.phoneHearAroundWhisperTargets) == nil then
            ownMode = CommDeviceMode.SENDER
        end

        YacaClient:setPlayersCommType(commTargets, YacaFilterEnum.PHONE, state, nil, nil, ownMode, CommDeviceMode.RECEIVER)
    end)

    RegisterNetEvent("client:yaca:phoneSpeakerRelay", function(bystanderClientIds, holderClientId, state)
        local commTargets = withoutOwnClientId(bystanderClientIds or {})
        if #commTargets == 0 then return end

        YacaClient:setPlayersCommType(
            commTargets, YacaFilterEnum.PHONE_SPEAKER, state,
            nil, YacaClient.sharedConfig.maxPhoneSpeakerRange,
            CommDeviceMode.RECEIVER, CommDeviceMode.SENDER,
            nil, nil, state and holderClientId or nil
        )
    end)

    RegisterNetEvent("client:yaca:phoneMute", function(targetID, state, onCallStop)
        onCallStop = onCallStop or false

        local target = YacaClient:getPlayerByID(targetID)
        if not target then return end

        target.mutedOnPhone = state

        if onCallStop then return end

        if YacaClient.useWhisper and target.remoteID == YacaCache.serverId then
            YacaClient:setPlayersCommType({}, YacaFilterEnum.PHONE, not state, nil, nil, CommDeviceMode.TRANSCEIVER)

            if next(self.phoneSpeakerWhisperTargets) ~= nil then
                YacaClient:setPlayersCommType({}, YacaFilterEnum.PHONE_SPEAKER, not state, nil, nil, CommDeviceMode.SENDER)
            end
        elseif not YacaClient.useWhisper and self.inCallWith[targetID] then
            YacaClient:setPlayersCommType(
                target, YacaFilterEnum.PHONE, state,
                nil, nil, CommDeviceMode.TRANSCEIVER, CommDeviceMode.TRANSCEIVER
            )
        end
    end)

    RegisterNetEvent("client:yaca:playersToPhoneSpeakerEmitWhisper", function(playerIDs, state)
        if not YacaClient.useWhisper then return end

        if type(playerIDs) ~= "table" then
            playerIDs = { playerIDs }
        end

        local targets = {}
        for _, playerID in ipairs(playerIDs) do
            local player = YacaClient:getPlayerByID(playerID)
            if player then
                targets[#targets + 1] = player
            end
        end

        if #targets < 1 then return end

        for _, target in ipairs(targets) do
            self.phoneSpeakerWhisperTargets[target.clientId] = state or nil
        end

        YacaClient:setPlayersCommType(
            targets, YacaFilterEnum.PHONE_SPEAKER, state,
            nil, nil, self:ownPhoneSpeakerMode(state), CommDeviceMode.RECEIVER
        )
    end)
end

function YacaPhone:ownPhoneSpeakerMode(state)
    if isMutedOnPhone() then
        return nil
    end

    if state or next(self.phoneSpeakerWhisperTargets) == nil then
        return CommDeviceMode.SENDER
    end
    return nil
end

function YacaPhone:registerExports()
    exports("isInCall", function()
        return next(self.inCallWith) ~= nil
    end)
end

function YacaPhone:registerStateBagHandlers()
    AddStateBagChangeHandler(YACA_STATE_PHONE_SPEAKER, "", function(bagName, _, value, _)
        local playerId = GetPlayerFromStateBagName(bagName)
        if playerId == 0 then return end

        local playerSource = GetPlayerServerId(playerId)
        if playerSource == 0 then return end

        if playerSource == YacaCache.serverId then
            self.phoneSpeakerActive = value ~= nil
        end

        local memberIds = value
        if value ~= nil and type(value) ~= "table" then
            memberIds = { value }
        end

        self:removePhoneSpeakerFromEntity(playerSource, memberIds)

        if memberIds then
            YacaClient:setPlayerVariable(playerSource, "phoneCallMemberIds", memberIds)
        end
    end)
end

function YacaPhone:removePhoneSpeakerFromEntity(player, keepMemberIds)
    local entityData = YacaClient:getPlayerByID(player)
    if not entityData or not entityData.phoneCallMemberIds then return end

    local keep = {}
    for _, memberId in ipairs(keepMemberIds or {}) do keep[memberId] = true end

    local applied = YacaClient.currentlyPhoneSpeakerApplied
    local playersToSet = {}
    for _, phoneCallMemberId in ipairs(entityData.phoneCallMemberIds) do
        if not keep[phoneCallMemberId] and applied[phoneCallMemberId] == entityData.clientId then
            applied[phoneCallMemberId] = nil

            local phoneCallMember = YacaClient:getPlayerByID(phoneCallMemberId)
            if phoneCallMember then
                playersToSet[#playersToSet + 1] = phoneCallMember
            end
        end
    end

    if #playersToSet > 0 then
        YacaClient:setPlayersCommType(
            playersToSet, YacaFilterEnum.PHONE_SPEAKER, false,
            nil, nil, CommDeviceMode.RECEIVER, CommDeviceMode.SENDER
        )
    end

    entityData.phoneCallMemberIds = nil
end

function YacaPhone:handleDisconnect(targetID, clientId)
    self.inCallWith[targetID] = nil

    if type(clientId) == "number" then
        self.phoneSpeakerWhisperTargets[clientId] = nil
        self.phoneHearAroundWhisperTargets[clientId] = nil
    end
end

function YacaPhone:reestablishCalls(targetIDs)
    if not next(self.inCallWith) then return end

    if type(targetIDs) ~= "table" then
        targetIDs = { targetIDs }
    end

    if #targetIDs == 0 then return end

    local targetsToReestablish = {}
    for _, targetId in ipairs(targetIDs) do
        if self.inCallWith[targetId] then
            targetsToReestablish[#targetsToReestablish + 1] = targetId
        end
    end

    if #targetsToReestablish > 0 then
        self:enablePhoneCall(targetsToReestablish, true, YacaFilterEnum.PHONE)
    end
end

function YacaPhone:enablePhoneCall(targetIDs, state, filter)
    filter = filter or YacaFilterEnum.PHONE
    if not targetIDs or #targetIDs == 0 then return end

    local commTargets = {}
    for _, targetID in ipairs(targetIDs) do
        local target = YacaClient:getPlayerByID(targetID)
        if not target then
            if not state then self.inCallWith[targetID] = nil end
        else
            if state then
                self.inCallWith[targetID] = true
            else
                self.inCallWith[targetID] = nil
            end
            commTargets[#commTargets + 1] = target
        end
    end

    local ownMode = CommDeviceMode.TRANSCEIVER
    if (state and isMutedOnPhone()) or (not state and next(self.inCallWith) ~= nil) then
        ownMode = nil
    end

    YacaClient:setPlayersCommType(
        commTargets, filter, state,
        nil, nil, ownMode, CommDeviceMode.TRANSCEIVER,
        GlobalState[YACA_STATE_GLOBAL_ERROR_LEVEL]
    )
end

Citizen.CreateThread(function()
    while not YacaClient.sharedConfig do
        Citizen.Wait(100)
    end
    initPhoneModule()
end)
