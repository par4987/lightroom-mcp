local LrApplication = import 'LrApplication'
local LrUUID = import 'LrUUID'
local LrTasks = import 'LrTasks'

local GuardedMaskWrite = require 'GuardedMaskWrite'

-- Lightroom can accept a MaskGroupBasedCorrections write, serve it back on an
-- immediate read, and discard it later. Verifying right after the write
-- therefore reports success for edits that never survive.
--
-- Sleeping before the second read does NOT fix this, which was measured: with a
-- one-second settle the handler still reported success for a write that was
-- gone afterwards. The discard is not on a timer -- Lightroom drops the
-- correction when it next RECOMPUTES the develop settings, which happens on a
-- render and can be much later. So the verification forces a recompute by
-- asking for a tiny thumbnail, and only then reads back.
local RECOMPUTE_PIXELS = 80
local RECOMPUTE_TIMEOUT_S = 6.0
local RECOMPUTE_POLL_S = 0.2

-- Renders a throwaway thumbnail purely for its side effect: it makes Lightroom
-- re-evaluate the settings, which is when a rejected correction disappears.
-- Yields, so it must stay OUTSIDE any catalog access gate.
local function forceRecompute(photo)
    local done = false
    local ok = pcall(function()
        photo:requestJpegThumbnail(RECOMPUTE_PIXELS, RECOMPUTE_PIXELS, function()
            done = true
        end)
    end)
    if not ok then
        return false
    end
    local waited = 0
    while not done and waited < RECOMPUTE_TIMEOUT_S do
        LrTasks.sleep(RECOMPUTE_POLL_S)
        waited = waited + RECOMPUTE_POLL_S
    end
    return done
end

local PhotoLookup = require 'PhotoLookup'
local MaskSummary = require 'MaskSummary'
local Log = require 'Log'

local LocalAdjustmentsHandler = {}

-- =====================================================================
-- Local adjustments (linear and radial gradient masks)
-- =====================================================================
--
-- Lightroom Classic 11+ stores local adjustments in the MaskGroupBasedCorrections
-- develop setting (a table). Adobe does not document the table's internal
-- shape, but it mirrors the public XMP schema:
--
--   {
--     What = "Correction",
--     CorrectionAmount = 1.0,
--     CorrectionActive = true,
--     LocalExposure2012 = <EV>,           -- fractions -1..1 except exposure
--     LocalContrast2012 = <-1..1>,
--     ... further Local* sliders ...
--     CorrectionMasks = {
--       { What = "Mask/Gradient",
--         MaskValue = 1.0,
--         ZeroX = .., ZeroY = .., FullX = .., FullY = .. },     -- linear
--       -- or, for radial:
--       { What = "Mask/CircularGradient",
--         MaskValue = 1.0, Top = .., Left = .., Bottom = .., Right = ..,
--         Angle = 0, Feather = 50, Flipped = false,
--         CenterValue = 1, PerimeterValue = 0 },
--     },
--     CorrectionRangeMask = { ... default range mask ... },
--   }
--
-- To stay robust across Lightroom versions this handler:
--   * never rewrites existing corrections (the new one is appended);
--   * when the photo already has corrections, clones the structure of one as
--     a template so unknown per-version fields survive the round-trip;
--   * verifies the write by reading the corrections back and reports
--     honestly when a version refuses it.

local function clamp01(v)
    if v == nil then return 0 end
    if v < 0 then return 0 end
    if v > 1 then return 1 end
    return v
end

local function clampRange(v, min, max)
    if v == nil then return 0 end
    if v < min then return min end
    if v > max then return max end
    return v
end

-- UI units (-100..100) to the XMP fraction (-1..1) the corrections use.
local function sliderToFraction(v)
    return clampRange(v, -100, 100) / 100
end

local function deepCopy(v)
    if type(v) ~= "table" then return v end
    local copy = {}
    for k, val in pairs(v) do
        copy[k] = deepCopy(val)
    end
    return copy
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

-- MaskGroupBasedCorrections as a table; tolerates nil, string and weird shapes.
local function readCorrections(photo)
    local settings = photo:getDevelopSettings()
    local value = settings.MaskGroupBasedCorrections
    if type(value) == "table" then return value end
    return {}
end

-- Pick a correction to clone the structure from: prefer one whose masks array
-- holds a mask of the wanted type so geometry keys stay consistent.
-- Returns BOTH the correction and the matching mask entry. The mask half is the
-- half that matters: the per-version fields Lightroom requires live on the mask
-- (Version, MaskBlendMode, Midpoint, Roundness), not on the correction wrapper.
-- Cloning only the wrapper and building a fresh mask -- which is what this
-- handler used to do -- makes Lightroom accept the correction and silently drop
-- the mask, leaving CorrectionMasks empty. Measured on LrC 15.4: the photo then
-- carries an adjustment with no geometry, and stops rendering previews.
local function findTemplate(corrections, maskWhat)
    for _, correction in ipairs(corrections) do
        if type(correction) == "table" and type(correction.CorrectionMasks) == "table" then
            for _, mask in ipairs(correction.CorrectionMasks) do
                if type(mask) == "table" and mask.What == maskWhat then
                    return correction, mask
                end
            end
        end
    end
    return nil, nil
end

-- Every mask entry Lightroom writes carries these. They are OBSERVED on a
-- radial mask drawn by hand in LrC 15.4; the linear case is assumed to match
-- and is not verified, which is one more reason to prefer a real template.
local MASK_DEFAULTS = {
    MaskActive = true,
    MaskInverted = false,
    MaskBlendMode = 0,
    Midpoint = 50,
    Roundness = 0,
    Version = 2,
}

-- Lightroom does NOT name a mask that arrives without one: it shows up blank in
-- the Masks panel, which is how an earlier fix here traded duplicate names
-- ("Máscara 1" twice, from cloning a template verbatim) for no names at all.
-- So every mask gets one, and the caller can supply a meaningful one.
local function defaultName(maskType, index)
    local label
    if maskType == "linear" then label = "Linear gradient"
    elseif maskType == "radial" then label = "Radial gradient"
    else label = "Brush" end
    return label .. " " .. tostring(index)
