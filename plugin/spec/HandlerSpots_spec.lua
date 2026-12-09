local helper = require 'spec_helper'

-- fakePhoto persists applies into developSettings now. This wrapper adds a
-- deep copy of array settings (so a later mutation of the applied table does
-- not alias back into the stored one); the spots handlers verify their writes
-- by reading the settings back, so specs need applies to be observable.
local function makePhoto(meta)
    meta = meta or {}
    meta.developSettings = meta.developSettings or {}
    local photo = helper.fakePhoto(meta)
    local rawApply = photo.applyDevelopSettings
    photo.applyDevelopSettings = function(_, settings, history)
        for k, v in pairs(settings) do
            if type(v) == "table" then
                local copy = {}
                for i, entry in ipairs(v) do copy[i] = entry end
                meta.developSettings[k] = copy
            else
                meta.developSettings[k] = v
            end
        end
        rawApply(_, settings, history)
    end
    return photo
end

local function setup(opts)
    opts = opts or {}
    local catalog = helper.fakeCatalog(opts)
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrLogger = helper.defaultLrLogger(),
        LrTasks = { sleep = function() end },
    })
    package.loaded.HandlerSpots = nil
    return catalog, require 'HandlerSpots'
end

describe("HandlerSpots.parseSpotString", function()
    local _, Handler = setup({})

    it("parses a classic flat heal spot", function()
        local spot = Handler.parseSpotString(
            "( 0.250000, 0.500000 ), ( heal ), ( 0.100000, 0.500000 ), ( 0.050000 ), ( 1 ), ( 1 ), ( 0 )")
        assert.are.equal(0.25, spot.x)
        assert.are.equal(0.5, spot.y)
        assert.are.equal("heal", spot.type)
        assert.are.equal(0.1, spot.source_x)
        assert.are.equal(0.05, spot.radius)
        assert.are.same({ "1", "1", "0" }, spot.tail)
    end)

    it("treats unknown types as heal", function()
        local spot = Handler.parseSpotString(
            "( 0.250000, 0.500000 ), ( clone ), ( 0.100000, 0.500000 ), ( 0.050000 )")
        assert.are.equal("clone", spot.type)
    end)

    it("returns nil for non-flat strings", function()
        assert.is_nil(Handler.parseSpotString("garbage"))
        assert.is_nil(Handler.parseSpotString(""))
        assert.is_nil(Handler.parseSpotString(nil))
    end)
end)

describe("HandlerSpots.getSpots", function()
    it("lists parsed spots", function()
        local p1 = makePhoto({
            id = "1",
            path = "/a.jpg",
            developSettings = {
                RetouchInfo = {
                    "( 0.250000, 0.500000 ), ( heal ), ( 0.100000, 0.500000 ), ( 0.050000 ), ( 1 ), ( 1 ), ( 0 )",
                },
            },
        })
        local _, Handler = setup({ photos = { p1 } })

        local r = Handler.getSpots({ photo_id = "1" })

        assert.is_true(r.success)
        assert.are.equal(1, r.count)
        assert.are.equal("heal", r.spots[1].type)
        assert.are.equal(0.05, r.spots[1].radius)
    end)

    it("returns zero spots when none exist", function()
        local p1 = makePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p1 } })

        local r = Handler.getSpots({ photo_id = "1" })

        assert.are.equal(0, r.count)
    end)

    it("requires photo_id", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.getSpots({}) end)
    end)

    it("errors on unknown photos", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.getSpots({ photo_id = "nope" }) end)
    end)
end)

describe("HandlerSpots.addSpots", function()
    it("appends spots and preserves existing entries verbatim", function()
        local existing = "( 0.250000, 0.500000 ), ( heal ), ( 0.100000, 0.500000 ), ( 0.050000 ), ( 1 ), ( 1 ), ( 0 )"
        local p1 = makePhoto({
            id = "1",
            path = "/a.jpg",
            developSettings = { RetouchInfo = { existing } },
        })
        local _, Handler = setup({ photos = { p1 } })

        local r = Handler.addSpots({
            photo_id = "1",
            spots = {
                { x = 0.8, y = 0.2, radius = 0.03 },
                { x = 0.1, y = 0.9, radius = 0.07, type = "clone" },
            },
        })

        assert.is_true(r.success)
        assert.is_true(r.applied)
        assert.are.equal(1, r.before_count)
        assert.are.equal(3, r.after_count)

        local stored = p1.getDevelopSettings().RetouchInfo
        assert.are.equal(existing, stored[1])
        assert.is_not_nil(stored[2]:find("0%.800000", 1, false))
        assert.is_not_nil(stored[3]:find("clone"))
    end)

    it("reports when the write was not accepted", function()
        -- This Lightroom version refuses the RetouchInfo write outright.
        -- fakePhoto persists applies by default (read-back verification
        -- depends on it), so the refusal has to be explicit here.
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        p1.applyDevelopSettings = function() end
        local _, Handler = setup({ photos = { p1 } })

        local r = Handler.addSpots({
            photo_id = "1",
            spots = { { x = 0.5, y = 0.5 } },
        })

        assert.is_false(r.success)
        assert.is_false(r.applied)
        assert.is_not_nil(r.message:find("did not accept", 1, true))
    end)

    it("validates the spots array", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.addSpots({ photo_id = "1" }) end)
        assert.has_error(function() Handler.addSpots({ photo_id = "1", spots = {} }) end)
        assert.has_error(function()
            Handler.addSpots({ photo_id = "1", spots = { { x = 0.5 } } })
        end, "spots[1] must include numeric x and y (normalized 0..1)")
        assert.has_error(function()
            Handler.addSpots({ photo_id = "1", spots = { { x = 0.5, y = 0.5, type = "magic" } } })
        end)
    end)

    it("caps batch size at 50", function()
        local _, Handler = setup({})
        local spots = {}
        for _ = 1, 51 do table.insert(spots, { x = 0.5, y = 0.5 }) end
        assert.has_error(function() Handler.addSpots({ photo_id = "1", spots = spots }) end)
    end)
