-- Observe only wing slots the normal filter has verified empty. Refill attempts
-- survive a cancelled observation window or live INI reload for the same visible lock context.
return function(env, S, refill, ledger, searchSeconds)
    local W = {}
    local PERIOD = 0.25
    local session, nextSample = nil, -math.huge
    ledger = ledger or {}

    local function readContext(ctx)
        local ok, current = pcall(function()
            if ctx.pawn:IsSpecialWeaponArmed() ~= true then return end
            local capacity = ctx.tsc.MultiLockMaxTargets
            if type(capacity) ~= 'number' or capacity % 1 ~= 0 or capacity < 2 or capacity > 64 then return end
            local activator = ctx.pawn.PlayerWeaponActivator
            if not env.valid(activator) then return end
            local slot = activator.MultiLockActiveWeaponSlot
            if type(slot) ~= 'number' or slot % 1 ~= 0 or slot < 1 or slot > 3 then return end
            local equipped = activator.EquippedWeapons
            if not env.valid(equipped) then return end
            local configs = equipped.Configs
            local count = configs:GetArrayNum()
            if type(count) ~= 'number' or count < slot + 2 then return end
            local weapon = configs[slot + 2].WeaponClassDefaultObject
            local weaponId = S.id(weapon)
            if not weaponId then return end
            local ammo = activator:GetWeaponCount(slot + 1)
            if type(ammo) ~= 'number' or ammo % 1 ~= 0 or ammo < 1 then return end
            local selected = S.id(ctx.tsc:GetSelectedTarget())
            local selector = S.id(ctx.tsc)
            local pawn = S.id(ctx.pawn)
            if not selected or not selector or not pawn then return end
            return {slot = slot, ammo = ammo, weapon = weaponId, selected = selected, selector = selector,
                pawn = pawn, capacity = capacity}
        end)
        if ok then return current end
    end

    local function snapshot(ctx)
        if ctx.watchWeapon == nil then ctx.watchWeapon = readContext(ctx) or false end
        return ctx.watchWeapon
    end

    local function contextChange(previous, current)
        if not current then return 'multi-lock context unavailable' end
        for key, value in pairs(previous) do
            if current[key] ~= value then return key .. ' changed' end
        end
    end

    local function finish(reason)
        if session and next(session.pending) then
            env.log('SEEK WATCH end: ' .. reason .. '; samples=' .. session.samples)
            session.pending = {}
        end
        if session then session.closed = true end
    end

    function W.reset(reason)
        finish(reason)
        session = nil
    end

    -- Check the game's assignments before the ordinary filter can change those slots.
    function W.before(ctx, now, entries)
        if not session or session.closed then return end
        local expired
        for i, p in pairs(session.pending) do
            local e = entries[i]
            if now >= p.cleared + searchSeconds then
                session.pending[i] = nil
                expired = true
                env.log(string.format('SEEK WATCH expired %d: no alternate within %g s', i, searchSeconds))
            elseif not e or S.id(e.seeker) ~= p.seeker then W.reset('seeker changed'); return
            elseif e.id then
                local reason = contextChange(session.context, snapshot(ctx))
                if reason then W.reset(reason); return end
                session.pending[i] = nil
                env.log(string.format('SEEK WATCH occupied %d: %s', i, S.label(e.target)))
            end
        end
        if expired and not next(session.pending) then
            env.log('SEEK WATCH end: expired; samples=' .. session.samples)
        end
        if session.assigned then
            for i, p in pairs(session.assigned) do
                local e = entries[i]
                if now >= p.cleared + searchSeconds then session.assigned[i] = nil
                elseif not e or e.id ~= p.target or S.id(e.seeker) ~= p.seeker then
                    local reason = contextChange(session.context, snapshot(ctx))
                    if reason then W.reset(reason); return end
                    env.log(string.format('SEEK REFILL lost %d: %s', i, e and S.label(e.target) or '-'))
                    session.assigned[i] = nil
                end
            end
        end
    end

    function W.arm(ctx, e, from, cat, sub, rootId, now)
        local part = S.info(from)
        if not part or part.cat ~= 0 or part.sub ~= 36 then return end
        -- All qualifying clears in the same update share one weapon observation.
        local current = snapshot(ctx)
        if not current then W.reset('multi-lock context unavailable'); return end
        if session then
            local reason = contextChange(session.context, current)
            if reason then W.reset(reason) end
            if session and (session.closed or session.seen[e.i]) then return end
        end
        if refill then
            if not ledger.context or contextChange(ledger.context, current) then
                ledger.context, ledger.attempted = current, {}
            end
            if ledger.attempted[e.i] then return end
        end
        local seeker = S.id(e.seeker)
        if not seeker then return end
        if not session then
            session = {context = current, pending = {}, seen = {}, anchors = {}, samples = 0}
            if refill then session.assigned = {} end
        end
        if not next(session.pending) then nextSample = math.max(nextSample, now + PERIOD) end
        session.anchors[rootId] = true
        session.seen[e.i] = true
        session.pending[e.i] = {seeker = seeker, cat = cat, sub = sub, cleared = now}
        env.log(string.format('SEEK WATCH armed %d: special slot=%d, capacity=%d',
            e.i, current.slot, current.capacity))
    end

    function W.sample(ctx, now, accepts, allowWrite)
        if not session or not next(session.pending) or now < nextSample then return end
        nextSample = now + PERIOD
        local reason = contextChange(session.context, snapshot(ctx))
        if reason then W.reset(reason); return end
        local held = ctx:held()
        local continuing
        for id in pairs(session.anchors) do if held[id] and held[id] > 0 then continuing = true; break end end
        if not continuing then W.reset('no continuing body lock'); return end
        if not ctx:getView() then W.reset('aircraft position unavailable'); return end

        session.samples = session.samples + 1
        for i, e in ipairs(ctx:entries()) do
            local p = session.pending[i]
            if p and not e.id and now - p.cleared >= PERIOD then
                local c, r = ctx:cone(e)
                if not c then W.reset('seeker cone unavailable'); return end
                local target, why = ctx:bestAlternate(p.cat, p.sub, held, accepts, c, r)
                if why == 'candidate lists unreadable' then W.reset(why); return end
                if target then
                    local targetId = S.id(target)
                    if targetId then
                        session.pending[i] = nil
                        local waited = now - p.cleared
                        if refill then
                            if not allowWrite(now) then finish('seeker filter paused'); return end
                            -- Consume the attempt even if the slot changed or the write failed.
                            ledger.attempted[i] = true
                            local ok, why = ctx:fillEmpty(e, target, targetId)
                            if not ok then
                                env.log(string.format('SEEK REFILL skipped %d: %s', i, why))
                                finish('refill interrupted')
                                return
                            end
                            session.assigned[i] = {target = targetId, seeker = p.seeker, cleared = p.cleared}
                            env.log(string.format('SEEK REFILL assigned %d: %s after %.2f s', i, S.label(target), waited))
                        else
                            env.log(string.format('SEEK WATCH candidate %d: %s after %.2f s (read-only)',
                                i, S.label(target), waited))
                        end
                        -- Keep distinct candidates for other pending slots in this sample.
                        held[targetId] = 1
                    end
                end
            end
        end
    end

    return W
end
