-- Independent part-seeker policy; geometry, snapshots and verified writes are frame-local.
local parts = dofile(MULTILOCK_SCRIPTS .. 'parts.lua')

return function(env, S, config)
    local targeting = dofile(MULTILOCK_SCRIPTS .. 'targeting.lua')(env, S)
    local watch = config.watch
    local K = {}
    local WINDOW, BURST, HOLD = 2, 60, 5
    local stamps, holdUntil, errors, last, repeats, clearWith, told = {}, -1e9, 0, {}, 0, nil, {}
    local function call(fn) local ok, v = pcall(fn); if ok then return v end end
    local label = S.label
    local function eligible(pawn, tsc)
        if not config.weaponOnly then return true end
        if call(function() return pawn:IsSpecialWeaponArmed() end) ~= true then return false end
        local capacity = call(function() return tsc.MultiLockMaxTargets end)
        return type(capacity) == 'number' and capacity % 1 == 0 and capacity >= 2 and capacity <= 64
    end
    local function note(i, text)
        if last[i] == text then repeats = repeats + 1; return end
        last[i] = text
        env.log(text .. (repeats > 0 and string.format(' (%d repeats before)', repeats) or ''))
        repeats = 0
    end
    local function keep(e, decision)
        local old = last[e.i]
        if type(old) == 'table' and old.id == e.id and old.decision == decision then return end
        last[e.i] = {id = e.id, decision = decision}
        env.log(string.format('SEEK keep %d: %s (%s)', e.i, label(e.target), decision))
    end
    local function throttle(now)
        if stamps[1] and now - stamps[1] >= WINDOW then
            local kept = {}
            for _, t in ipairs(stamps) do if now - t < WINDOW then kept[#kept + 1] = t end end
            stamps = kept
        end
        if #stamps >= BURST then
            holdUntil, stamps = now + HOLD, {}
            env.log(string.format('SEEK paused %g s: %d changes in %g s', HOLD, BURST, WINDOW))
            return false
        end
        stamps[#stamps + 1] = now
        return true
    end
    function K.tick(pawn, tsc, now, ctx)
        if errors >= 3 or now < holdUntil or not eligible(pawn, tsc) then
            if watch then watch.reset('seeker filter idle') end
            return
        end
        ctx = ctx or targeting.frame(pawn, tsc)
        local entries = ctx:entries()
        if not entries then if watch then watch.reset('seekers unavailable') end; return end
        if watch then watch.before(ctx, now, entries) end
        local held, acceptCache
        local function accepts(o, id)
            acceptCache = acceptCache or {}
            if acceptCache[id] == nil then
                local root, rootId = ctx:root(o)
                local l = ctx:lists()
                local excluded = config.filter and select(2, config.filter.rejectsTarget(o))
                -- Preserve the part policy's existing alternate scope: same category AND
                -- subcategory, allowed root scope, no replaceable attached alternate.
                acceptCache[id] = not excluded and (not config.filter or config.filter.allows(root or o)) and
                    not (root and parts.decide(rootId, l.cand, l.untarget) == 'replace')
            end
            return acceptCache[id]
        end
        for _, e in ipairs(entries) do
            if e.id then
                local root, rootId, decision, why = ctx:part(e.target, config.filter)
                if root or decision == 'clear_excluded' then
                    if decision ~= 'replace' and decision ~= 'clear_excluded' then keep(e, decision)
                    else
                        if not throttle(now) then if watch then watch.reset('seeker filter paused') end; return end
                        local from, fromId = e.target, e.id
                        local target, model, alternateType
                        local mode = 'clear'
                        if decision == 'replace' then
                            held = held or ctx:held()
                            if (held[rootId] or 0) == 0 then target, mode = root, 'move'
                            else
                                local info = S.info(root)
                                if info and type(info.cat) == 'number' and type(info.sub) == 'number' then
                                    target, why, model = ctx:another(e, info.cat, info.sub, held, accepts)
                                    alternateType = info
                                end
                                if target then mode = 'retarget' end
                            end
                        end
                        if model and not told.model then
                            told.model = true
                            env.log(string.format('SEEK cone model does not hold: the game picked %s at cos %.3f, %.0f m; seeker cos %.3f, %.0f m. Seekers are emptied instead',
                                label(from), model[1], model[2]/100, model[3], model[4]/100))
                        end
                        local ok, way
                        if target then
                            local id = S.id(target)
                            ok = id ~= nil and ctx:write(e, target, id)
                        else ok, way = ctx:clear(e, clearWith) end
                        if not ok then
                            if watch then watch.reset('seeker correction failed') end
                            errors = errors + 1
                            env.log(string.format('SEEK %s %d failed%s', mode, e.i, errors >= 3 and '; stopped for this sortie' or ''))
                            return -- occupancy may have changed unexpectedly; retry from fresh reads next frame
                        end
                        if held then
                            held[fromId] = held[fromId] - 1
                            if e.id then held[e.id] = (held[e.id] or 0) + 1 end
                        end
                        if watch and alternateType and why == 'no free target in the cone' and not e.id then
                            watch.arm(ctx, e, from, alternateType.cat, alternateType.sub, rootId, now)
                        end
                        if way and not clearWith then clearWith = way; env.log('SEEK clear works with ' .. way) end
                        if mode == 'move' then note(e.i, string.format('SEEK move %d: %s -> %s', e.i, label(from), label(target)))
                        elseif mode == 'retarget' then
                            note(e.i, string.format('SEEK retarget %d: %s -> %s (root %s already held)', e.i, label(from), label(target), label(root)))
                        elseif decision == 'clear_excluded' then
                            note(e.i, string.format('SEEK clear %d: %s (excluded category; %s)', e.i, label(from), why))
                        else note(e.i, string.format('SEEK clear %d: %s (root %s already held%s)', e.i, label(from), label(root), why and ('; ' .. why) or '')) end
                    end
                end
            end
        end
        if watch then watch.sample(ctx, now, accepts, throttle) end
    end
    function K.reset()
        stamps, holdUntil, errors, last, repeats, told = {}, -1e9, 0, {}, 0, {}
        if watch then watch.reset('sortie changed') end
    end
    return K
end