end)

describe("HandlerSpots.clearSpots", function()
    it("removes all spots", function()
        local p1 = makePhoto({
            id = "1",
            path = "/a.jpg",
            developSettings = {
                RetouchInfo = {
                    "( 0.250000, 0.500000 ), ( heal ), ( 0.100000, 0.500000 ), ( 0.050000 ), ( 1 ), ( 1 ), ( 0 )",
                },
            },
        })
        local _, Handler = setup({ photos = { p1 } })

        local r = Handler.clearSpots({ photo_id = "1" })

        assert.is_true(r.success)
        assert.are.equal(1, r.before_count)
        assert.are.equal(0, r.after_count)
        assert.are.equal(0, #p1.getDevelopSettings().RetouchInfo)
    end)

    it("requires photo_id", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.clearSpots({}) end)
    end)
end)

local function photoWithSpots()
    return makePhoto({
        id = "914",
        developSettings = { RetouchInfo = {
            "( 0.250000, 0.500000 ), ( heal ), ( 0.100000, 0.500000 ), ( 0.050000 ), ( 1 ), ( 1 ), ( 0 )",
            "( 0.600000, 0.600000 ), ( clone ), ( 0.700000, 0.600000 ), ( 0.040000 ), ( 1 ), ( 1 ), ( 0 )",
        } },
    })
end

-- A Generative Remove area: the opaque shape Lightroom 16.x stores in
-- RetouchAreas (digests included, since they are what identifies an area).
local function generativeArea(digest)
    return {
        Method = "poisson",
        SpotType = "heal_patchmatch",
        fill_method = "firefly",
        Opacity = 1,
        pm_input_digest = digest,
        Masks = {
            { What = "Mask/Paint", MaskID = "m-" .. digest, Dabs = { "d 0.1 0.2", "d 0.3 0.4" }, Radius = 0.03, Flow = 1, CenterWeight = 1 },
        },
    }
end

