local helper = require 'spec_helper'

-- The guard is tested against a photo whose develop settings are an ordinary
-- table, so a write that Lightroom would silently discard can be simulated by
-- corrupting the first stored copy.
local function validCorrections(exposure)
    return {
        {
            What = "Correction",
            CorrectionID = "corr-1",
            CorrectionName = "Test adjustment",
            CorrectionActive = true,
            CorrectionAmount = 1,
            LocalExposure2012 = exposure or 0.5,
            CorrectionMasks = {
                {
                    What = "Mask/Gradient",
                    MaskID = "mask-1",
                    ZeroX = 0,
                    ZeroY = 0,
                    FullX = 1,
                    FullY = 1,
                },
            },
        },
    }
end

local function setup(opts)
    opts = opts or {}
    helper.installImport({
        LrApplication = {
            versionTable = function()
                return opts.version or { major = 16, minor = 0 }
            end,
        },
        LrTasks = {
            sleep = function() end,
            pcall = function(fn, ...) return pcall(fn, ...) end,
        },
    })
    package.loaded.GuardedMaskWrite = nil
    local Guard = require 'GuardedMaskWrite'

    local state = {
        writes = 0,
        settings = { MaskGroupBasedCorrections = validCorrections(0.5), ProcessVersion = "15.4" },
    }
    local photo = {
        getDevelopSettings = function() return state.settings end,
        applyDevelopSettings = function(_, settings)
            state.writes = state.writes + 1
            local incoming = settings.MaskGroupBasedCorrections
            if opts.discardFirstWrite and state.writes == 1 and type(incoming) == "table" then
                -- Lightroom accepts the correction but drops the slider value.
                incoming = Guard.deepClone(incoming)
                incoming[1].LocalExposure2012 = nil
            end
            if opts.discardRestore and state.writes == 2 then
                -- The rollback write itself is not kept either.
                incoming = {}
            end
            state.settings.MaskGroupBasedCorrections = incoming
        end,
    }
    local catalog = {
        withWriteAccessDo = function(_, _, fn) fn() end,
    }
    return { guard = Guard, photo = photo, catalog = catalog, state = state }
end

