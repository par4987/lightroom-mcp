local helper = require 'spec_helper'

local function setup(opts)
    opts = opts or {}
    local catalog = helper.fakeCatalog(opts)
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrLogger = helper.defaultLrLogger(),
    })
    package.loaded.HandlerStyleSummary = nil
    return catalog, require 'HandlerStyleSummary'
end

-- A keeper with just enough metadata for the summary: rating drives the
-- catalog query, camera/ISO drive the grouping, developSettings the stats.
local function keeper(meta)
    meta = meta or {}
    meta.rating = meta.rating or 4
    meta.cameraModel = meta.cameraModel or "Nikon D850"
    meta.isoSpeedRating = meta.isoSpeedRating or 64
    meta.developSettings = meta.developSettings or { Exposure2012 = 0.35, Contrast2012 = 10 }
    return helper.fakePhoto(meta)
end

describe("HandlerStyleSummary.summarize", function()
    it("groups by camera and ISO band and reports median/min/max", function()
        local catalog, Handler = setup({ photos = {
            keeper({ id = 1, developSettings = { Exposure2012 = 0.2, Contrast2012 = 10 } }),
            keeper({ id = 2, developSettings = { Exposure2012 = 0.4, Contrast2012 = 30 } }),
            keeper({ id = 3, isoSpeedRating = 800, developSettings = { Exposure2012 = 0.9 } }),
            keeper({ id = 4, cameraModel = "Fujifilm X-T5", developSettings = { Exposure2012 = -0.3 } }),
        } })

        local r = Handler.summarize({})

        assert.are.equal(4, r.scanned)
        assert.are.equal(4, r.matched)
        assert.is_false(r.truncated)
        -- Sorted by camera model, then ISO band: Fujifilm first, then D850.
        assert.are.equal(3, #r.groups)
        assert.are.equal("Fujifilm X-T5", r.groups[1].camera_model)
        local first = r.groups[2]
        assert.are.equal("Nikon D850", first.camera_model)
        assert.are.equal("1-400", first.iso_bucket)
        assert.are.equal(2, first.count)
        -- Median of two values is their mean: floating point, so compare near.
        assert.is_true(math.abs(first.settings.Exposure2012.median - 0.3) < 1e-9)
        assert.are.equal(0.2, first.settings.Exposure2012.min)
        assert.are.equal(0.4, first.settings.Exposure2012.max)
        assert.are.equal(20, first.settings.Contrast2012.median)
        assert.are.equal("401-1600", r.groups[3].iso_bucket)
        -- The query must stay outside the read gate (Windows deadlock, #124).
        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)

    it("keeps only photos at or above min_rating", function()
        local catalog, Handler = setup({ photos = {
            keeper({ id = 1, rating = 5 }),
            keeper({ id = 2, rating = 3 }),
            keeper({ id = 3, rating = 0 }),
        } })

        assert.are.equal(1, Handler.summarize({ min_rating = 4 }).matched)
        assert.are.equal(3, Handler.summarize({ min_rating = 0 }).matched)
    end)

    it("filters by exported flag only when asked", function()
        local catalog, Handler = setup({ photos = {
            keeper({ id = 1, isExported = true }),
            keeper({ id = 2, isExported = false }),
        } })

        assert.are.equal(2, Handler.summarize({}).matched)
        local r = Handler.summarize({ exported_only = true })
        assert.are.equal(1, r.matched)
        assert.is_true(r.exported_only)
    end)

    it("limits how many photos are read and says the result is truncated", function()
        local photos = {}
        for i = 1, 5 do photos[i] = keeper({ id = i }) end
        local _, Handler = setup({ photos = photos })

        local r = Handler.summarize({ max_photos = 2 })
        assert.are.equal(2, r.scanned)
        assert.are.equal(5, r.matched)
        assert.is_true(r.truncated)
    end)

    it("drops geometry, white balance and all-zero settings from the summary", function()
        local _, Handler = setup({ photos = {
            keeper({ id = 1, developSettings = {
                Exposure2012 = 0.5,
                Temperature = 5600,
                Tint = 12,
                CropLeft = 0.1,
                PerspectiveVertical = 5,
                Shadows2012 = 0,
            } }),
        } })

        local group = Handler.summarize({}).groups[1]
        assert.is_not_nil(group.settings.Exposure2012)
        assert.is_nil(group.settings.Temperature)
        assert.is_nil(group.settings.Tint)
        assert.is_nil(group.settings.CropLeft)
        assert.is_nil(group.settings.PerspectiveVertical)
        assert.is_nil(group.settings.Shadows2012)
    end)

    it("buckets ISO at the documented boundaries", function()
        local photos = {}
        for i, iso in ipairs({ 400, 401, 1600, 1601, 6400, 6401 }) do
            photos[i] = keeper({ id = i, isoSpeedRating = iso })
        end
        local _, Handler = setup({ photos = photos })
        local buckets = {}
        for _, group in ipairs(Handler.summarize({}).groups) do buckets[group.iso_bucket] = true end
        assert.is_true(buckets["1-400"])
        assert.is_true(buckets["401-1600"])
        assert.is_true(buckets["1601-6400"])
        assert.is_true(buckets["6401+"])
    end)

    it("validates its arguments", function()
        local _, Handler = setup({ photos = {} })
        assert.has_error(function() Handler.summarize({ min_rating = 6 }) end,
            "min_rating must be an integer from 0 to 5")
        assert.has_error(function() Handler.summarize({ max_photos = 0 }) end,
            "max_photos must be an integer from 1 to 200")
        assert.has_error(function() Handler.summarize({ exported_only = "yes" }) end,
            "exported_only must be a boolean")
    end)
end)