describe("HandlerSpots with RetouchAreas", function()
    local function areaPhoto(areas)
        return makePhoto({
            id = "914",
            developSettings = { RetouchAreas = areas },
        })
    end

    it("get_spots lists both stores with combined 1-based indices", function()
        -- Measured live: a photo with a Generative Remove area reported 0 spots.
        local photo = makePhoto({
            id = "914",
            developSettings = {
                RetouchInfo = {
                    "( 0.250000, 0.500000 ), ( heal ), ( 0.100000, 0.500000 ), ( 0.050000 ), ( 1 ), ( 1 ), ( 0 )",
                },
                RetouchAreas = { generativeArea("A"), generativeArea("B") },
            },
        })
        local _, Handler = setup({ photos = { photo } })

        local r = Handler.getSpots({ photo_id = "914" })

        assert.are.equal(3, r.count)
        assert.are.equal(1, r.retouch_info_count)
        assert.are.equal(2, r.retouch_areas_count)
        assert.are.equal(1, r.spots[1].index)
        assert.are.equal("retouch_areas", r.spots[2].source)
        assert.are.equal("B", r.spots[3].key)
        assert.are.equal(2, r.spots[2].masks[1].dabs)
    end)

    it("delete_spot removes the area and keeps the rest intact", function()
        local photo = areaPhoto({ generativeArea("A"), generativeArea("B"), generativeArea("C") })
        local _, Handler = setup({ photos = { photo } })

        local r = Handler.deleteSpot({ photo_id = "914", index = 2, confirm = true })

        assert.is_true(r.success)
        assert.are.equal("retouch_areas", r.source)
        assert.are.equal(2, r.remaining)
        local stored = photo.getDevelopSettings().RetouchAreas
        assert.are.equal(2, #stored)
        assert.are.equal("A", stored[1].pm_input_digest)
        assert.are.equal("C", stored[2].pm_input_digest)
    end)

    it("delete_spot fails honestly when Lightroom keeps the area", function()
        local photo = areaPhoto({ generativeArea("A") })
        photo.applyDevelopSettings = function() end
        local _, Handler = setup({ photos = { photo } })

        local r = Handler.deleteSpot({ photo_id = "914", index = 1, confirm = true })

        assert.is_false(r.success)
        assert.is_not_nil(r.message:find("did not delete", 1, true))
    end)

    it("update_spot only accepts opacity on an area", function()
        local photo = areaPhoto({ generativeArea("A") })
        local _, Handler = setup({ photos = { photo } })

        local r = Handler.updateSpot({ photo_id = "914", index = 1, params = { opacity = 0.5 } })
        assert.is_true(r.success)
        assert.are.equal(0.5, photo.getDevelopSettings().RetouchAreas[1].Opacity)

        assert.has_error(function()
            Handler.updateSpot({ photo_id = "914", index = 1, params = { x = 0.2 } })
        end, "a Generative Remove area only accepts params.opacity")
        assert.has_error(function()
            Handler.updateSpot({ photo_id = "914", index = 1, params = { opacity = 2 } })
        end, "params.opacity must be a number between 0 and 1")
    end)

    it("clear_spots clears both stores", function()
        local photo = makePhoto({
            id = "914",
            developSettings = {
                RetouchInfo = { "( 0.1, 0.2 ), ( heal ), ( 0.3, 0.4 ), ( 0.05 ), ( 1 ), ( 1 ), ( 0 )" },
                RetouchAreas = { generativeArea("A") },
            },
        })
        local _, Handler = setup({ photos = { photo } })

        local r = Handler.clearSpots({ photo_id = "914" })

        assert.is_true(r.success)
        assert.are.equal(2, r.before_count)
        assert.are.equal(0, r.after_count)
        assert.are.equal(0, #photo.getDevelopSettings().RetouchAreas)
    end)
end)

describe("HandlerSpots.updateSpot", function()
    it("rewrites geometry, verifies it and leaves the other spots alone", function()
        local photo = photoWithSpots()
        local _, Handler = setup({ photos = { photo } })

        local r = Handler.updateSpot({
            photo_id = "914", index = 1, params = { x = 0.4, radius = 0.08 },
        })

        assert.is_true(r.success)
        assert.are.equal(0.4, r.spot.x)
        assert.are.equal(0.08, r.spot.radius)
        local entries = photo.getDevelopSettings().RetouchInfo
        assert.is_not_nil(entries[2]:find("clone", 1, true))
    end)

    it("rejects unsupported params, an empty params table and a bad index", function()
        local photo = photoWithSpots()
        local _, Handler = setup({ photos = { photo } })

        assert.has_error(function()
            Handler.updateSpot({ photo_id = "914", index = 1, params = { opacity = 0.5 } })
        end, "params.opacity is not supported (allowed: x, y, radius, type, source_x, source_y)")
        assert.has_error(function()
            Handler.updateSpot({ photo_id = "914", index = 1, params = {} })
        end, "params must set at least one field")
        assert.has_error(function()
            Handler.updateSpot({ photo_id = "914", index = 0, params = { x = 0.1 } })
        end, "index must be a 1-based integer (from get_spots)")
        assert.has_error(function()
            Handler.updateSpot({ photo_id = "914", index = 9, params = { x = 0.1 } })
        end, "index out of range: the photo has 2 spot(s)")
        assert.has_error(function()
            Handler.updateSpot({ photo_id = "914", index = 1, params = { type = "magic" } })
        end, "params.type must be 'heal' or 'clone'")
    end)

    it("reports the fields Lightroom did not keep", function()
        local photo = photoWithSpots()
        photo.applyDevelopSettings = function() end -- the write is discarded
        local _, Handler = setup({ photos = { photo } })

        local r = Handler.updateSpot({
            photo_id = "914", index = 1, params = { x = 0.4 },
        })

        assert.is_false(r.success)
        assert.are.same({ "x" }, r.not_applied)
        assert.is_not_nil(r.warning:find("Lightroom did not keep: x", 1, true))
    end)
end)

describe("HandlerSpots.deleteSpot", function()
    it("deletes by index and reports the remaining spots", function()
        local photo = photoWithSpots()
        local _, Handler = setup({ photos = { photo } })

        local r = Handler.deleteSpot({ photo_id = "914", index = 1, confirm = true })

        assert.is_true(r.success)
        assert.are.equal(1, r.deleted_index)
        assert.are.equal(1, r.remaining)
        assert.are.equal(1, #r.spots)
        assert.are.equal("clone", r.spots[1].type)
    end)

    it("requires confirm and a valid index", function()
        local photo = photoWithSpots()
        local _, Handler = setup({ photos = { photo } })

        assert.has_error(function()
            Handler.deleteSpot({ photo_id = "914", index = 1 })
        end, "deleting a spot needs confirm=true")
        assert.has_error(function()
            Handler.deleteSpot({ photo_id = "914", index = 9, confirm = true })
        end, "index out of range: the photo has 2 spot(s)")
    end)

    it("says so when Lightroom keeps the spot", function()
        local photo = photoWithSpots()
        photo.applyDevelopSettings = function() end
        local _, Handler = setup({ photos = { photo } })

        local r = Handler.deleteSpot({ photo_id = "914", index = 1, confirm = true })

        assert.is_false(r.success)
        assert.are.equal(2, r.remaining)
        assert.is_not_nil(r.message:find("did not delete", 1, true))
    end)
end)