describe('GuardedMaskWrite.validateEntries', function()
    it('accepts a valid correction with a gradient mask', function()
        local ctx = setup()
        local problems = ctx.guard.validateEntries(validCorrections(), "existing mask")
        assert.are.equal(0, #problems)
    end)

    it('rejects an entry that is not a Correction', function()
        local ctx = setup()
        local problems = ctx.guard.validateEntries({ { What = "Mask/Gradient" } }, "existing mask")
        assert.is_true(#problems > 0)
        assert.is_true(tostring(problems[1]):find("not a Correction", 1, true) ~= nil)
    end)

    it('rejects a known mask component with the wrong field type', function()
        local ctx = setup()
        local entries = validCorrections()
        entries[1].CorrectionMasks[1].ZeroX = "left"
        local problems = ctx.guard.validateEntries(entries, "existing mask")
        assert.is_true(#problems > 0)
        assert.is_true(tostring(problems[1]):find("ZeroX must be a number", 1, true) ~= nil)
    end)

    it('treats an unknown mask type as opaque instead of refusing to touch the photo', function()
        local ctx = setup()
        local entries = validCorrections()
        entries[1].CorrectionMasks[1].What = "Mask/BrandNewAdobeType"
        entries[1].CorrectionMasks[1].SomeNewField = 42
        assert.are.equal(0, #ctx.guard.validateEntries(entries, "existing mask"))
    end)
end)

describe('GuardedMaskWrite.compareEntries', function()
    it('ignores bookkeeping fields Lightroom rewrites', function()
        local ctx = setup()
        local expected = validCorrections()
        local actual = ctx.guard.deepClone(expected)
        actual[1].CorrectionID = "rewritten"
        actual[1].CorrectionMasks[1].MaskID = "rewritten"
        assert.are.equal(0, #ctx.guard.compareEntries(expected, actual))
    end)

    it('accepts a number list written in a different textual form', function()
        local ctx = setup()
        local expected = validCorrections()
        expected[1].CorrectionMasks[1].LumRange = "0 100"
        local actual = ctx.guard.deepClone(expected)
        actual[1].CorrectionMasks[1].LumRange = "0   100"
        assert.are.equal(0, #ctx.guard.compareEntries(expected, actual))
    end)

    it('catches a slider that changed on read back and a changed mask count', function()
        local ctx = setup()
        local expected = validCorrections()
        local actual = ctx.guard.deepClone(expected)
        actual[1].LocalExposure2012 = 0
        local problems = ctx.guard.compareEntries(expected, actual)
        assert.is_true(#problems > 0)
        assert.is_true(tostring(problems[1]):find("read back", 1, true) ~= nil)

        actual = ctx.guard.deepClone(expected)
        table.insert(actual[1].CorrectionMasks, { What = "Mask/Image" })
        assert.is_true(#ctx.guard.compareEntries(expected, actual) > 0)
    end)
end)

describe('GuardedMaskWrite version guards', function()
    it('preflight accepts 15.6 and 16.0 (including 16.0.1)', function()
        for _, version in ipairs({ { major = 15, minor = 6 }, { major = 16, minor = 0 } }) do
            local ctx = setup({ version = version })
            assert.are.equal(1, #ctx.guard.preflight(ctx.photo))
        end
    end)

    it('preflight refuses an untested Lightroom version before writing', function()
        local ctx = setup({ version = { major = 15, minor = 5 } })
        local ok, err = pcall(function() ctx.guard.preflight(ctx.photo) end)
        assert.is_false(ok)
        assert.is_true(tostring(err):find("15.5 is not a version", 1, true) ~= nil)
        assert.is_true(tostring(err):find("Nothing was changed", 1, true) ~= nil)
        assert.are.equal(0, ctx.state.writes)
    end)

    it('preflight refuses existing masks in an unrecognised format', function()
        local ctx = setup()
        ctx.state.settings.MaskGroupBasedCorrections = { { What = "Correction" } }
        local ok, err = pcall(function() ctx.guard.preflight(ctx.photo) end)
        assert.is_false(ok)
        assert.is_true(tostring(err):find("nothing was written", 1, true) ~= nil)
        assert.are.equal(0, ctx.state.writes)
    end)

    it('depth range masks stay available on 15.6 only', function()
        local old = setup({ version = { major = 15, minor = 6 } })
        assert.is_true(pcall(old.guard.requireDepthRangeVersion))
        local current = setup({ version = { major = 16, minor = 0 } })
        local ok, err = pcall(current.guard.requireDepthRangeVersion)
        assert.is_false(ok)
        assert.is_true(tostring(err):find("cannot tell whether the photo has a depth map", 1, true) ~= nil)
    end)
end)

describe('GuardedMaskWrite.apply', function()
    it('writes the proposed masks and returns the read-back entries', function()
        local ctx = setup()
        local result = ctx.guard.apply(ctx.catalog, ctx.photo, {
            description = "MCP Test",
            build = function(previous)
                previous[1].LocalExposure2012 = 0.75
                return previous
            end,
        })
        assert.are.equal(1, ctx.state.writes)
        assert.are.equal(0.75, ctx.state.settings.MaskGroupBasedCorrections[1].LocalExposure2012)
        assert.are.equal(0.5, result.previous[1].LocalExposure2012)
        assert.is_false(result.restored)
    end)

    it('validates the proposed change before any write', function()
        local ctx = setup()
        local ok, err = pcall(function()
            ctx.guard.apply(ctx.catalog, ctx.photo, {
                description = "MCP Test",
                build = function(previous)
                    previous[1].CorrectionMasks = {}
                    return previous
                end,
            })
        end)
        assert.is_false(ok)
        assert.is_true(tostring(err):find("nothing was written", 1, true) ~= nil)
        assert.are.equal(0, ctx.state.writes)
    end)

    it('restores the previous masks when Lightroom drops the write', function()
        local ctx = setup({ discardFirstWrite = true })
        local ok, err = pcall(function()
            ctx.guard.apply(ctx.catalog, ctx.photo, {
                description = "MCP Test",
                build = function(previous)
                    previous[1].LocalExposure2012 = 0.75
                    return previous
                end,
            })
        end)
        assert.is_false(ok)
        -- One failed write plus one restore.
        assert.are.equal(2, ctx.state.writes)
        assert.are.equal(0.5, ctx.state.settings.MaskGroupBasedCorrections[1].LocalExposure2012)
        assert.is_true(tostring(err):find("previous masks were restored", 1, true) ~= nil)
    end)

    it('says so honestly when the previous masks cannot be confirmed restored', function()
        local ctx = setup({ discardFirstWrite = true, discardRestore = true })
        local ok, err = pcall(function()
            ctx.guard.apply(ctx.catalog, ctx.photo, {
                description = "MCP Test",
                build = function(previous)
                    previous[1].LocalExposure2012 = 0.75
                    return previous
                end,
            })
        end)
        assert.is_false(ok)
        assert.is_true(tostring(err):find("could not be confirmed restored", 1, true) ~= nil)
        assert.is_true(tostring(err):find("check the photo's masks in Develop", 1, true) ~= nil)
    end)

    it('runs the recompute hook before reading back', function()
        local ctx = setup()
        local recomputed = 0
        ctx.guard.apply(ctx.catalog, ctx.photo, {
            description = "MCP Test",
            build = function(previous) return previous end,
            recompute = function() recomputed = recomputed + 1 end,
        })
        assert.are.equal(1, recomputed)
    end)
end)