end

local MAX_BRUSH_DABS = 2000

-- Brush dabs are strings "d x y" with normalized coordinates, as Lightroom
-- 16.x stores them inside Mask/Paint. Shared by add_local_adjustment
-- (mask_type brush) and add_brush_strokes.
local function validateBrushDabs(dabs)
    if type(dabs) ~= "table" or #dabs == 0 or #dabs > MAX_BRUSH_DABS then
        error("dabs must contain between 1 and " .. MAX_BRUSH_DABS .. " points")
    end
    local formatted = {}
    for i, point in ipairs(dabs) do
        if type(point) ~= "table"
            or type(point.x) ~= "number" or type(point.y) ~= "number"
            or point.x ~= point.x or point.y ~= point.y
            or point.x < 0 or point.x > 1 or point.y < 0 or point.y > 1 then
            error("dabs[" .. i .. "] must be { x, y } with both numbers between 0 and 1")
        end
        formatted[#formatted + 1] = string.format("d %.6f %.6f", point.x, point.y)
    end
    return formatted
end

local function requireBrushRadius(value)
    if value == nil then return nil end
    if type(value) ~= "number" or value <= 0 or value > 1 then
        error("radius must be a number greater than 0 and at most 1")
    end
    return value
end

local function newUuid()
    return LrUUID.generateUUID()
end

-- Lightroom's *SyncID fields are 32 hex characters with no dashes, unlike the
-- dashed *ID fields. A UUID with its dashes stripped is exactly that.
local function newSyncId()
    return (newUuid():gsub("%-", "")):upper()
end

-- What actually has to grow for an add to have worked. Counting CORRECTIONS
-- instead is what let a correction with an empty CorrectionMasks report success.
local function countMasks(corrections)
    local total = 0
    for _, correction in ipairs(corrections) do
        if type(correction) == "table" and type(correction.CorrectionMasks) == "table" then
            total = total + #correction.CorrectionMasks
        end
    end
    return total
end

local LINEAR_MASK = "Mask/Gradient"
local RADIAL_MASK = "Mask/CircularGradient"

-- Geometry for a linear gradient from center + angle + span.
-- Angle 0 means the effect grows upward (bottom -> top); 90 grows to the
-- right; both endpoints are clamped to the image.
local function linearMaskGeometry(args)
    local cx = clamp01(tonumber(args.center_x) or 0.5)
    local cy = clamp01(tonumber(args.center_y) or 0.5)
    local angle = clampRange(tonumber(args.angle) or 0, -360, 360)
    local span = clampRange(tonumber(args.span) or 0.6, 0.02, 2)

    local radians = math.rad(angle)
    local dx = math.sin(radians) * span / 2
    local dy = -math.cos(radians) * span / 2

    return {
        ZeroX = clamp01(cx - dx),
        ZeroY = clamp01(cy - dy),
        FullX = clamp01(cx + dx),
        FullY = clamp01(cy + dy),
    }
end

local function radialMaskGeometry(args)
    local cx = clamp01(tonumber(args.center_x) or 0.5)
    local cy = clamp01(tonumber(args.center_y) or 0.5)
    local rx = clampRange(tonumber(args.radius_x) or tonumber(args.radius) or 0.3, 0.01, 1)
    local ry = clampRange(tonumber(args.radius_y) or tonumber(args.radius) or 0.3, 0.01, 1)

    return {
        Top = clamp01(cy - ry),
        Left = clamp01(cx - rx),
        Bottom = clamp01(cy + ry),
        Right = clamp01(cx + rx),
        Angle = 0,
        Feather = clampRange(tonumber(args.feather) or 50, 0, 100),
        Flipped = args.invert == true,
    }
end

-- The full set of local sliders Lightroom understands, with their XMP names.
-- Exposure is in EV like the global slider; everything else is -1..1.
local LOCAL_SLIDERS = {
    { arg = "exposure", key = "LocalExposure2012", ev = true },
    { arg = "contrast", key = "LocalContrast2012" },
    { arg = "highlights", key = "LocalHighlights2012" },
    { arg = "shadows", key = "LocalShadows2012" },
    { arg = "whites", key = "LocalWhites2012" },
    { arg = "blacks", key = "LocalBlacks2012" },
    { arg = "clarity", key = "LocalClarity2012" },
    { arg = "dehaze", key = "LocalDehaze" },
    { arg = "saturation", key = "LocalSaturation" },
    { arg = "sharpness", key = "LocalSharpness" },
    { arg = "noise_reduction", key = "LocalLuminanceNoise" },
    { arg = "temperature", key = "LocalTemperature" },
    { arg = "tint", key = "LocalTint" },
}

local function hasAnySlider(args)
    for _, slider in ipairs(LOCAL_SLIDERS) do
        if args[slider.arg] ~= nil then return true end
    end
    return false
end

local function applyLocalSliders(correction, args)
    for _, slider in ipairs(LOCAL_SLIDERS) do
        local value = args[slider.arg]
        if value ~= nil then
            if slider.ev then
                correction[slider.key] = clampRange(value, -5, 5)
            else
                correction[slider.key] = sliderToFraction(value)
            end
        end
    end
end

function LocalAdjustmentsHandler.readLocalAdjustments(args)
    args = args or {}
    if args.photo_id == nil or args.photo_id == "" then
        error("photo_id is required")
    end
    local fields = MaskSummary.requireFields(args.fields)

    local catalog = LrApplication.activeCatalog()
    local photo = resolveOnePhoto(catalog, args.photo_id)

    local corrections = readCorrections(photo)

    Log.info(string.format("read_local_adjustments: %d corrections on photo %s (fields=%s)",
        #corrections, tostring(args.photo_id), fields))

    if fields == "full" then
        return {
            success = true,
            photo_id = photo.localIdentifier,
            fields = fields,
            count = #corrections,
            corrections = corrections,
            note = "MaskGroupBasedCorrections as stored by this Lightroom version. "
                .. "Use add_local_adjustment to append linear/radial masks; existing corrections are never modified.",
        }
    end

    return {
        success = true,
        photo_id = photo.localIdentifier,
        fields = fields,
        count = #corrections,
        corrections = MaskSummary.summarizeCorrections(corrections),
        note = "Summary view: mask ids, names and only the sliders that were "
            .. "actually set. Digest/sync bookkeeping and untouched sliders are "
            .. "omitted — pass fields='full' for the verbatim structure. "
            .. "Use set_mask_adjustments with a mask_id to change an existing "
            .. "mask, or add_local_adjustment to append a new one.",
    }
end

-- A brush is an aggregate holding one or more Mask/Paint children (measured
-- on a hand-drawn sample in LrC 16.0.1). Existing brushes on the photo are
-- used as templates so the per-version fields Lightroom requires travel with
-- the new one; the dabs and identifiers are always the new ones.
local AGGREGATE_MASK = "Mask/Aggregate"
local PAINT_MASK = "Mask/Paint"

local function brushMaskEntry(corrections, args)
    local templateAggregate, templatePaint
    for _, correction in ipairs(corrections) do
        for _, mask in ipairs(correction.CorrectionMasks or {}) do
            if mask.What == AGGREGATE_MASK and not templateAggregate then templateAggregate = mask end
            if mask.What == PAINT_MASK and not templatePaint then templatePaint = mask end
            for _, child in ipairs(mask.Masks or {}) do
                if child.What == PAINT_MASK and not templatePaint then templatePaint = child end
            end
        end
    end

    local paint
    if templatePaint then paint = deepCopy(templatePaint)
    else paint = { What = PAINT_MASK, Flow = 1, CenterWeight = 0 } end
    paint.What = PAINT_MASK
    paint.MaskValue = 1
    paint.MaskInverted = false
    paint.MaskID = newUuid()
    paint.MaskSyncID = newSyncId()
    paint.Dabs = validateBrushDabs(args.dabs)
    paint.Radius = requireBrushRadius(args.radius) or paint.Radius or 0.05

    local aggregate
    if templateAggregate then aggregate = deepCopy(templateAggregate)
    else aggregate = { What = AGGREGATE_MASK, MaskBlendMode = 0 } end
    aggregate.What = AGGREGATE_MASK
    aggregate.MaskValue = 1
    aggregate.MaskInverted = false
    aggregate.MaskBlendMode = aggregate.MaskBlendMode or 0
    aggregate.MaskID = newUuid()
    aggregate.MaskSyncID = newSyncId()
    aggregate.Masks = { paint }
    return aggregate
end

function LocalAdjustmentsHandler.addLocalAdjustment(args)
    args = args or {}
    if args.photo_id == nil or args.photo_id == "" then
        error("photo_id is required")
    end

    local maskType = args.mask_type
    if maskType ~= "linear" and maskType ~= "radial" and maskType ~= "brush" then
        error("mask_type must be 'linear', 'radial' or 'brush'")
    end

    if not hasAnySlider(args) then
        error("at least one adjustment setting is required (e.g. exposure, contrast, saturation)")
    end

    local catalog = LrApplication.activeCatalog()
    local photo = resolveOnePhoto(catalog, args.photo_id)

    local corrections = readCorrections(photo)
    local beforeCount = #corrections
    -- Captured before the insert below mutates `corrections` in place.
    local beforeMasks = countMasks(corrections)

    local maskWhat
    if maskType == "linear" then maskWhat = LINEAR_MASK
    elseif maskType == "radial" then maskWhat = RADIAL_MASK
    else maskWhat = AGGREGATE_MASK end
    local flow = clampRange(tonumber(args.flow) or 1, 0, 1)

    -- Build on a template cloned from an existing correction of the same mask
    -- type when present, so per-version fields survive; otherwise use the
    -- canonical structure observed in Lightroom-written XMP.
    local template, templateMask = findTemplate(corrections, maskWhat)
    local correction
    if template then
        correction = deepCopy(template)
        -- A clone that keeps the template's identifiers is not a second
        -- correction, it is the same one twice: Lightroom showed both under one
        -- name and the pair broke preview rendering. Give the copy its own.
        correction.CorrectionID = newUuid()
        correction.CorrectionSyncID = newSyncId()
        -- Not the template's name (that is how two corrections ended up both
        -- called "Máscara 1"), and not nil either (blank in the panel).
        correction.CorrectionName = args.name or defaultName(maskType, beforeCount + 1)
    else
        -- Mirrors, field for field, what LrC 15.4 stores for a correction it
        -- wrote itself. Established by diffing a hand-drawn mask against what
        -- this path used to produce: 18 fields were missing and one was extra.
        --
        -- The two that matter most are CorrectionID and CorrectionSyncID. This
        -- path never set them, so the correction arrived with no identity at
        -- all -- and Lightroom accepted it, served it back on an immediate
        -- read, then dropped it at the next recompute. Every other difference
        -- here is parity; those two are the suspected cause.
        --
        -- CorrectionRangeMask is deliberately ABSENT: none of the corrections
        -- Lightroom wrote carries it, and this path used to send one.
        correction = {
            What = "Correction",
            CorrectionAmount = 1.0,
            CorrectionActive = true,
            CorrectionID = newUuid(),
            CorrectionSyncID = newSyncId(),
            CorrectionName = args.name or defaultName(maskType, beforeCount + 1),
            -- Legacy PV2003/2010 sliders (always zero in modern edits) kept
            -- for structural parity with Lightroom-written files.
            LocalExposure = 0,
            LocalSaturation = 0,
            LocalContrast = 0,
            LocalClarity = 0,
            LocalSharpness = 0,
            LocalBrightness = 0,
            -- 0, not 240: 240 is what this plugin used to seed, but Lightroom's
            -- own corrections store 0. Both are read as "untouched".
            LocalToningHue = 0,
            LocalToningSaturation = 0,
            LocalDefringe = 0,
            LocalMoire = 0,
            LocalHue = 0,
            LocalTexture = 0,
            LocalGrain = 0,
            LocalTemperature = 0,
            LocalTint = 0,
            LocalDehaze = 0,
            LocalLuminanceNoise = 0,
            LocalCurveRefineSaturation = 100,
            LocalExposure2012 = 0,
            LocalContrast2012 = 0,
            LocalHighlights2012 = 0,
            LocalShadows2012 = 0,
            LocalWhites2012 = 0,
            LocalBlacks2012 = 0,
            LocalClarity2012 = 0,
        }
    end

    applyLocalSliders(correction, args)

    local geometry
    if maskType == "linear" then geometry = linearMaskGeometry(args)
    elseif maskType == "radial" then geometry = radialMaskGeometry(args)
    else geometry = {} end

    -- Lightroom recomputes these from the mask (a clone's inherited values were
    -- observed being replaced by the new centre), but every correction it
    -- stores carries them, so write them rather than leaving a hole.
    correction.CorrectionReferenceX = clamp01(tonumber(args.center_x) or 0.5)
    correction.CorrectionReferenceY = clamp01(tonumber(args.center_y) or 0.5)

    -- Start from the template's OWN mask entry when there is one, so the fields
    -- this Lightroom version requires come along even if we do not know what
    -- they are. Only geometry and identity are overwritten.
    local maskEntry
    if maskType == "brush" then
        maskEntry = brushMaskEntry(corrections, args)
    elseif templateMask then
        maskEntry = deepCopy(templateMask)
    else
        maskEntry = {}
        for k, v in pairs(MASK_DEFAULTS) do
            -- Midpoint/Roundness/Version are radial-only defaults: Lightroom
            -- drops them from a linear gradient, and GuardedMaskWrite rightly
            -- reports that as a write it did not keep (measured live: a linear
            -- batch failed on exactly these three and was rolled back).
            if not (maskType == "linear"
                and (k == "Midpoint" or k == "Roundness" or k == "Version")) then
                maskEntry[k] = v
            end
        end
    end
    maskEntry.What = maskWhat
    maskEntry.MaskValue = flow
    if maskType ~= "brush" then
        -- The brush aggregate got its own identifiers in brushMaskEntry; the
        -- paint child inside must not be overwritten here.
        maskEntry.MaskID = newUuid()
        maskEntry.MaskSyncID = newSyncId()
    end
    maskEntry.MaskName = args.name or defaultName(maskType, beforeMasks + 1)
    for k, v in pairs(geometry) do
        maskEntry[k] = v
    end



    -- A new adjustment carries exactly one mask; drop any masks the template
    -- carried over from a multi-mask correction.
    correction.CorrectionMasks = { maskEntry }

    table.insert(corrections, correction)

    -- LrTasks.pcall, not plain pcall: the guard polls the read-back with
    -- LrTasks.sleep, which a C-level pcall frame would refuse in Lightroom.
    local writeOk, writeErr = LrTasks.pcall(GuardedMaskWrite.apply, catalog, photo, {
        description = "MCP Add Local Adjustment",
        build = function() return corrections end,
        recompute = function(target) return forceRecompute(target) end,
    })
    if not writeOk then
        -- The guard restores the earlier corrections on a mismatch. Report
        -- that as a structured failure instead of leaking an exception: the
        -- caller needs to know nothing stuck and why.
        local afterCorrections = readCorrections(photo)
        local text = tostring(writeErr)
        return {
            success = false,
            applied = false,
            photo_id = photo.localIdentifier,
            before_count = beforeCount,
            after_count = #afterCorrections,
            masks_before = beforeMasks,
            masks_after = countMasks(afterCorrections),
            verified_after_recompute = true,
            restored = text:find("previous masks were restored", 1, true) ~= nil,
            message = text .. " Draw one gradient/radial mask manually on the photo, "
                .. "then retry: the existing correction AND its mask entry are then used "
                .. "as a structure template and round-trip safely.",
        }
    end

    -- Verify by reading back. The MASK count is the test, not the correction
    -- count: Lightroom will happily keep a correction whose CorrectionMasks it
    -- threw away, and that shape reports success while doing nothing and breaks
    -- preview rendering for the photo.
    local afterCorrections = readCorrections(photo)
    local afterMasks = countMasks(afterCorrections)
    local recomputed = false
    if afterMasks > beforeMasks then
        -- It looks like it landed. Make Lightroom re-evaluate the photo and ask
        -- again: the first answer is the one that has been wrong.
        recomputed = forceRecompute(photo)
        afterCorrections = readCorrections(photo)
        afterMasks = countMasks(afterCorrections)
    end
    local took = afterMasks > beforeMasks

    Log.info(string.format(
        "add_local_adjustment: %d->%d correction(s), %d->%d mask(s) on photo %s",
        beforeCount, #afterCorrections, beforeMasks, afterMasks, tostring(args.photo_id)))

    if not took then
        local detail
        if #afterCorrections > beforeCount then
            detail = "Lightroom kept the correction but discarded its mask, so the "
                .. "adjustment has no geometry to act on. Remove it (remove_mask with "
                .. "remove_all) before retrying; left in place it can stop the photo "
                .. "rendering previews."
        else
            detail = "Lightroom did not accept the MaskGroupBasedCorrections write on "
                .. "this version."
        end
        return {
            success = false,
            applied = false,
            photo_id = photo.localIdentifier,
            before_count = beforeCount,
            after_count = #afterCorrections,
            masks_before = beforeMasks,
            masks_after = afterMasks,
            verified_after_recompute = recomputed,
            message = detail .. " Draw one gradient/radial mask manually on the photo, "
                .. "then retry: the existing correction AND its mask entry are then used "
                .. "as a structure template and round-trip safely.",
        }
    end

    return {
        success = true,
        applied = true,
        photo_id = photo.localIdentifier,
        mask_type = maskType,
        before_count = beforeCount,
        after_count = #afterCorrections,
        masks_before = beforeMasks,
        masks_after = afterMasks,
        -- False means the mask is there but Lightroom was not made to
        -- re-evaluate, so this is the weak check that has been wrong before.
        verified_after_recompute = recomputed,
        geometry = geometry,
        used_template = templateMask ~= nil,
        message = string.format("Added %s local adjustment (photo now has %d mask(s)).",
            maskType, afterMasks),
    }
end

-- =====================================================================
-- set_mask_adjustments — apply sliders to an ALREADY-EXISTING correction
-- =====================================================================
--
-- Companion to addLocalAdjustment: instead of appending a new correction,
-- finds the one whose CorrectionMasks contains a mask matching mask_id
-- (as returned by list_masks / add_ai_mask) and updates its Local* slider
-- fields in place, writing the whole MaskGroupBasedCorrections array back
-- via photo:applyDevelopSettings — the same direct-XMP-write path
-- addLocalAdjustment uses, NOT LrDevelopController (no Develop-module UI
-- drive needed, so this works even when createNewMask is unavailable for
-- the current session; masks created by hand in the UI or by add_ai_mask
-- both round-trip through this the same way). Geometry is left untouched.

local function findCorrectionByMaskId(corrections, maskId)
    local wanted = tostring(maskId)
    for _, correction in ipairs(corrections) do
        if type(correction) == "table" and type(correction.CorrectionMasks) == "table" then
            for _, mask in ipairs(correction.CorrectionMasks) do
                if type(mask) == "table" and tostring(mask.MaskID) == wanted then
                    return correction
                end
            end
        end
    end
    return nil
end

function LocalAdjustmentsHandler.setMaskAdjustments(args)
    args = args or {}
    if args.photo_id == nil or args.photo_id == "" then
        error("photo_id is required")
    end
    if args.mask_id == nil or args.mask_id == "" then
        error("mask_id is required (from list_masks or add_ai_mask)")
    end
    if not hasAnySlider(args) then
        error("at least one adjustment setting is required (e.g. exposure, contrast, saturation)")
    end

    local catalog = LrApplication.activeCatalog()
    local photo = resolveOnePhoto(catalog, args.photo_id)

    local corrections = readCorrections(photo)
    local target = findCorrectionByMaskId(corrections, args.mask_id)
    if not target then
        error("No mask found with id " .. tostring(args.mask_id)
            .. " on this photo (check list_masks for valid ids)")
    end

    local before = {}
    for _, slider in ipairs(LOCAL_SLIDERS) do
        before[slider.key] = target[slider.key]
    end

    applyLocalSliders(target, args)

    -- LrTasks.pcall, not plain pcall: the guard polls the read-back with
    -- LrTasks.sleep, which a C-level pcall frame would refuse in Lightroom.
    local writeOk, writeErr = LrTasks.pcall(GuardedMaskWrite.apply, catalog, photo, {
        description = "MCP Set Mask Adjustments",
        build = function() return corrections end,
    })
    if not writeOk then
        local text = tostring(writeErr)
        return {
            success = false,
            applied = false,
            photo_id = photo.localIdentifier,
            mask_id = args.mask_id,
            restored = text:find("previous masks were restored", 1, true) ~= nil,
            message = text,
        }
    end

    -- Verify by reading the same correction back.
    local afterCorrections = readCorrections(photo)
    local afterTarget = findCorrectionByMaskId(afterCorrections, args.mask_id)

    local changed = {}
    if afterTarget then
        for _, slider in ipairs(LOCAL_SLIDERS) do
            local b, a = before[slider.key], afterTarget[slider.key]
            if b ~= a then
                changed[slider.key] = { before = b, after = a }
            end
        end
    end
    local verified = next(changed) ~= nil

    Log.info(string.format("set_mask_adjustments: mask %s on photo %s, verified=%s",
        tostring(args.mask_id), tostring(args.photo_id), tostring(verified)))

    if not afterTarget then
        return {
            success = false,
            applied = false,
            photo_id = photo.localIdentifier,
            mask_id = args.mask_id,
            message = "Lightroom did not accept the MaskGroupBasedCorrections write on this version, "
                .. "or the mask disappeared from the write-back.",
        }
    end

    return {
        success = verified,
        applied = true,
        photo_id = photo.localIdentifier,
        mask_id = args.mask_id,
        changed = verified and changed or nil,
        message = verified
            and "Applied adjustments to the existing mask."
            or "Write completed but no slider value actually changed (already at the requested value?).",
    }
end

-- =====================================================================
-- update_gradient_mask / create_mask_batch
-- =====================================================================

local function findMaskComponent(corrections, maskId)
    local wanted = tostring(maskId)
    local function find(mask)
        if type(mask) ~= "table" then return nil end
        if tostring(mask.MaskID) == wanted then return mask end
        -- A brush lives inside an aggregate, so the search goes one level
        -- (more for nested aggregates) rather than only over the top entries.
        for _, child in ipairs(mask.Masks or {}) do
            local found = find(child)
            if found then return found end
        end
        return nil
    end
    for _, correction in ipairs(corrections or {}) do
        if type(correction) == "table" and type(correction.CorrectionMasks) == "table" then
            for _, mask in ipairs(correction.CorrectionMasks) do
                local found = find(mask)
                if found then return correction, found end
            end
        end
    end
    return nil, nil
end

-- LuaJIT has math.atan2; Lua 5.3+ only has the two-argument math.atan.
local function atan2(y, x)
    if math.atan2 then return math.atan2(y, x) end
    return math.atan(y, x)
end

-- Rebuild a linear mask's geometry from its stored endpoints, with the
-- requested fields overridden: an update must not silently reset what the
-- caller did not mention.
local function mergedLinearGeometry(args, mask)
    local zeroX = tonumber(mask.ZeroX) or 0
    local zeroY = tonumber(mask.ZeroY) or 0
    local fullX = tonumber(mask.FullX) or 1
    local fullY = tonumber(mask.FullY) or 1
    local dx = (fullX - zeroX) / 2
    local dy = (fullY - zeroY) / 2
    local span = math.max(0.02, 2 * math.sqrt(dx * dx + dy * dy))
    return linearMaskGeometry({
        center_x = args.center_x or ((zeroX + fullX) / 2),
        center_y = args.center_y or ((zeroY + fullY) / 2),
        angle = args.angle or math.deg(atan2(dx, -dy)),
        span = args.span or span,
    })
end

local function mergedRadialGeometry(args, mask)
    local left = tonumber(mask.Left) or 0.2
    local right = tonumber(mask.Right) or 0.8
    local top = tonumber(mask.Top) or 0.2
    local bottom = tonumber(mask.Bottom) or 0.8
    local invert
    if args.invert ~= nil then invert = args.invert == true
    else invert = mask.Flipped == true end
    local geometry = radialMaskGeometry({
        center_x = args.center_x or ((left + right) / 2),
        center_y = args.center_y or ((top + bottom) / 2),
        radius_x = args.radius_x or args.radius or ((right - left) / 2),
        radius_y = args.radius_y or args.radius or ((bottom - top) / 2),
        feather = args.feather or tonumber(mask.Feather) or 50,
        invert = invert,
    })
    -- Rotation is not something radialMaskGeometry derives; keep it.
    geometry.Angle = tonumber(mask.Angle) or 0
    return geometry
end

function LocalAdjustmentsHandler.updateGradientMask(args)
    args = args or {}
    if args.photo_id == nil or args.photo_id == "" then
        error("photo_id is required")
    end
    if args.mask_id == nil or args.mask_id == "" then
        error("mask_id is required (from list_masks)")
    end

    local catalog = LrApplication.activeCatalog()
    local photo = resolveOnePhoto(catalog, args.photo_id)

    local _, mask = findMaskComponent(readCorrections(photo), args.mask_id)
    if not mask then
        error("No mask with id " .. tostring(args.mask_id) .. " on this photo (check list_masks)")
    end
    local what = mask.What
    if what ~= LINEAR_MASK and what ~= RADIAL_MASK then
        error("Mask " .. tostring(args.mask_id) .. " is " .. tostring(what)
            .. ", not a gradient or radial mask; only those can be moved")
    end

    local geometry = (what == LINEAR_MASK)
        and mergedLinearGeometry(args, mask)
        or mergedRadialGeometry(args, mask)

    GuardedMaskWrite.apply(catalog, photo, {
        description = "MCP Update Gradient Mask",
        build = function(previous)
            local _, target = findMaskComponent(previous, args.mask_id)
            if not target then
                error("mask " .. tostring(args.mask_id) .. " disappeared before the write")
            end
            for key, value in pairs(geometry) do target[key] = value end
            return previous
        end,
    })

    Log.info(string.format("updateGradientMask(%s): %s", tostring(args.mask_id), tostring(what)))
    return {
        success = true,
        photo_id = photo.localIdentifier,
        mask_id = tostring(args.mask_id),
        mask_type = what == LINEAR_MASK and "linear" or "radial",
        geometry = geometry,
    }
end

local MAX_MASK_BATCH = 20
local MASK_BATCH_DEADLINE_S = 240

-- The same local mask on several photos, one guarded write each. A per-photo
-- failure (a rejected geometry, a photo that cannot render) is reported in its
-- entry and the batch continues; the deadline returns the rest as remaining.
function LocalAdjustmentsHandler.createMaskBatch(args)
    args = args or {}
    local ids = args.photo_ids
    if type(ids) ~= "table" or #ids == 0 or #ids > MAX_MASK_BATCH then
        error("photo_ids must contain 1 to " .. MAX_MASK_BATCH .. " photo IDs")
    end
    if args.mask_type ~= "linear" and args.mask_type ~= "radial" then
        error("mask_type must be 'linear' or 'radial'")
    end

    local shared = {}
    for key, value in pairs(args) do
        if key ~= "photo_ids" then shared[key] = value end
    end

    local deadline = os.time() + MASK_BATCH_DEADLINE_S
    local results, remaining, applied, failed = {}, {}, 0, 0
    for index, id in ipairs(ids) do
        if os.time() >= deadline then
            for rest = index, #ids do remaining[#remaining + 1] = ids[rest] end
            break
        end
        local callArgs = {}
        for key, value in pairs(shared) do callArgs[key] = value end
        callArgs.photo_id = id

        local ok, result = LrTasks.pcall(function()
            return LocalAdjustmentsHandler.addLocalAdjustment(callArgs)
        end)
        if ok and result.success then
            applied = applied + 1
            results[#results + 1] = {
                photo_id = id, success = true,
                masks_after = result.masks_after, message = result.message,
            }
        else
            failed = failed + 1
            results[#results + 1] = {
                photo_id = id, success = false,
                error = ok and result.message or tostring(result),
            }
        end
    end

    Log.info(string.format("createMaskBatch: %d applied, %d failed, %d remaining",
        applied, failed, #remaining))
    return {
        success = failed == 0,
        requested = #ids,
        applied = applied,
        failed = failed,
        results = results,
        complete = #remaining == 0,
        remaining_ids = remaining,
    }
end

-- =====================================================================
-- set_mask_curves / edit_mask_point_colors
-- =====================================================================
--
-- Both write fields Lightroom stores on the correction (or its range mask),
-- learned from hand-made samples on LrC 16.0.1:
--   * local curves are STRING pairs: MainCurve = { "0,0", "95,130", "255,255" }
--     (RedCurve/GreenCurve/BlueCurve for the channels);
--   * point color is CorrectionRangeMask = { Type = 1, PointModels = {
--     "x y r g b t" }, SampleType, Version, ColorAmount, Invert }.

local MASK_CURVE_CHANNELS = {
    main = "MainCurve",
    red = "RedCurve",
    green = "GreenCurve",
    blue = "BlueCurve",
}

local function normalizeMaskCurve(points)
    if type(points) ~= "table" or #points == 0 then
        error("points must contain at least one [x, y] pair")
    end
    local clean = {}
    for i, point in ipairs(points) do
        if type(point) ~= "table" or type(point[1]) ~= "number" or type(point[2]) ~= "number" then
            error("points[" .. i .. "] must be [x, y] numbers")
        end
        local x, y = point[1], point[2]
        if x < 0 or x > 255 or y < 0 or y > 255 then
            error("points[" .. i .. "] must be within 0..255")
        end
        if #clean > 0 and x <= clean[#clean][1] then
            error("points x must be strictly increasing")
        end
        clean[#clean + 1] = { x, y }
    end
    local endpointsAdded = false
    if clean[1][1] ~= 0 then table.insert(clean, 1, { 0, 0 }); endpointsAdded = true end
    if clean[#clean][1] ~= 255 then clean[#clean + 1] = { 255, 255 }; endpointsAdded = true end
    return clean, endpointsAdded
end

local function formatMaskCurve(points)
    local out = {}
    for _, point in ipairs(points) do
        out[#out + 1] = string.format("%g,%g", point[1], point[2])
    end
    return out
end

function LocalAdjustmentsHandler.setMaskCurves(args)
    args = args or {}
    if args.photo_id == nil or args.photo_id == "" then error("photo_id is required") end
    if args.mask_id == nil or args.mask_id == "" then error("mask_id is required (from list_masks)") end
    local channel = args.channel or "main"
    local key = MASK_CURVE_CHANNELS[channel]
    if not key then error("channel must be one of: main, red, green, blue") end
    local points, endpointsAdded = normalizeMaskCurve(args.points)

    local catalog = LrApplication.activeCatalog()
    local photo = resolveOnePhoto(catalog, args.photo_id)
    if not findMaskComponent(readCorrections(photo), args.mask_id) then
        error("No mask with id " .. tostring(args.mask_id) .. " on this photo (check list_masks)")
    end

    GuardedMaskWrite.apply(catalog, photo, {
        description = "MCP Set Mask Curve",
        build = function(previous)
            local correction = findCorrectionByMaskId(previous, args.mask_id)
            if not correction then error("mask disappeared before the write") end
            correction[key] = formatMaskCurve(points)
            return previous
        end,
    })

    local after = findCorrectionByMaskId(readCorrections(photo), args.mask_id)
    Log.info(string.format("setMaskCurves(%s, %s): %d point(s)",
        tostring(args.mask_id), channel, #points))
    return {
        success = after ~= nil,
        photo_id = photo.localIdentifier,
        mask_id = tostring(args.mask_id),
        channel = channel,
        points = points,
        endpoints_added = endpointsAdded or nil,
        stored = after and after[key] or nil,
    }
end

local POINT_MODEL_FIELDS = 6

local function validatePointModels(list)
    if type(list) ~= "table" then
        error("point_models must be an array of strings, each 'x y r g b t' as Lightroom stores them")
    end
    for i, entry in ipairs(list) do
        if type(entry) ~= "string" then
            error("point_models[" .. i .. "] must be a string")
        end
        local count = 0
        for token in entry:gmatch("%S+") do
            if tonumber(token) == nil then
                error("point_models[" .. i .. "] must contain numbers only")
            end
            count = count + 1
        end
        if count ~= POINT_MODEL_FIELDS then
            error("point_models[" .. i .. "] must contain exactly " .. POINT_MODEL_FIELDS .. " numbers")
        end
    end
end

function LocalAdjustmentsHandler.editMaskPointColors(args)
    args = args or {}
    if args.photo_id == nil or args.photo_id == "" then error("photo_id is required") end
    if args.mask_id == nil or args.mask_id == "" then error("mask_id is required (a color range mask from list_masks)") end

    local hasAmount = args.color_amount ~= nil
    local hasInvert = args.invert ~= nil
    local hasPoints = args.point_models ~= nil
    if not (hasAmount or hasInvert or hasPoints) then
        error("give at least one of color_amount, invert or point_models")
    end
    if hasAmount and (type(args.color_amount) ~= "number"
        or args.color_amount < 0 or args.color_amount > 1) then
        error("color_amount must be a number between 0 and 1")
    end
    if hasInvert and type(args.invert) ~= "boolean" then
        error("invert must be a boolean")
    end
    if hasPoints then validatePointModels(args.point_models) end

    local catalog = LrApplication.activeCatalog()
    local photo = resolveOnePhoto(catalog, args.photo_id)

    local function findColorRange(corrections)
        local _, mask = findMaskComponent(corrections, args.mask_id)
        local range = mask and mask.CorrectionRangeMask
        if type(range) ~= "table" or range.Type ~= 1 then return nil end
        return range
    end

    if not findColorRange(readCorrections(photo)) then
        error("Mask " .. tostring(args.mask_id)
            .. " is not a color range mask on this photo (check list_masks)")
    end

    GuardedMaskWrite.apply(catalog, photo, {
        description = "MCP Edit Point Colors",
        build = function(previous)
            local range = findColorRange(previous)
            if not range then error("the color range mask disappeared before the write") end
            if hasAmount then range.ColorAmount = args.color_amount end
            if hasInvert then range.Invert = args.invert end
            if hasPoints then range.PointModels = args.point_models end
            return previous
        end,
    })

    local range = findColorRange(readCorrections(photo)) or {}
    Log.info(string.format("editMaskPointColors(%s): amount=%s invert=%s points=%s",
        tostring(args.mask_id), tostring(range.ColorAmount), tostring(range.Invert),
        tostring(type(range.PointModels) == "table" and #range.PointModels or 0)))
    return {
        success = true,
        photo_id = photo.localIdentifier,
        mask_id = tostring(args.mask_id),
        color_amount = range.ColorAmount,
        invert = range.Invert,
        point_models = range.PointModels,
    }
end

-- =====================================================================
-- combine_mask -- add/subtract/intersect one mask into another correction
-- =====================================================================
--
-- Lightroom encodes the operation per component, not with a named field
-- (confirmed on a hand-made sample and the community XMP corpus):
--
--   MaskBlendMode = 0                      -> add (union)
--   MaskBlendMode = 1, MaskValue = 0       -> subtract
--   MaskBlendMode = 1, MaskInverted = true -> intersect ("subtract the inverse")
--
-- The source mask is cloned into the base correction with a new identity; the
-- source correction is left untouched.

local COMBINE_OPERATIONS = { add = true, subtract = true, intersect = true }

function LocalAdjustmentsHandler.combineMask(args)
    args = args or {}
    if args.photo_id == nil or args.photo_id == "" then
        error("photo_id is required")
    end
    if args.base_mask_id == nil or args.base_mask_id == "" then
        error("base_mask_id is required (the mask that receives the combination)")
    end
    if args.mask_id == nil or args.mask_id == "" then
        error("mask_id is required (the mask to combine in)")
    end
    local operation = args.operation or "add"
    if not COMBINE_OPERATIONS[operation] then
        error("operation must be 'add', 'subtract' or 'intersect'")
    end
    if tostring(args.base_mask_id) == tostring(args.mask_id) then
        error("base_mask_id and mask_id must be different masks")
    end

    local catalog = LrApplication.activeCatalog()
    local photo = resolveOnePhoto(catalog, args.photo_id)

    local corrections = readCorrections(photo)
    if not findMaskComponent(corrections, args.base_mask_id) then
        error("No mask with id " .. tostring(args.base_mask_id) .. " on this photo (check list_masks)")
    end
    if not findMaskComponent(corrections, args.mask_id) then
        error("No mask with id " .. tostring(args.mask_id) .. " on this photo (check list_masks)")
    end

    local newMaskId
    GuardedMaskWrite.apply(catalog, photo, {
        description = "MCP Combine Mask",
        build = function(previous)
            local baseCorrection = findCorrectionByMaskId(previous, args.base_mask_id)
            local _, source = findMaskComponent(previous, args.mask_id)
            if not baseCorrection or not source then
                error("a mask disappeared before the write")
            end
            local component = GuardedMaskWrite.deepClone(source)
            component.MaskID = newUuid()
            component.MaskSyncID = newSyncId()
            if operation == "add" then
                component.MaskBlendMode = 0
            elseif operation == "subtract" then
                component.MaskBlendMode = 1
                component.MaskValue = 0
            else -- intersect
                component.MaskBlendMode = 1
                component.MaskValue = 1
                component.MaskInverted = not (source.MaskInverted == true)
            end
            newMaskId = component.MaskID
            baseCorrection.CorrectionMasks[#baseCorrection.CorrectionMasks + 1] = component
            return previous
        end,
    })

    local combined = findMaskComponent(readCorrections(photo), newMaskId)
    Log.info(string.format("combineMask(%s %s %s)", tostring(args.base_mask_id),
        operation, tostring(args.mask_id)))
    return {
        success = combined ~= nil,
        photo_id = photo.localIdentifier,
        base_mask_id = tostring(args.base_mask_id),
        mask_id = tostring(args.mask_id),
        operation = operation,
        new_mask_id = newMaskId and tostring(newMaskId) or nil,
        note = "Components live in the base correction; the source correction was left untouched.",
    }
end

-- Adds dabs to an EXISTING brush mask (Mask/Paint inside an aggregate), the
-- structure Lightroom 16.x stores: each dab is the string "d x y" with
-- normalized coordinates, and the mask keeps a single Radius/Flow for the
-- whole stroke set. Creating a brush from nothing would mean inventing the
-- aggregate wrapper and its digests, so this only extends one the user (or
-- Lightroom) already drew.
function LocalAdjustmentsHandler.addBrushStrokes(args)
    args = args or {}
    if args.photo_id == nil or args.photo_id == "" then
        error("photo_id is required")
    end
    if args.mask_id == nil or args.mask_id == "" then
        error("mask_id is required (a Mask/Paint id from list_masks fields='full')")
    end
    local formatted = validateBrushDabs(args.dabs)
    requireBrushRadius(args.radius)

    local catalog = LrApplication.activeCatalog()
    local photo = resolveOnePhoto(catalog, args.photo_id)

    local _, mask = findMaskComponent(readCorrections(photo), args.mask_id)
    if not mask then
        error("No mask with id " .. tostring(args.mask_id) .. " on this photo (check list_masks)")
    end
    if mask.What ~= "Mask/Paint" then
        error("Mask " .. tostring(args.mask_id) .. " is " .. tostring(mask.What)
            .. ", not a brush (Mask/Paint)")
    end
    local before = type(mask.Dabs) == "table" and #mask.Dabs or 0

    GuardedMaskWrite.apply(catalog, photo, {
        description = "MCP Add Brush Strokes",
        build = function(previous)
            local _, target = findMaskComponent(previous, args.mask_id)
            if not target then
                error("brush " .. tostring(args.mask_id) .. " disappeared before the write")
            end
            target.Dabs = target.Dabs or {}
            for _, dab in ipairs(formatted) do target.Dabs[#target.Dabs + 1] = dab end
            if args.radius ~= nil then target.Radius = args.radius end
            return previous
        end,
    })

    local _, after = findMaskComponent(readCorrections(photo), args.mask_id)
    local afterCount = after and type(after.Dabs) == "table" and #after.Dabs or 0
    local kept = afterCount == before + #formatted
    Log.info(string.format("addBrushStrokes(%s): %d -> %d dab(s)",
        tostring(args.mask_id), before, afterCount))
    local result = {
        success = kept,
        photo_id = photo.localIdentifier,
        mask_id = tostring(args.mask_id),
        dabs_before = before,
        dabs_after = afterCount,
        added = #formatted,
    }
    -- Not `kept and nil or "..."`: in Lua that always yields the string.
    if not kept then
        result.warning = "Lightroom did not keep every new dab; the mask was rolled back."
    end
    return result
end

return LocalAdjustmentsHandler
