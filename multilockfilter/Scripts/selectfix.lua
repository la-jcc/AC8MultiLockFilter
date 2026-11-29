-- [general] part_selection_filter: when the game selects a part whose root is itself a
-- target candidate, select the root one game update later with the reflected
-- SelectTarget(true, root, broadcast) and check the next update whether it stayed. The game selects
-- on the target button's release inside native code, so the fix follows the change instead of the
-- button. Mode 2 additionally advances native selection when a root changes to its own rejected
-- part: one SelectTarget(true, nil, broadcast) per frame, with a bounded cycle and safe fallback.
-- The native advance semantics require in-game verification; mode 1 remains root-only.
local parts = dofile(MULTILOCK_SCRIPTS .. 'parts.lua')

return function(env, S, config)
    local log = env.log
    local F = {}
    local WINDOW, BURST, HOLD = 2, 4, 5
    local lastSel, pending, verify, frame, stamps, holdUntil, errors = nil, nil, nil, 0, {}, -1e9, 0
    local cycle
    local cycleLimit = config.cycleLimit or 8

    local function call(fn) local ok, v = pcall(fn); if ok then return v end end
    local function label(o) local f = S.info(o); return f and f.label or '-' end

    local function decide(tsc, sel)
        local root = S.root(sel)
        local rootId = root and S.id(root)
        if not rootId then return nil, nil, 'not_part' end
        if config.filter then
            if not config.filter.allows(root) then return root, rootId, 'keep_mainlock_filtered' end
            if not config.filter.rejectsTarget(sel) then return root, rootId, 'keep_category_allowed' end
        end
        local lists = S.lists(tsc)
        return root, rootId, lists.ok and parts.decide(rootId, lists.cand, lists.untarget) or 'keep_lists_unreadable'
    end
    local function advance(tsc, c)
        c.steps = c.steps + 1
        local ok, err = pcall(function() tsc:SelectTarget(true, nil, config.broadcast) end)
        local selected = call(function() return tsc:GetSelectedTarget() end)
        c.expected = S.id(selected)
        log(string.format('FIX cycle step %d/%d: selected %s', c.steps, cycleLimit, label(selected)))
        if not ok then
            errors = errors + 1
            c.failed = true
            log('FIX cycle error: ' .. tostring(err) .. (errors >= 3 and '; stopped for this sortie' or ''))
        end
    end
    local function resumeCycle(tsc, sel, selId)
        local c = cycle
        if selId ~= c.expected then cycle = nil; return false end -- external selection wins
        local _, _, decision = decide(tsc, sel)
        lastSel = selId
        if selId and decision ~= 'replace' then
            log(string.format('FIX cycle stopped after %d steps: %s (%s)', c.steps, label(sel), decision))
            cycle = nil
            return true
        end
        if not selId or c.failed or c.seen[selId] or c.steps >= cycleLimit then
            cycle = nil
            local lists = S.lists(tsc)
            if S.id(c.root) ~= c.rootId or not lists.ok or parts.decide(c.rootId, lists.cand, lists.untarget) ~= 'replace' then
                log('FIX cycle stopped: fallback root no longer targetable')
                return true
            end
            local from = label(sel)
            local ok, err = pcall(function() tsc:SelectTarget(true, c.root, config.broadcast) end)
            if ok then
                verify = {rootId = c.rootId, from = from, to = label(c.root), frame = frame}
                log(string.format('FIX cycle fallback after %d steps: repeated, unchanged or limit reached', c.steps))
            else
                errors = errors + 1
                log('FIX cycle fallback error: ' .. tostring(err))
            end
            return true
        end
        c.seen[selId] = true
        advance(tsc, c)
        return true
    end

    function F.tick(tsc, now)
        if errors >= 3 then return end
        frame = frame + 1
        local sel = call(function() return tsc:GetSelectedTarget() end)
        local selId = S.id(sel)
        if verify and frame > verify.frame then
            log(string.format('FIX %s %s -> %s (selected now %s)', selId == verify.rootId and 'confirmed' or 'unconfirmed',
                verify.from, verify.to, selId and label(sel) or 'none'))
            verify = nil
        end
        if cycle and resumeCycle(tsc, sel, selId) then return end
        if selId ~= lastSel then
            local previous = lastSel
            lastSel, pending = selId, nil
            local root, rootId, decision = decide(tsc, sel)
            if rootId then
                if decision == 'replace' then
                    pending = {root = root, rootId = rootId, from = selId, fromLabel = label(sel), due = frame + 1,
                        native = config.cycle and previous == rootId}
                else
                    log('FIX keep part ' .. label(sel) .. ': ' .. decision)
                end
            end
        end
        if not (pending and frame >= pending.due) then return end
        local p = pending
        pending = nil
        if selId ~= p.from or S.id(p.root) ~= p.rootId or now < holdUntil then return end
        local _, currentRootId, decision = decide(tsc, sel)
        if currentRootId ~= p.rootId or decision ~= 'replace' then return end
        local kept = {}
        for _, t in ipairs(stamps) do if now - t < WINDOW then kept[#kept + 1] = t end end
        stamps = kept
        if #stamps >= BURST then
            holdUntil, stamps = now + HOLD, {}
            log(string.format('FIX paused %g s: the game chose parts %d times in %g s', HOLD, BURST, WINDOW))
            return
        end
        stamps[#stamps + 1] = now
        if p.native then
            cycle = {root = p.root, rootId = p.rootId, steps = 0, seen = {[selId] = true}}
            advance(tsc, cycle)
            return
        end
        local ok, err = pcall(function() tsc:SelectTarget(true, p.root, config.broadcast) end)
        if ok then
            verify = {rootId = p.rootId, from = p.fromLabel, to = label(p.root), frame = frame}
        else
            errors = errors + 1
            log('FIX error: ' .. tostring(err) .. (errors >= 3 and '; stopped for this sortie' or ''))
        end
    end

    function F.reset()
        lastSel, pending, verify, frame, stamps, holdUntil, errors = nil, nil, nil, 0, {}, -1e9, 0
        cycle = nil
    end
    return F
end
