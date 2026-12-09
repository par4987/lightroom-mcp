local LrUndo = import 'LrUndo'

-- One step of Lightroom's SHARED undo history. It is shared with the person
-- using Lightroom and with other plug-ins, and Lightroom can merge several
-- recent plug-in writes (even across photos) into one step -- so the caller
-- must accept that an undo may take more than its own last edit with it.
-- confirm:true is required for exactly that reason.

local HandlerUndo = {}

function HandlerUndo.undoLastStep(params)
    if type(params) ~= "table" or params.confirm ~= true then
        error("confirm must be true: Lightroom undo history is shared with user actions")
    end

    local undone = false
    if LrUndo.canUndo() then
        LrUndo.undo()
        undone = true
    end
    return {
        undone = undone,
        can_undo = LrUndo.canUndo(),
        message = undone
            and "Lightroom can merge recent plug-in writes into one undo step, so check every recent edit."
            or "Nothing to undo.",
    }
end

return HandlerUndo
