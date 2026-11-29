-- Pure rules (no game calls): whether a target is a part of another game object, its root, and
-- whether a selected part should be replaced by its root. Callers pass readers so tests can mock them.
local P = {}
P.MAX_DEPTH = 4

-- parentOf(o) -> parent object or nil; id(o) -> address or nil.
-- Returns the top of the AttachedParentGameObject chain and its depth, or nil when o has no parent.
function P.root(o, parentOf, id)
    local self = id(o)
    if not self then return nil end
    local current, depth, seen = o, 0, {[self] = true}
    while depth < P.MAX_DEPTH do
        local parent = parentOf(current)
        local a = parent and id(parent)
        if not a or seen[a] then break end
        seen[a] = true
        current, depth = parent, depth + 1
    end
    if depth == 0 then return nil end
    return current, depth
end

-- What to do with a selected target whose root is rootId (nil: not a part).
-- candidates / untargetable are address sets read from the selection component.
-- A part stays when its root cannot be targeted (boss-type: parts first), so a mission never blocks.
function P.decide(rootId, candidates, untargetable)
    if not rootId then return 'not_part' end
    if untargetable[rootId] then return 'keep_root_untargetable' end
    if not candidates[rootId] then return 'keep_root_not_candidate' end
    return 'replace'
end

return P
