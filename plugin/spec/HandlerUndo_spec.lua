local helper = require 'spec_helper'

local function setup(opts)
    opts = opts or {}
    local state = { undos = 0, canUndo = opts.canUndo ~= false }
    helper.installImport({
        LrUndo = {
            canUndo = function() return state.canUndo end,
            undo = function()
                state.undos = state.undos + 1
                state.canUndo = opts.stillCanUndoAfter == true
            end,
        },
    })
    package.loaded.HandlerUndo = nil
    return state, require 'HandlerUndo'
end

describe("HandlerUndo.undoLastStep", function()
    it("requires confirm=true: the history is shared with the user", function()
        local state, Handler = setup()
        assert.has_error(function() Handler.undoLastStep({}) end,
            "confirm must be true: Lightroom undo history is shared with user actions")
        assert.has_error(function() Handler.undoLastStep({ confirm = false }) end,
            "confirm must be true: Lightroom undo history is shared with user actions")
        assert.are.equal(0, state.undos)
    end)

    it("undoes one step and reports whether more remain", function()
        local state, Handler = setup({ stillCanUndoAfter = true })

        local r = Handler.undoLastStep({ confirm = true })

        assert.is_true(r.undone)
        assert.is_true(r.can_undo)
        assert.are.equal(1, state.undos)
        assert.is_not_nil(r.message:find("check every recent edit", 1, true))
    end)

    it("does nothing when there is no history", function()
        local state, Handler = setup({ canUndo = false })

        local r = Handler.undoLastStep({ confirm = true })

        assert.is_false(r.undone)
        assert.is_false(r.can_undo)
        assert.are.equal(0, state.undos)
        assert.are.equal("Nothing to undo.", r.message)
    end)
end)
