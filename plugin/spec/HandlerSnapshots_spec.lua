local helper = require 'spec_helper'

local function setup(photos)
    local catalog = helper.fakeCatalog({ photos = photos or {} })
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrLogger = helper.defaultLrLogger(),
    })
    package.loaded.HandlerSnapshots = nil
    return catalog, require 'HandlerSnapshots'
end

describe("HandlerSnapshots", function()
    it("lists a photo's snapshots with the visible ids", function()
        local photo = helper.fakePhoto({ id = "914", __snapshots = { "antes", "despues" } })
        local _, Handler = setup({ photo })

        local r = Handler.list({ photo_id = "914" })

        assert.is_true(r.success)
        assert.are.equal(2, r.count)
        assert.are.equal("1", r.snapshots[1].id)
        assert.are.equal("antes", r.snapshots[1].name)
        assert.are.equal("2", r.snapshots[2].id)
    end)

    it("applies a snapshot by its visible id and counts changed settings", function()
        local photo = helper.fakePhoto({ id = "914", __snapshots = { "antes" } })
        local state = { Exposure2012 = 0.5, Contrast2012 = 10 }
        photo.getDevelopSettings = function()
            return { Exposure2012 = state.Exposure2012, Contrast2012 = state.Contrast2012 }
        end
        photo.applyDevelopSnapshot = function(_, id)
            assert.are.equal(1, id)
            state.Exposure2012 = 1.2
        end
        local catalog, Handler = setup({ photo })

        local r = Handler.apply({ photo_id = "914", snapshot_id = "1" })

        assert.is_true(r.success)
        assert.are.equal(1, r.settings_changed)
        assert.are.equal(1, catalog.getWriteAccessCount())
    end)

    it("deletes with the global id and verifies the snapshot is gone", function()
        local photo = helper.fakePhoto({ id = "914", __snapshots = { "antes", "despues" } })
        local _, Handler = setup({ photo })

        local r = Handler.delete({ photo_id = "914", snapshot_id = "1" })

        assert.is_true(r.success)
        assert.are.same({ "global-1" }, photo.__meta.__deletedSnapshots)
        assert.are.same({ "despues" }, photo.__meta.__snapshots)
    end)

    it("refuses to delete when the build does not expose id_global", function()
        -- Guessing the delete id would risk deleting the wrong snapshot.
        local photo = helper.fakePhoto({ id = "914" })
        photo.getDevelopSnapshots = function()
            return { { snapshotID = 1, name = "antes" } }
        end
        local _, Handler = setup({ photo })

        assert.has_error(function()
            Handler.delete({ photo_id = "914", snapshot_id = "1" })
        end, "does not expose the global snapshot id")
    end)

    it("reports an unknown snapshot and an unknown photo", function()
        local photo = helper.fakePhoto({ id = "914", __snapshots = { "antes" } })
        local _, Handler = setup({ photo })

        assert.has_error(function()
            Handler.apply({ photo_id = "914", snapshot_id = "99" })
        end, "Snapshot not found on this photo: 99")
        assert.has_error(function()
            Handler.list({ photo_id = "404" })
        end, "Photo not found: 404")
        assert.has_error(function() Handler.list({}) end, "photo_id must be a non-empty string")
    end)
end)
