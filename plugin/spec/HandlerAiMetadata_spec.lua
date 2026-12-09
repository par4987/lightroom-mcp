local helper = require 'spec_helper'

-- Private plug-in metadata: the fake photo keeps it in __props, and the batch
-- reader mirrors catalog:batchGetPropertyForPlugin.
local function withPluginProps(photo)
    photo.__props = {}
    photo.setPropertyForPlugin = function(_, _plugin, key, value)
        photo.__props[key] = value
    end
    return photo
end

local function setup(photos)
    _G._PLUGIN = { id = "com.lightroom.mcp" }
    local catalog = helper.fakeCatalog({ photos = photos or {} })
    catalog.batchGetPropertyForPlugin = function(_, list, _plugin, keys)
        local out = {}
        for _, photo in ipairs(list) do
            local fields = {}
            for _, key in ipairs(keys) do fields[key] = photo.__props and photo.__props[key] end
            out[photo] = fields
        end
        return out
    end
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrLogger = helper.defaultLrLogger(),
    })
    package.loaded.HandlerAiMetadata = nil
    return catalog, require 'HandlerAiMetadata'
end

describe("HandlerAiMetadata", function()
    it("stores a score and reason as private strings", function()
        local p1 = withPluginProps(helper.fakePhoto({ id = "1" }))
        local _, Handler = setup({ p1 })

        local r = Handler.setAiMetadata({ photo_ids = { "1" }, score = 87, reason = "sharp, best expression" })

        assert.is_true(r.success)
        assert.are.equal(1, r.updated)
        assert.are.equal("87", p1.__props.aiScore)
        assert.are.equal("sharp, best expression", p1.__props.aiReason)
    end)

    it("clears a field with an empty string and leaves omitted fields", function()
        local p1 = withPluginProps(helper.fakePhoto({ id = "1" }))
        local _, Handler = setup({ p1 })
        Handler.setAiMetadata({ photo_ids = { "1" }, score = 50, reason = "why" })

        Handler.setAiMetadata({ photo_ids = { "1" }, reason = "" })

        assert.are.equal("50", p1.__props.aiScore)
        assert.is_nil(p1.__props.aiReason)
    end)

    it("reads scores back as numbers and reports missing ids", function()
        local p1 = withPluginProps(helper.fakePhoto({ id = "1" }))
        local p2 = withPluginProps(helper.fakePhoto({ id = "2" }))
        local _, Handler = setup({ p1, p2 })
        Handler.setAiMetadata({ photo_ids = { "1" }, score = 12, reason = "soft" })

        local r = Handler.getAiMetadata({ photo_ids = { "1", "2", "ghost" } })

        assert.are.equal(2, #r.photos)
        assert.are.equal(12, r.photos[1].score)
        assert.are.equal("soft", r.photos[1].reason)
        assert.is_nil(r.photos[2].score)
        assert.is_nil(r.photos[2].reason)
        assert.are.same({ "ghost" }, r.missing)
    end)

    it("validates ids, score and reason", function()
        local _, Handler = setup({})
        assert.has_error(function()
            Handler.setAiMetadata({ photo_ids = {}, score = 1 })
        end, "photo_ids must contain between 1 and 1000 photo IDs or paths")
        assert.has_error(function()
            Handler.setAiMetadata({ photo_ids = { "1" } })
        end, "give at least one of score or reason")
        assert.has_error(function()
            Handler.setAiMetadata({ photo_ids = { "1" }, score = 101 })
        end, "score must be an integer between 0 and 100, or an empty string to clear")
        assert.has_error(function()
            Handler.setAiMetadata({ photo_ids = { "1" }, reason = string.rep("x", 1025) })
        end, "reason must contain at most 1024 characters")
        assert.has_error(function()
            Handler.getAiMetadata({ photo_ids = { true } })
        end, "photo_ids must contain photo IDs or paths")
    end)
end)
