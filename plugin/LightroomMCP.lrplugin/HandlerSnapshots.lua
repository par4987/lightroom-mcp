local LrApplication = import 'LrApplication'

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

function Handler.delete(args)
    nonempty(args.snapshot_id, 'snapshot_id')
    local catalog, photo = resolve(args)
    local snapshot = find(photo, args.snapshot_id)
    if snapshot.id_global == nil then
        error('This Lightroom build does not expose the global snapshot id, so the '
            .. 'snapshot cannot be deleted through the SDK')
    end

    catalog:withWriteAccessDo('Delete Develop Snapshot', function()
        photo:deleteDevelopSnapshot(snapshot.id_global)
    end)

    for _, remaining in ipairs(snapshots(photo)) do
        if remaining.id == tostring(args.snapshot_id) then
            error('Lightroom did not delete snapshot: ' .. tostring(args.snapshot_id))
        end
    end

    Log.info("Deleted develop snapshot " .. tostring(args.snapshot_id))
    return { success = true, photo_id = args.photo_id, snapshot_id = args.snapshot_id }
end

return Handler
