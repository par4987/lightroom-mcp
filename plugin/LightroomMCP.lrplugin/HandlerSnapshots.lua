local LrApplication = import 'LrApplication'
local LrApplicationView = import 'LrApplicationView'
local LrTasks = import 'LrTasks'

local PhotoLookup = require 'PhotoLookup'
local Log = require 'Log'

-- The full snapshot cycle around create_snapshot: list what a photo has,
-- apply one back, delete one. A snapshot is Lightroom's own named copy of the
-- develop settings -- the cheapest "checkpoint" before a risky edit.
--
-- Identity detail the SDK hides: getDevelopSnapshots() entries expose
-- `snapshotID` (the id users see) and `id_global`, and deleteDevelopSnapshot()
-- takes the GLOBAL one. When a build does not expose id_global we say so
-- instead of guessing a delete.

local Handler = {}

local function nonempty(value, name)
    if type(value) ~= 'string' or not value:find('%S') then
        error(name .. ' must be a non-empty string')
    end
    return value
end

local function resolve(args)
    args = args or {}
    local id = args.photo_id
    if type(id) == 'number' then id = tostring(id) end
    nonempty(id, 'photo_id')
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.resolveOne(catalog, id)
    if not photo then error('Photo not found: ' .. id) end
    return catalog, photo
end

local function snapshots(photo)
    local result = {}
    for _, snapshot in ipairs(photo:getDevelopSnapshots() or {}) do
        result[#result + 1] = {
            id = tostring(snapshot.snapshotID),
            name = snapshot.name,
        }
    end
    return result
end

local function find(photo, id)
    for _, snapshot in ipairs(photo:getDevelopSnapshots() or {}) do
        if tostring(snapshot.snapshotID) == tostring(id) then return snapshot end
    end
    error('Snapshot not found on this photo: ' .. tostring(id))
end

function Handler.list(args)
    local _, photo = resolve(args)
    local listed = snapshots(photo)
    Log.info(string.format("listDevelopSnapshots: %d snapshot(s)", #listed))
    return { success = true, photo_id = args.photo_id, snapshots = listed, count = #listed }
end

function Handler.apply(args)
    nonempty(args.snapshot_id, 'snapshot_id')
    local catalog, photo = resolve(args)
    find(photo, args.snapshot_id)

    local before = photo:getDevelopSettings() or {}
    catalog:withWriteAccessDo('Apply Develop Snapshot', function()
        local snapshot = find(photo, args.snapshot_id)
        photo:applyDevelopSnapshot(snapshot.snapshotID)
    end)
    local after = photo:getDevelopSettings() or {}

    local changed = 0
    for key, value in pairs(after) do
        if before[key] ~= value then changed = changed + 1 end
    end
    for key in pairs(before) do
        if after[key] == nil then changed = changed + 1 end
    end

    Log.info(string.format("applyDevelopSnapshot: %d setting(s) changed", changed))
    return {
        success = true,
        photo_id = args.photo_id,
        snapshot_id = args.snapshot_id,
        settings_changed = changed,
    }
end

local DELETE_POLL_SECONDS = 0.2

local function stillThere(photo, id)
    for _, snapshot in ipairs(photo:getDevelopSnapshots() or {}) do
        if tostring(snapshot.snapshotID) == tostring(id) then return true end
    end
    return false
end

-- The SDK only says deleteDevelopSnapshot(id); community reports say the
-- GLOBAL id while the visible id is snapshotID. Measured on LrC 16.0.1: the
-- call returns without error but the snapshot stays, so neither id can be
-- trusted blind -- try both, waiting briefly after each, and only claim
-- success once the list no longer has it.
local function waitGone(photo, id, timeoutSeconds)
    local waited = 0
    while waited < timeoutSeconds do
        if not stillThere(photo, id) then return true end
        LrTasks.sleep(DELETE_POLL_SECONDS)
        waited = waited + DELETE_POLL_SECONDS
    end
    return not stillThere(photo, id)
end

local SELECT_TIMEOUT_SECONDS = 10

-- Measured on LrC 16.0.1: deleteDevelopSnapshot(id) returns without error and
-- the snapshot stays listed unless the photo is the active one in Develop.
-- The upstream activates the photo for the same reason. Selection yields, so
-- it must stay outside any catalog access gate.
local function activateInDevelop(catalog, photo)
    LrApplicationView.switchToModule('develop')
    local waited = 0
    while waited < SELECT_TIMEOUT_SECONDS do
        catalog:setSelectedPhotos(photo, { photo })
        if catalog:getTargetPhoto() == photo then
            LrTasks.sleep(0.5) -- let Develop settle before the snapshot call
            return true
        end
        LrTasks.sleep(DELETE_POLL_SECONDS)
        waited = waited + DELETE_POLL_SECONDS
    end
    return false
end

function Handler.delete(args)
    nonempty(args.snapshot_id, 'snapshot_id')
    local catalog, photo = resolve(args)
    local snapshot = find(photo, args.snapshot_id)

    local candidates = {}
    if snapshot.id_global ~= nil then candidates[#candidates + 1] = snapshot.id_global end
    if snapshot.snapshotID ~= nil
        and tostring(snapshot.snapshotID) ~= tostring(snapshot.id_global) then
        candidates[#candidates + 1] = snapshot.snapshotID
    end
    if #candidates == 0 then
        error('This Lightroom build exposes no id this tool can delete the snapshot with')
    end

    -- Put the view back afterwards whether the delete worked or not.
    local previousModule = LrApplicationView.getCurrentModuleName()
    local previousActive = catalog:getTargetPhoto()
    local previousSelection = catalog:getTargetPhotos() or {}

    local ok, result = LrTasks.pcall(function()
        if not activateInDevelop(catalog, photo) then
            error('Lightroom did not select the photo in Develop')
        end
        for _, id in ipairs(candidates) do
            catalog:withWriteAccessDo('Delete Develop Snapshot', function()
                photo:deleteDevelopSnapshot(id)
            end)
            if waitGone(photo, args.snapshot_id, 5) then
                return {
                    success = true,
                    photo_id = args.photo_id,
                    snapshot_id = args.snapshot_id,
                    deleted_with = tostring(id),
                }
            end
        end
        error('Lightroom did not delete snapshot: ' .. tostring(args.snapshot_id)
            .. ' (tried ' .. tostring(#candidates) .. ' id form(s); it is still listed)')
    end)

    LrTasks.pcall(function()
        if previousModule ~= nil then LrApplicationView.switchToModule(previousModule) end
        if previousActive ~= nil then
            catalog:setSelectedPhotos(previousActive, previousSelection)
        end
    end)

    if not ok then error(result, 0) end
    Log.info("Deleted develop snapshot " .. tostring(args.snapshot_id))
    return result
end

return Handler
