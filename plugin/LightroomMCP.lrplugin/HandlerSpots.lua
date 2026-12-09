local LrApplication = import 'LrApplication'
local LrTasks = import 'LrTasks'

local PhotoLookup = require 'PhotoLookup'
local Log = require 'Log'

local SpotsHandler = {}

-- =====================================================================
-- Spot removal (the Develop module's spot heal/clone tool)
-- =====================================================================
--
-- Lightroom stores spot removal in the `RetouchInfo` develop setting. The
-- SDK returns it as a table that is a LIST of spot strings; each string is
-- the classic ACR flat format:
--
--   ( x, y ), ( type ), ( srcX, srcY ), ( radius ), ( f ), ( o ), ( flags )
--
-- where x/y/srcX/srcY are normalized coordinates (0..1), type is "heal" or
-- "clone", radius is normalized, and the trailing groups are preserved
-- verbatim when round-tripping. Because Adobe does not document this format,
-- this handler never rewrites existing entries (they are appended to
-- byte-identical) and verifies the write by reading the photo back.

local MAX_SPOTS_PER_REQUEST = 50

local function clamp01(v)
    if v == nil then return 0 end
    if v < 0 then return 0 end
    if v > 1 then return 1 end
    return v
end

SpotsHandler.clamp01 = clamp01

local function requirePhotoId(args)
    if args.photo_id == nil or args.photo_id == "" then
        error("photo_id is required")
    end
end

-- Extract every "( ... )" group from a flat spot string.
local function extractGroups(s)
    local groups = {}
    for group in s:gmatch("%b()") do
        table.insert(groups, group:sub(2, -2))
    end
    return groups
end

local function parseNumberList(group)
    local numbers = {}
    for token in group:gmatch("[-+]?%d+%.?%d*") do
        table.insert(numbers, tonumber(token))
    end
    return numbers
end

-- Parse one flat spot string into a descriptive table. Unknown/extra groups
-- are preserved raw so callers always see the original data.
function SpotsHandler.parseSpotString(s)
    if type(s) ~= "string" or s == "" then return nil end
    local groups = extractGroups(s)
    if #groups < 4 then return nil end

    local center = parseNumberList(groups[1])
    local kind = groups[2] and groups[2]:gsub("^%s+", ""):gsub("%s+$", "") or nil
    local source = parseNumberList(groups[3])
    local radius = tonumber(groups[4]:match("[-+]?%d+%.?%d*"))

    local rawTail = {}
    for i = 5, #groups do
        -- Trim so round-trips keep the canonical "( 1 ), ( 1 ), ( 0 )" spacing
        -- regardless of how much whitespace the source string carried.
        table.insert(rawTail, (groups[i]:gsub("^%s+", ""):gsub("%s+$", "")))
    end

    return {
        x = center[1],
        y = center[2],
        type = (kind == "clone") and "clone" or "heal",
        source_x = source[1],
        source_y = source[2],
        radius = radius,
        tail = rawTail,
        raw = s,
    }
end

-- Serialize one spot back into the flat format. The tail groups are kept
-- verbatim from the original entry when available.
local function buildSpotString(spot)
    local fmt = string.format
    local function num(v)
        return fmt("%.6f", v)
    end

    local x = clamp01(spot.x)
    local y = clamp01(spot.y)
    local radius = tonumber(spot.radius) or 0.05
    if radius < 0 then radius = 0.05 end
    if radius > 1 then radius = 1 end

    local kind = (spot.type == "clone") and "clone" or "heal"

    -- Source defaults to an offset left of the spot; Lightroom will usually
    -- recompute a better one automatically, but a deterministic fallback
    -- guarantees the heal never samples the spot itself.
    local srcX = tonumber(spot.source_x)
    local srcY = tonumber(spot.source_y)
    if srcX == nil or srcY == nil then
        srcX = x - (radius * 3)
        if srcX < 0 then srcX = x + (radius * 3) end
        if srcX > 1 then srcX = clamp01(x) end
        srcY = y
    end

    local tail
    if type(spot.tail) == "table" and #spot.tail >= 3 then
        tail = { spot.tail[1], spot.tail[2], spot.tail[3] }
    else
        tail = { "1", "1", "0" }
    end

    return "( " .. num(x) .. ", " .. num(y) .. " ), ( " .. kind .. " ), ( "
        .. num(srcX) .. ", " .. num(srcY) .. " ), ( " .. num(radius)
        .. " ), ( " .. tail[1] .. " ), ( " .. tail[2] .. " ), ( " .. tail[3] .. " )"
end

function SpotsHandler.clamp01(v)
    return clamp01(v)
end

-- Normalize whatever getDevelopSettings() returned into an array of strings.
-- Observed shapes: nil, {}, { "spot1" }, { "spot1", "spot2" }, or a single
-- string (defensive). Tables of tables (newer formats) are passed through
-- untouched so data is never corrupted by a guess.
local function retouchEntriesToTable(retouchInfo)
    if retouchInfo == nil then return {}, nil end
    if type(retouchInfo) == "string" then
        return { retouchInfo }, "string"
    end
    if type(retouchInfo) ~= "table" then
        return {}, nil
    end

    local strings = {}
    local others = {}
    for _, entry in ipairs(retouchInfo) do
        if type(entry) == "string" then
            table.insert(strings, entry)
        else
            table.insert(others, entry)
        end
    end
    return strings, (next(others) ~= nil) and others or nil
end

local function readRetouchInfo(photo)
    local settings = photo:getDevelopSettings()
    return retouchEntriesToTable(settings.RetouchInfo)
end

-- Modern Lightroom also stores removals (including Generative Remove) in
-- RetouchAreas: one table per area with its own Masks, Opacity, Method,
-- SpotType and a pile of pm_* bookkeeping. RetouchInfo alone reported zero
-- spots for a photo that visibly had one, so both are read and the combined
-- list is what the index-based tools address.
local function readRetouchAreas(photo)
    local settings = photo:getDevelopSettings()
    local areas = settings.RetouchAreas
    if type(areas) ~= "table" then return {} end
    local out = {}
    for index, area in ipairs(areas) do out[index] = area end
    return out
end

-- RetouchInfo entries first, then RetouchAreas: the order get_spots shows and
-- every index-based tool uses.
local function readAllSpots(photo)
    local entries = readRetouchInfo(photo)
    local areas = readRetouchAreas(photo)
    return entries, areas, #entries + #areas
end

-- A stable identity for one RetouchAreas entry: the digest Lightroom keeps
-- for the area's input. Two entries with the same digest are the same area.
local function areaKey(area)
    if type(area) ~= "table" then return tostring(area) end
    return tostring(area.pm_input_digest or area.pm_local_input_digest
        or area.pm_patch or area.IngestId or area.IngestInfo or tostring(area))
end

local function summarizeArea(area)
    if type(area) ~= "table" then return { raw = tostring(area), unparsed = true } end
    local masks = {}
    for _, mask in ipairs(area.Masks or {}) do
        masks[#masks + 1] = {
            what = mask.What,
            mask_id = mask.MaskID,
            dabs = type(mask.Dabs) == "table" and #mask.Dabs or 0,
            radius = mask.Radius,
        }
    end
    return {
        source = "retouch_areas",
        opacity = area.Opacity,
        method = area.Method,
        spot_type = area.SpotType,
        fill_method = area.fill_method,
        masks = masks,
        key = areaKey(area),
    }
end

local function applyRetouchInfo(photo, entries, historyName)
    photo:applyDevelopSettings({
        EnableRetouch = (#entries > 0),
        RetouchInfo = entries,
    }, historyName)
end

-- Lightroom can accept a RetouchInfo write, serve it back on an immediate
-- read, and discard it when it next recomputes the develop settings --
-- measured live on 16.0.1: add_spots reported 2 spots and a later read found
-- EnableRetouch=true with no entries at all. A throwaway thumbnail forces the
-- recompute, so the verification below judges the final state.
local RECOMPUTE_PIXELS = 80
local RECOMPUTE_TIMEOUT_S = 6.0
local RECOMPUTE_POLL_S = 0.2

local function forceRecompute(photo)
    local done = false
    local ok = pcall(function()
        photo:requestJpegThumbnail(RECOMPUTE_PIXELS, RECOMPUTE_PIXELS, function()
            done = true
        end)
    end)
    if not ok then return false end
    local waited = 0
    while not done and waited < RECOMPUTE_TIMEOUT_S do
        LrTasks.sleep(RECOMPUTE_POLL_S)
        waited = waited + RECOMPUTE_POLL_S
    end
    return done
end

local function resolveOnePhoto(catalog, photoId)
    local photo = nil
    catalog:withReadAccessDo(function()
        photo = PhotoLookup.resolveOne(catalog, photoId)
    end)
    if not photo then
        error("Photo not found: " .. tostring(photoId))
    end
    return photo
end

function SpotsHandler.getSpots(args)
    args = args or {}
    requirePhotoId(args)

    local catalog = LrApplication.activeCatalog()
    local photo = resolveOnePhoto(catalog, args.photo_id)

    local entries, others = readRetouchInfo(photo)
    local areas = readRetouchAreas(photo)
    local spots = {}
    for _, entry in ipairs(entries) do
        local parsed = SpotsHandler.parseSpotString(entry)
        if parsed then
            table.insert(spots, parsed)
        else
            -- Not the classic flat format; surface it raw instead of hiding it.
            table.insert(spots, { raw = entry, unparsed = true })
        end
    end
    for _, area in ipairs(areas) do
        table.insert(spots, summarizeArea(area))
    end
    for index, spot in ipairs(spots) do spot.index = index end

    Log.info(string.format("get_spots: %d spots (%d classic, %d areas) on photo %s",
        #spots, #entries, #areas, tostring(args.photo_id)))

    return {
        success = true,
        photo_id = photo.localIdentifier,
        count = #spots,
        spots = spots,
        retouch_info_count = #entries,
        retouch_areas_count = #areas,
        additional_raw_entries = others,
    }
end

function SpotsHandler.addSpots(args)
    args = args or {}
    requirePhotoId(args)

    local newSpots = args.spots
    if type(newSpots) ~= "table" or #newSpots == 0 then
        error("spots is required (array of {x, y, radius, type, source_x?, source_y?})")
    end
    if #newSpots > MAX_SPOTS_PER_REQUEST then
        error("spots must contain at most " .. MAX_SPOTS_PER_REQUEST .. " entries")
    end

    for i, spot in ipairs(newSpots) do
        if type(spot) ~= "table" or spot.x == nil or spot.y == nil then
            error("spots[" .. i .. "] must include numeric x and y (normalized 0..1)")
        end
        if spot.type ~= nil and spot.type ~= "heal" and spot.type ~= "clone" then
            error("spots[" .. i .. "].type must be 'heal' or 'clone'")
        end
    end

    local catalog = LrApplication.activeCatalog()
    local photo = resolveOnePhoto(catalog, args.photo_id)

    -- Existing entries are preserved byte-identical.
    local entries = readRetouchInfo(photo)
    local beforeCount = #entries

    for _, spot in ipairs(newSpots) do
        table.insert(entries, buildSpotString(spot))
    end

    local appliedSettings
    catalog:withWriteAccessDo("Add Spot Removal", function()
        applyRetouchInfo(photo, entries, "MCP Add Spots")
        appliedSettings = true
    end)

    -- Verify by reading back AFTER a recompute: if this Lightroom version
    -- refuses RetouchInfo writes, say so instead of reporting success.
    forceRecompute(photo)
    local afterEntries, _ = readRetouchInfo(photo)
    local verified = #afterEntries
    local took = verified > beforeCount

    Log.info(string.format("add_spots: %d before, %d after on photo %s",
        beforeCount, verified, tostring(args.photo_id)))

    if not took then
        return {
            success = false,
            photo_id = photo.localIdentifier,
            before_count = beforeCount,
            after_count = verified,
            applied = false,
            message = "Lightroom did not accept the RetouchInfo write on this version. "
                .. "Draw one spot manually on the photo, then retry: existing entries are "
                .. "used as a template and round-trip safely.",
        }
    end

    return {
        success = true,
        applied = true,
        photo_id = photo.localIdentifier,
        before_count = beforeCount,
        after_count = verified,
        added = #newSpots,
        message = string.format("Added %d spot(s); photo now has %d.", #newSpots, verified),
    }
end

function SpotsHandler.clearSpots(args)
    args = args or {}
    requirePhotoId(args)

    local catalog = LrApplication.activeCatalog()
    local photo = resolveOnePhoto(catalog, args.photo_id)

    local entries, _ = readRetouchInfo(photo)
    local areas = readRetouchAreas(photo)
    local beforeCount = #entries + #areas

    -- Both stores: RetouchInfo holds the classic spots, RetouchAreas the
    -- modern ones (Generative Remove included). Clearing only the first left
    -- the rest behind while reporting success.
    catalog:withWriteAccessDo("Clear Spot Removal", function()
        applyRetouchInfo(photo, {}, "MCP Clear Spots")
        if #areas > 0 then
            photo:applyDevelopSettings({ RetouchAreas = {} }, "MCP Clear Spot Areas")
        end
    end)

    forceRecompute(photo)
    local afterEntries, _ = readRetouchInfo(photo)
    local afterAreas = readRetouchAreas(photo)
    local afterCount = #afterEntries + #afterAreas
    local cleared = afterCount == 0

    Log.info(string.format("clear_spots: %d before, %d after on photo %s",
        beforeCount, afterCount, tostring(args.photo_id)))

    return {
        success = cleared,
        photo_id = photo.localIdentifier,
        before_count = beforeCount,
        after_count = afterCount,
        message = cleared
            and string.format("Removed all %d spot(s).", beforeCount)
            or string.format("Clear was not verified (%d spots still present); this Lightroom version may require removing them from the Develop panel.", afterCount),
    }
end

-- =====================================================================
-- update_spot / delete_spot -- edit the retouch entries by 1-based index
-- =====================================================================
--
-- The index is the position get_spots lists (the raw RetouchInfo array
-- order). Geometry fields can be rewritten; the opaque tail groups are
-- preserved verbatim, which is why opacity is NOT a supported parameter
-- here -- Lightroom's flat spot string does not label those groups, and
-- guessing which number is opacity could corrupt a spot.

local UPDATABLE_SPOT_FIELDS = {
    x = true, y = true, radius = true, type = true, source_x = true, source_y = true,
}

local function requireSpotIndex(value)
    if type(value) ~= "number" or value ~= math.floor(value) or value < 1 then
        error("index must be a 1-based integer (from get_spots)")
    end
    return value
end

local function sameSpotValue(a, b)
    if type(a) == "number" and type(b) == "number" then
        return math.abs(a - b) <= 1e-4
    end
    return a == b
end

function SpotsHandler.updateSpot(args)
    args = args or {}
    requirePhotoId(args)
    local index = requireSpotIndex(args.index)

    local params = args.params
    if type(params) ~= "table" then
        error("params is required (e.g. { x = 0.5, radius = 0.1 })")
    end
    if next(params) == nil then error("params must set at least one field") end

    local catalog = LrApplication.activeCatalog()
    local photo = resolveOnePhoto(catalog, args.photo_id)

    local entries = readRetouchInfo(photo)
    local areas = readRetouchAreas(photo)
    local total = #entries + #areas
    if index > total then
        error(string.format("index out of range: the photo has %d spot(s)", total))
    end

    -- A RetouchAreas entry (Generative Remove and friends) is an opaque table
    -- whose internal digests Lightroom validates: only the plain Opacity field
    -- can be rewritten safely, and the whole entry is sent back unchanged
    -- apart from it.
    if index > #entries then
        local areaIndex = index - #entries
        for key in pairs(args.params) do
            if key ~= "opacity" then error("a Generative Remove area only accepts params.opacity") end
        end
        local opacity = args.params.opacity
        if type(opacity) ~= "number" or opacity < 0 or opacity > 1 then
            error("params.opacity must be a number between 0 and 1")
        end

        areas[areaIndex].Opacity = opacity
        catalog:withWriteAccessDo("Update Spot Opacity", function()
            photo:applyDevelopSettings({ RetouchAreas = areas }, "MCP Update Spot Opacity")
        end)
        forceRecompute(photo)
        local afterAreas = readRetouchAreas(photo)
        local afterArea = afterAreas[areaIndex]
        local kept = afterArea ~= nil and afterArea.Opacity == opacity
        Log.info(string.format("updateSpot(%d) area opacity=%.3f kept=%s", index, opacity, tostring(kept)))
        return {
            success = kept,
            photo_id = photo.localIdentifier,
            index = index,
            source = "retouch_areas",
            changed = { "opacity" },
            spot = summarizeArea(afterArea),
            warning = kept and nil
                or "Lightroom did not keep the opacity change; the area is unchanged.",
        }
    end

    -- Classic spot: only the geometry fields, whose opaque tail is kept.
    local names = {}
    for key in pairs(params) do
        if not UPDATABLE_SPOT_FIELDS[key] then
            error("params." .. tostring(key) .. " is not supported (allowed: "
                .. "x, y, radius, type, source_x, source_y)")
        end
        names[#names + 1] = key
    end
    if params.type ~= nil and params.type ~= "heal" and params.type ~= "clone" then
        error("params.type must be 'heal' or 'clone'")
    end

    local parsed = SpotsHandler.parseSpotString(entries[index])
    if not parsed then
        error("spot " .. index .. " is not in the classic flat format; it cannot be edited by index")
    end
    for key, value in pairs(params) do parsed[key] = value end
    entries[index] = buildSpotString(parsed)

    catalog:withWriteAccessDo("Update Spot", function()
        applyRetouchInfo(photo, entries, "MCP Update Spot")
    end)

    forceRecompute(photo)
    local after = readRetouchInfo(photo)
    local afterParsed = SpotsHandler.parseSpotString(after[index])
    local mismatched = {}
    if afterParsed then
        for key in pairs(params) do
            if not sameSpotValue(afterParsed[key], parsed[key]) then mismatched[#mismatched + 1] = key end
        end
    else
        mismatched = names
    end

    Log.info(string.format("updateSpot(%d): %d field(s), %d mismatched",
        index, #names, #mismatched))
    local result = {
        success = #mismatched == 0,
        photo_id = photo.localIdentifier,
        index = index,
        changed = names,
        spot = afterParsed,
    }
    if #mismatched > 0 then
        result.not_applied = mismatched
        result.warning = "Lightroom did not keep: " .. table.concat(mismatched, ", ")
    end
    return result
end

function SpotsHandler.deleteSpot(args)
    args = args or {}
    requirePhotoId(args)
    local index = requireSpotIndex(args.index)
    if args.confirm ~= true then
        error("deleting a spot needs confirm=true")
    end

    local catalog = LrApplication.activeCatalog()
    local photo = resolveOnePhoto(catalog, args.photo_id)

    local entries = readRetouchInfo(photo)
    local areas = readRetouchAreas(photo)
    local beforeCount = #entries + #areas
    if index > beforeCount then
        error(string.format("index out of range: the photo has %d spot(s)", beforeCount))
    end

    -- A RetouchAreas entry (Generative Remove): drop it from the array and
    -- send the rest back. The remaining entries are compared by their stable
    -- key after the write, so a silently reshuffled or corrupted list fails
    -- instead of reporting success.
    if index > #entries then
        local areaIndex = index - #entries
        local expected = {}
        local remaining = {}
        for i, area in ipairs(areas) do
            if i ~= areaIndex then
                remaining[#remaining + 1] = area
                expected[#expected + 1] = areaKey(area)
            end
        end
        catalog:withWriteAccessDo("Delete Spot Area", function()
            photo:applyDevelopSettings({ RetouchAreas = remaining }, "MCP Delete Spot Area")
        end)
        forceRecompute(photo)
        local afterAreas = readRetouchAreas(photo)
        local actual = {}
        for _, area in ipairs(afterAreas) do actual[#actual + 1] = areaKey(area) end
        local kept = #afterAreas == #remaining
        if kept then
            for i, key in ipairs(expected) do
                if actual[i] ~= key then kept = false end
            end
        end
        Log.info(string.format("deleteSpot(%d) area: %d -> %d kept=%s",
            index, #areas, #afterAreas, tostring(kept)))
        return {
            success = kept,
            photo_id = photo.localIdentifier,
            deleted_index = index,
            source = "retouch_areas",
            remaining = #entries + #afterAreas,
            message = kept
                and string.format("Deleted the Generative Remove area; %d spot(s) remain (later indices shifted).",
                    #entries + #afterAreas)
                or "Lightroom did not delete the area; the photo still has all of them.",
        }
    end

    table.remove(entries, index)

    catalog:withWriteAccessDo("Delete Spot", function()
        applyRetouchInfo(photo, entries, "MCP Delete Spot")
    end)

    forceRecompute(photo)
    local after = readRetouchInfo(photo)
    local deleted = #after == beforeCount - 1

    Log.info(string.format("deleteSpot(%d): %d -> %d", index, beforeCount, #after))
    local spots = {}
    for _, entry in ipairs(after) do
        spots[#spots + 1] = SpotsHandler.parseSpotString(entry) or { raw = entry, unparsed = true }
    end
    return {
        success = deleted,
        photo_id = photo.localIdentifier,
        deleted_index = index,
        remaining = #after,
        spots = spots,
        message = deleted
            and string.format("Deleted spot %d; %d remain (later indices shifted).", index, #after)
            or "Lightroom did not delete the spot; the photo still has all of them.",
    }
end

return SpotsHandler
