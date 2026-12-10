local helper = require 'spec_helper'

local function setup(opts)
    opts = opts or {}
    local catalog = helper.fakeCatalog(opts)
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrLogger = helper.defaultLrLogger(),
        LrTasks = { sleep = function() end, pcall = function(fn, ...) return pcall(fn, ...) end },
    })
    package.loaded.HandlerCollections = nil
    return catalog, require 'HandlerCollections'
end

describe("HandlerCollections.listCollections", function()
    it("lists top-level collections", function()
        local _, Handler = setup({
            collections = {
                helper.fakeCollection("Trip", { 1, 2, 3 }),
                helper.fakeCollection("Family", { 1 }),
            },
        })
        local r = Handler.listCollections({})
        assert.are.equal(2, r.count)
        assert.are.equal("Trip", r.collections[1].name)
        assert.are.equal(3, r.collections[1].photoCount)
        assert.is_false(r.has_more)
    end)

    it("caps and paginates", function()
        local cols = {}
        for i = 1, 150 do
            table.insert(cols, helper.fakeCollection("c" .. i, {}))
        end
        local _, Handler = setup({ collections = cols })

        local r1 = Handler.listCollections({})
        assert.are.equal(150, r1.count)
        assert.are.equal(100, #r1.collections)
        assert.is_true(r1.has_more)

        local r2 = Handler.listCollections({ limit = 50, offset = 100 })
        assert.are.equal(150, r2.count)
        assert.are.equal(50, #r2.collections)
        assert.are.equal("c101", r2.collections[1].name)
        assert.is_false(r2.has_more)
    end)

    it("descends into collection sets and prefixes names", function()
        local nested = helper.fakeCollection("Inside", {})
        local outerSet = {
            getName = function() return "Outer" end,
            getChildCollections = function() return { nested } end,
            getChildCollectionSets = function() return {} end,
        }
        local _, Handler = setup({ collectionSets = { outerSet } })
        local r = Handler.listCollections({})
        assert.are.equal(1, r.count)
        assert.are.equal("Outer / Inside", r.collections[1].name)
        assert.are.equal("Outer", r.collections[1].parent)
    end)
end)

describe("HandlerCollections.createCollection", function()
    it("creates a collection with the given name", function()
        local catalog, Handler = setup({})
        local r = Handler.createCollection({ name = "New Album" })
        assert.is_true(r.success)
        local created = catalog.getCreatedCollections()
        assert.are.equal(1, #created)
        assert.are.equal("New Album", created[1].getName())
    end)

    it("errors without name", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.createCollection({}) end)
    end)

    it("rejects an empty or whitespace-only name", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.createCollection({ name = "" }) end, "name is required")
        assert.has_error(function() Handler.createCollection({ name = "   " }) end, "name is required")
    end)

    it("rejects a duplicate name that would make lookup ambiguous", function()
        local existing = helper.fakeCollection("Album", {})
        local catalog, Handler = setup({ collections = { existing } })

        assert.has_error(
            function() Handler.createCollection({ name = "Album" }) end,
            "Collection already exists: Album")
        assert.is_nil(catalog.getCreatedCollections()[1])
    end)
end)

describe("HandlerCollections.addToCollection", function()
    it("adds matching photos to the named collection", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg" })
        local target = helper.fakeCollection("Target", {})
        local _, Handler = setup({ photos = { p1, p2 }, collections = { target } })

        local r = Handler.addToCollection({
            collection_name = "Target",
            photo_ids = { "1", "2" },
        })

        assert.is_true(r.success)
        assert.are.equal(2, r.added)
        assert.are.equal(2, #target.getAddedPhotos())
    end)

    it("errors when collection not found", function()
        local _, Handler = setup({})
        assert.has_error(function()
            Handler.addToCollection({ collection_name = "Nope", photo_ids = { "1" } })
        end)
    end)

    it("reports ids that matched no photo", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local target = helper.fakeCollection("Target", {})
        local _, Handler = setup({ photos = { p1 }, collections = { target } })

        local r = Handler.addToCollection({
            collection_name = "Target",
            photo_ids = { "1", "ghost" },
        })

        assert.are.equal(1, r.added)
        assert.are.same({ "ghost" }, r.missing)
        assert.is_not_nil(r.message:find("1 ids not found", 1, true))
    end)

    it("errors without required args", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.addToCollection({ photo_ids = { "1" } }) end)
        assert.has_error(function() Handler.addToCollection({ collection_name = "X" }) end)
    end)
end)

describe("HandlerCollections.createCollectionSet", function()
    it("creates a top-level set and verifies its name", function()
        local catalog, Handler = setup({})
        local r = Handler.createCollectionSet({ name = "Eventos 2026" })
        assert.is_true(r.success)
        assert.are.equal("Eventos 2026", r.verified_name)
        assert.is_nil(r.parent)
        assert.are.equal(1, #catalog.getCreatedCollectionSets())
    end)

    it("nests inside a parent set when given", function()
        local parent = helper.fakeCollectionSet("Por año", {})
        local catalog, Handler = setup({ collectionSets = { parent } })

        local r = Handler.createCollectionSet({ name = "2026", parent_set_name = "Por año" })

        assert.is_true(r.success)
        assert.are.equal("Por año", r.parent)
        local created = catalog.getCreatedCollectionSets()[1]
        assert.are.equal(parent, created.getParent())
    end)

    it("errors on missing name or unknown parent", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.createCollectionSet({}) end, "name is required")
        assert.has_error(function()
            Handler.createCollectionSet({ name = "2026", parent_set_name = "no existe" })
        end, "Parent collection set not found: no existe")
    end)
end)

describe("HandlerCollections.removeFromCollection", function()
    it("removes members, reports non-members and missing ids", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg" })
        local coll = helper.fakeCollection("Viaje", { p1 })
        local _, Handler = setup({ photos = { p1, p2 }, collections = { coll } })

        local r = Handler.removeFromCollection({
            collection_name = "Viaje", photo_ids = { "1", "2", "ghost" },
        })

        assert.is_true(r.success)
        assert.are.equal(1, r.removed)
        assert.are.same({ "2" }, r.not_in_collection)
        assert.are.same({ "ghost" }, r.missing)
        assert.are.equal(0, #coll:getPhotos())
    end)

    it("fails honestly when Lightroom keeps the photo in the collection", function()
        -- Measured shape of a refused removal: removePhotos does nothing and
        -- the membership read still lists the photo after the gate.
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local coll = helper.fakeCollection("Viaje", { p1 })
        coll.removePhotos = function() end
        local _, Handler = setup({ photos = { p1 }, collections = { coll } })

        assert.has_error(function()
            Handler.removeFromCollection({ collection_name = "Viaje", photo_ids = { "1" } })
        end, "Lightroom kept 1 photo(s) in the collection")
    end)

    it("refuses a smart collection: its rules decide membership", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local smart = helper.fakeCollection("Best", { p1 }, { smart = true })
        local _, Handler = setup({ photos = { p1 }, collections = { smart } })

        assert.has_error(function()
            Handler.removeFromCollection({ collection_name = "Best", photo_ids = { "1" } })
        end, "Cannot remove photos from a smart collection: its rules decide membership")
        assert.are.equal(1, #smart:getPhotos())
    end)

    it("validates inputs and an unknown collection", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.removeFromCollection({ photo_ids = { "1" } }) end,
            "collection_name is required")
        assert.has_error(function() Handler.removeFromCollection({ collection_name = "X" }) end,
            "photo_ids is required")
        assert.has_error(function()
            Handler.removeFromCollection({ collection_name = "X", photo_ids = { "1" } })
        end, "Collection not found: X")
    end)
end)

describe("HandlerCollections.deleteCollection", function()
    it("deletes the collection and reports how many photos it held", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local collections = {}
        local target
        target = helper.fakeCollection("Borrar", { p1 }, {
            onDelete = function()
                for i, coll in ipairs(collections) do
                    if coll == target then table.remove(collections, i) end
                end
            end,
        })
        collections[1] = target
        local _, Handler = setup({ collections = collections })

        local r = Handler.deleteCollection({ collection_name = "Borrar" })

        assert.is_true(r.success)
        assert.are.equal(1, r.photo_count)
        assert.are.equal(0, #collections)
        assert.is_not_nil(r.message:find("stay in the catalog", 1, true))
    end)

    it("errors when the collection does not exist", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.deleteCollection({ collection_name = "Nada" }) end,
            "Collection not found: Nada")
    end)
end)

describe("HandlerCollections.organizeCollection", function()
    -- The fake photo records keyword adds in __addedKeywords; this collection
    -- tool verifies by reading keywords back, so the mock has to store them.
    local function keywordAware(photo)
        photo.addKeyword = function(_, keyword)
            photo.__meta.keywords = photo.__meta.keywords or {}
            table.insert(photo.__meta.keywords, keyword)
        end
        return photo
    end

    local function album()
        local p1 = keywordAware(helper.fakePhoto({ id = "1", path = "/a.jpg" }))
        local p2 = keywordAware(helper.fakePhoto({
            id = "2", path = "/b.jpg",
            keywords = { { getName = function() return "viejo" end } },
        }))
        local coll = helper.fakeCollection("Boda", { p1, p2 })
        return coll, p1, p2
    end

    it("rates, flags, labels and tags every photo of the collection", function()
        local coll, p1, p2 = album()
        local _, Handler = setup({ collections = { coll } })

        local r = Handler.organizeCollection({
            collection_name = "Boda",
            rating = 5,
            flag = "pick",
            color_label = "red",
            add_keywords = { "cliente" },
            remove_keywords = { "viejo" },
        })

        assert.is_true(r.success)
        assert.are.equal(2, r.total)
        assert.are.equal(2, r.verified)
        for _, photo in ipairs({ p1, p2 }) do
            assert.are.equal(5, photo.__meta.rating)
            assert.are.equal(1, photo.__meta.pickStatus)
            assert.are.equal("Red", photo.__meta.label)
        end
        local names = {}
        for _, keyword in ipairs(p2.__meta.keywords) do names[#names + 1] = keyword:getName() end
        table.sort(names)
        assert.are.same({ "cliente" }, names)
    end)

    it("clears a rating and a label with 0 / none", function()
        local p1 = helper.fakePhoto({ id = "1", rating = 4, label = "Red", colorNameForLabel = "Red" })
        local _, Handler = setup({ collections = { helper.fakeCollection("X", { p1 }) } })

        local r = Handler.organizeCollection({ collection_name = "X", rating = 0, color_label = "none" })

        assert.is_true(r.success)
        assert.is_nil(p1.__meta.rating)
        assert.is_nil(p1.__meta.label)
    end)

    it("reports the photos and fields Lightroom did not keep", function()
        local p1 = helper.fakePhoto({ id = "1" })
        p1.setRawMetadata = function() end -- the write is discarded
        local _, Handler = setup({ collections = { helper.fakeCollection("X", { p1 }) } })

        local r = Handler.organizeCollection({ collection_name = "X", rating = 3 })

        assert.is_false(r.success)
        assert.are.equal(1, #r.mismatches)
        assert.are.equal("1", r.mismatches[1].id)
        assert.are.same({ "rating" }, r.mismatches[1].fields)
        assert.is_not_nil(r.warning:find("did not keep", 1, true))
    end)

    it("validates the collection, the operation and the values", function()
        local _, Handler = setup({ collections = { helper.fakeCollection("X", {}) } })
        assert.has_error(function()
            Handler.organizeCollection({})
        end, "collection_name is required")
        assert.has_error(function()
            Handler.organizeCollection({ collection_name = "X" })
        end, "give at least one of rating, flag, color_label, add_keywords or remove_keywords")
        assert.has_error(function()
            Handler.organizeCollection({ collection_name = "X", rating = 6 })
        end, "rating must be an integer between 0 and 5")
        assert.has_error(function()
            Handler.organizeCollection({ collection_name = "X", flag = "maybe" })
        end, "flag must be 'pick', 'reject' or 'none'")
        assert.has_error(function()
            Handler.organizeCollection({ collection_name = "X", color_label = "pink" })
        end, "color_label must be one of: red, yellow, green, blue, purple, none")
        assert.has_error(function()
            Handler.organizeCollection({ collection_name = "Nope", rating = 1 })
        end, "Collection not found: Nope")
    end)
end)

describe("HandlerCollections smart collection rules", function()
    local function smartCollection()
        return helper.fakeCollection("Best", {}, {
            smart = true,
            searchDesc = {
                combine = "union",
                { criteria = "rating", operation = ">=", value = 4 },
                { criteria = "keywords", operation = "all", value = "boda" },
            },
        })
    end

    it("reads the rules back", function()
        local _, Handler = setup({ collections = { smartCollection() } })

        local r = Handler.getSmartCollection({ collection_name = "Best" })

        assert.is_true(r.success)
        assert.are.equal("union", r.smart.combine)
        assert.are.equal(2, #r.smart.rules)
        assert.are.equal("rating", r.smart.rules[1].criteria)
        assert.are.equal(4, r.smart.rules[1].value)
    end)

    it("replaces the rules and renames", function()
        local coll = smartCollection()
        local _, Handler = setup({ collections = { coll } })

        local r = Handler.updateSmartCollection({
            collection_name = "Best",
            new_name = "Mejores",
            combine = "intersect",
            rules = { { criteria = "rating", operation = "==", value = 5 } },
        })

        assert.is_true(r.success)
        assert.are.equal("Mejores", r.verified.name)
        assert.are.equal("intersect", r.verified.combine)
        assert.are.equal(1, #r.verified.rules)
        assert.are.equal(5, r.verified.rules[1].value)
        assert.are.equal("Mejores", coll:getName())
    end)

    it("rejects a non-smart collection, missing arguments and bad rules", function()
        local _, Handler = setup({ collections = { helper.fakeCollection("Normal", {}) } })

        assert.has_error(function()
            Handler.getSmartCollection({ collection_name = "Normal" })
        end, "Not a smart collection: Normal")
        assert.has_error(function()
            Handler.updateSmartCollection({ collection_name = "Normal" })
        end, "give new_name and/or rules")
        assert.has_error(function()
            Handler.updateSmartCollection({ collection_name = "Normal", rules = {} })
        end, "rules is required (at least one)")
        assert.has_error(function()
            Handler.getSmartCollection({})
        end, "collection_name is required")
    end)
end)

describe("HandlerCollections.getCollectionPhotos", function()
    it("lists photos of a top-level collection with pagination", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", fileName = "a.jpg", rating = 4 })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg", fileName = "b.jpg" })
        local _, Handler = setup({
            collections = { helper.fakeCollection("Boda", { p1, p2 }) },
        })

        local r = Handler.getCollectionPhotos({ collection_name = "Boda", limit = 1 })

        assert.is_true(r.success)
        assert.are.equal(2, r.count)
        assert.are.equal(1, #r.photos)
        assert.are.equal("1", r.photos[1].id)
        assert.is_true(r.has_more)
    end)

    it("finds collections nested in sets", function()
        local p1 = helper.fakePhoto({ id = "9", path = "/x.jpg", fileName = "x.jpg" })
        local nested = helper.fakeCollection("Seleccionadas", { p1 })
        local _, Handler = setup({
            collectionSets = { helper.fakeCollectionSet("Clientes", { nested }) },
        })

        local r = Handler.getCollectionPhotos({ collection_name = "Seleccionadas" })

        assert.is_true(r.success)
        assert.are.equal(1, r.count)
        assert.are.equal("9", r.photos[1].id)
    end)

    it("includes the path by default and can omit it", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", fileName = "a.jpg" })
        local _, Handler = setup({ collections = { helper.fakeCollection("Boda", { p1 }) } })

        local withPath = Handler.getCollectionPhotos({ collection_name = "Boda" })
        assert.are.equal("/a.jpg", withPath.photos[1].path)

        local without = Handler.getCollectionPhotos({ collection_name = "Boda", include_path = false })
        assert.is_nil(without.photos[1].path)
        assert.are.equal("a.jpg", without.photos[1].filename)
    end)

    it("errors when the collection does not exist", function()
        local _, Handler = setup({})
        assert.has_error(function()
            Handler.getCollectionPhotos({ collection_name = "No está" })
        end, "Collection not found: No está")
        assert.has_error(function()
            Handler.getCollectionPhotos({})
        end, "collection_name is required")
    end)

    it("accepts the prefixed path list_collections displays", function()
        -- listCollections shows "Clientes / Seleccionadas"; the lookup used to
        -- compare bare getName() only, so the name the caller had just read
        -- from list_collections failed with "Collection not found".
        local p1 = helper.fakePhoto({ id = "9", path = "/x.jpg", fileName = "x.jpg" })
        local nested = helper.fakeCollection("Seleccionadas", { p1 })
        local _, Handler = setup({
            collectionSets = { helper.fakeCollectionSet("Clientes", { nested }) },
        })

        local listed = Handler.listCollections({})
        assert.are.equal("Clientes / Seleccionadas", listed.collections[1].name)

        local r = Handler.getCollectionPhotos({
            collection_name = "Clientes / Seleccionadas",
        })

        assert.is_true(r.success)
        assert.are.equal(1, r.count)
    end)

    it("refuses to guess when a bare name matches in two sets", function()
        local _, Handler = setup({
            collectionSets = {
                helper.fakeCollectionSet("Norte", { helper.fakeCollection("Viajes", {}) }),
                helper.fakeCollectionSet("Sur", { helper.fakeCollection("Viajes", {}) }),
            },
        })

        assert.has_error(function()
            Handler.getCollectionPhotos({ collection_name = "Viajes" })
        end, "Collection name is ambiguous: 'Viajes' matches Norte / Viajes, "
            .. "Sur / Viajes. Use the full path as shown by list_collections.")

        local r = Handler.getCollectionPhotos({ collection_name = "Sur / Viajes" })
        assert.is_true(r.success)
    end)
end)
