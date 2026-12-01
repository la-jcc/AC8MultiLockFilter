-- Behavioral and engine-read-count regressions for selection cycling and composed seeker policies.
return function(H)
    local world, newEnv, obj, tarray, check, has = H.world, H.newEnv, H.obj, H.tarray, H.check, H.has
    local function scenario()
        local w = world()
        local env, lines = newEnv()
        local S = dofile(MULTILOCK_SCRIPTS .. 'state.lua')(env)
        local T = dofile(MULTILOCK_SCRIPTS .. 'targeting.lua')(env, S)
        local filter = assert(dofile(MULTILOCK_SCRIPTS .. 'targetfilter.lua').new('', '', S, '1/9,1/1', ''))
        w.reads = {}
        local function at(o, x, y)
            function o.K2_GetActorLocation()
                w.reads[o] = (w.reads[o] or 0) + 1
                return {X = x, Y = y, Z = 0}
            end
            return o
        end
        at(w.pawn, 0, 0); at(w.bomber, 100000, 0)
        at(w.turret1, 100000, 100); at(w.turret2, 100000, 200); at(w.fighter, 100000, 5000)
        w.pawn.PlaneBodyMesh = obj('Mesh')
        function w.pawn.PlaneBodyMesh.GetForwardVector() return {X = 1, Y = 0, Z = 0} end
        for _, s in ipairs(w.seekers) do s.MultiLockSeekerAngleCos, s.MultiLockSeekerRange = math.cos(math.rad(20)), 200000 end
        w.special, w.tsc.MultiLockMaxTargets = true, 4
        w.weapon = obj('Weapon', {bMultipleLockOn = true, MultipleLockOnMaxNum = 2, WeaponID = 9})
        w.pawn.PlayerWeaponActivator = obj('Activator', {
            EquippedWeapons = obj('Equipped', {Configs = {{}, {WeaponClassDefaultObject = w.weapon}}})})
        w.at = at
        w.S, w.T, w.filter, w.env, w.lines = S, T, filter, env, lines
        w.seek = dofile(MULTILOCK_SCRIPTS .. 'seekerfix.lua')(env, S, {filter = filter, weaponOnly = true})
        function w.tick(now, part)
            local ctx = T.frame(w.pawn, w.tsc)
            if part then w.seek.tick(w.pawn, w.tsc, now, ctx) end
            return ctx
        end
        return w
    end

    -- Several part seekers need alternate searches: all frame-local engine reads are reused.
    do
        local w = scenario()
        local b2 = w.at(obj('Bomber2', {GameObjectCategory = 1, GameObjectSubCategory = 9}), 100000, 10000)
        local b3 = w.at(obj('Bomber3', {GameObjectCategory = 1, GameObjectSubCategory = 9}), 100000, 20000)
        w.tsc.TargetCandidates = tarray({w.bomber, w.turret1, w.turret2, w.fighter, b2, b3})
        local listReads, seekerReads = 0, 0
        local unrelatedAddressReads, address = 0, w.fighter.GetAddress
        function w.fighter:GetAddress()
            unrelatedAddressReads = unrelatedAddressReads + 1
            return address(self)
        end
        local listEach, seekerEach = w.tsc.TargetCandidates.ForEach, w.tsc.LockonSeekers.ForEach
        function w.tsc.TargetCandidates:ForEach(fn) listReads = listReads + 1; return listEach(self, fn) end
        function w.tsc.LockonSeekers:ForEach(fn) seekerReads = seekerReads + 1; return seekerEach(self, fn) end
        w.seekers[1].LockonTarget, w.seekers[2].LockonTarget, w.seekers[3].LockonTarget = w.bomber, w.turret1, w.turret2
        local ctx = w.tick(0, true)
        check(w.seekers[2].LockonTarget == b2 and w.seekers[3].LockonTarget == b3,
            'parts: two part seekers take distinct free bombers of the same subtype')
        check(listReads == 1 and seekerReads == 1, 'performance: part filter enumerates candidates and seekers once per frame')
        check(unrelatedAddressReads == 2 and w.reads[w.fighter] == nil,
            'performance: an unrelated candidate is read for the list and classification once, even with two alternate searches')
        check(w.reads[w.pawn] == 1 and w.reads[b3] == 1 and w.reads[w.turret1] == 1 and w.reads[w.bomber] == nil,
            'performance: searches reuse aircraft and candidate geometry within a frame')
        local unique = true
        for _, count in pairs(ctx:held()) do if count > 1 then unique = false end end
        check(unique, 'parts: verified writes leave no duplicate occupancy')
        w.seekers[2].LockonTarget, w.seekers[3].LockonTarget = w.turret1, nil
        w.seekers[4].LockonTarget = nil
        w.tick(1, true)
        check(w.reads[w.pawn] == 2, 'performance: geometry expires at the next frame')
    end
    do
        local w = scenario()
        w.seekers[1].LockonTarget = w.turret1
        w.filter = assert(dofile(MULTILOCK_SCRIPTS .. 'targetfilter.lua').new('', '', w.S, '', '0/36'))
        w.seek = dofile(MULTILOCK_SCRIPTS .. 'seekerfix.lua')(w.env, w.S, {filter = w.filter})
        local reads, readLists = 0, w.S.lists
        local roots, root = 0, w.S.root
        function w.S.root(o) roots = roots + 1; return root(o) end
        function w.S.lists(tsc) reads = reads + 1; return readLists(tsc) end
        w.seekers[2].LockonTarget = w.bomber
        local ctx = w.T.frame(w.pawn, w.tsc)
        function ctx:held() error('ordinary locks do not need an occupancy map') end
        function ctx:another() error('ordinary locks do not need an alternate') end
        function ctx:write() error('ordinary locks must not be rewritten') end
        w.seek.tick(w.pawn, w.tsc, 0, ctx)
        check(roots == 0 and reads == 0 and w.reads[w.pawn] == nil,
            'performance: allowed targets read neither parent chains, candidate lists nor geometry')
    end
    do
        local w = scenario()
        local s, oldIndex = w.seekers[2], getmetatable(w.seekers[2]).__index
        local actual, writes = w.turret1, 0
        setmetatable(s, {__index = function(_, k)
            if k == 'LockonTarget' then return actual end
            return oldIndex[k]
        end, __newindex = function(o, k, value)
            if k ~= 'LockonTarget' then rawset(o, k, value); return end
            writes = writes + 1
            actual = value
            error('setter failed after clearing')
        end})
        w.seekers[1].LockonTarget = w.bomber
        local previousCreate = CreateInvalidObject
        local fallbacks = 0
        CreateInvalidObject = function() fallbacks = fallbacks + 1; return obj('Fallback') end
        w.tick(0, true)
        CreateInvalidObject = previousCreate
        check(writes == 1 and fallbacks == 0 and actual == nil and has(w.lines, 'SEEK clear 2:') and not has(w.lines, 'works with'),
            'clear: a verified empty seeker does not need a fallback write, even after a setter error')
    end
    do
        local w = scenario()
        local reads, enumerate = 0, w.tsc.LockonSeekers.ForEach
        function w.tsc.LockonSeekers:ForEach(fn) reads = reads + 1; return enumerate(self, fn) end
        w.special = false
        w.seek.tick(w.pawn, w.tsc, 0)
        w.special, w.tsc.MultiLockMaxTargets = true, 1
        w.seek.tick(w.pawn, w.tsc, 0.01)
        check(reads == 0, 'performance: ordinary and single-lock weapons do not read seekers')
    end
    do
        local w = scenario()
        local b1 = obj('BP_OP0008_b01b_CP_MS28_C_1', {GameObjectCategory = 1, GameObjectSubCategory = 9})
        local tu95 = obj('BP_OP0011_tu95_CP_MS28_C_1', {GameObjectCategory = 1, GameObjectSubCategory = 9})
        local right = obj('B1RightWing', {GameObjectCategory = 0, GameObjectSubCategory = 36, AttachedParentGameObject = b1})
        local left = obj('TU95LeftWing', {GameObjectCategory = 0, GameObjectSubCategory = 36, AttachedParentGameObject = tu95})
        local filter = assert(dofile(MULTILOCK_SCRIPTS .. 'targetfilter.lua').new('', '', w.S, '', '0/36'))
        local seek = dofile(MULTILOCK_SCRIPTS .. 'seekerfix.lua')(w.env, w.S, {filter = filter, weaponOnly = true})
        w.seekers[1].LockonTarget, w.seekers[2].LockonTarget = right, left
        w.tsc.TargetCandidates = tarray({right, left, b1})
        seek.tick(w.pawn, w.tsc, 0)
        check(w.seekers[1].LockonTarget == b1 and w.seekers[2].LockonTarget == nil and
            has(w.lines, 'excluded category; keep_root_not_candidate'),
            'bombers: move a B-1 wing to its root and clear an excluded TU-95 wing with an unavailable root')
        local logged = #w.lines
        seek.tick(w.pawn, w.tsc, 0.01)
        check(#w.lines == logged, 'bombers: steady native assignments trigger no further corrections')
        w.seekers[2].LockonTarget = left
        w.tsc.TargetCandidates = tarray({right, left, b1, tu95})
        seek.tick(w.pawn, w.tsc, 0.02)
        check(w.seekers[2].LockonTarget == tu95, 'bombers: TU-95 wing moves once its root becomes a candidate')
        w.seekers[1].LockonTarget, w.seekers[2].LockonTarget = right, left
        right.AttachedParentGameObject = nil
        w.S.reset()
        w.tsc.UnTargetableCandidates = tarray({tu95})
        seek.tick(w.pawn, w.tsc, 0.03)
        check(w.seekers[1].LockonTarget == nil and w.seekers[2].LockonTarget == nil and
            has(w.lines, 'excluded category; main body unavailable') and has(w.lines, 'excluded category; keep_root_untargetable'),
            'bombers: exclusions clear parentless wings and wings with untargetable roots')
    end

    -- Failure and cone boundaries must not corrupt subsequent occupancy or share seeker cones.
    do
        local w = scenario()
        local s = w.seekers[1]
        local actual, oldIndex = w.turret1, getmetatable(s).__index
        setmetatable(s, {__index = function(_, k) if k == 'LockonTarget' then return actual end; return oldIndex[k] end,
            __newindex = function(o, k, value)
                if k == 'LockonTarget' then actual = value == w.bomber and w.fighter or value else rawset(o, k, value) end
            end})
        local ctx = w.tick(0, true)
        check(has(w.lines, 'SEEK move 1 failed') and ctx:held()[w.S.id(w.fighter)] == 1 and not ctx:held()[w.S.id(w.bomber)],
            'failure: unexpected write readback refreshes snapshot without reserving intended root')
    end
    do
        local w = scenario()
        local s, oldIndex = w.seekers[1], getmetatable(w.seekers[1]).__index
        setmetatable(s, {__index = function(_, k)
            if k == 'LockonTarget' then error('unreadable target') end
            return oldIndex[k]
        end})
        w.seekers[2].LockonTarget = w.turret1
        w.tick(0, true)
        check(w.seekers[2].LockonTarget == w.turret1 and #w.lines == 0,
            'failure: unreadable seeker cannot make a root look vacant')
    end
    do
        local w = scenario()
        local s, oldIndex = w.seekers[2], getmetatable(w.seekers[2]).__index
        local writes = 0
        setmetatable(s, {__index = function(_, k)
            if k == 'LockonTarget' then
                if writes > 0 then error('unreadable readback') end
                return w.turret1
            end
            return oldIndex[k]
        end, __newindex = function(o, k, value)
            if k == 'LockonTarget' then writes = writes + 1 else rawset(o, k, value) end
        end})
        w.seekers[1].LockonTarget = w.bomber
        local ctx = w.tick(0, true)
        check(writes == 1 and has(w.lines, 'SEEK clear 2 failed') and not ctx:entries(),
            'failure: an unreadable clear readback cannot count as success or trigger a second write')
    end
    do
        local w = scenario()
        local far = w.at(obj('FarBomber', {GameObjectCategory = 1, GameObjectSubCategory = 9}), 120000, 1000)
        w.tsc.TargetCandidates = tarray({w.bomber, w.turret1, w.turret2, far})
        w.seekers[1].LockonTarget, w.seekers[2].LockonTarget, w.seekers[3].LockonTarget = w.bomber, w.turret1, w.turret2
        w.seekers[2].MultiLockSeekerRange = 110000
        w.tick(0, true)
        check(not w.seekers[2].LockonTarget and w.seekers[3].LockonTarget == far,
            'cone: geometry cache preserves each seeker range and current occupancy')
    end
    do
        local w = scenario()
        local b2 = w.at(obj('UntargetBomber', {GameObjectCategory = 1, GameObjectSubCategory = 9}), 100000, 1000)
        w.tsc.TargetCandidates = tarray({w.bomber, w.turret1, b2})
        w.tsc.UnTargetableCandidates = tarray({b2})
        w.seekers[1].LockonTarget, w.seekers[2].LockonTarget = w.bomber, w.turret1
        w.tick(0, true)
        check(not w.seekers[2].LockonTarget, 'safety: alternate present in untargetable list is never assigned')
        local readLists = w.S.lists
        function w.S.lists(tsc) local l = readLists(tsc); l.ok = false; return l end
        w.seekers[2].LockonTarget = w.turret1
        w.tick(1, true)
        check(w.seekers[2].LockonTarget == w.turret1, 'safety: incomplete lists cannot establish a replaceable part')
    end

    local function watchScenario(weaponId, refill, weaponOnly, searchSeconds)
        local w = scenario()
        local av = w.pawn.PlayerWeaponActivator
        av.MultiLockActiveWeaponSlot = 1
        w.weapon.WeaponID = weaponId or 6
        av.EquippedWeapons.Configs = {{}, {}, {WeaponClassDefaultObject = w.weapon}}
        function av.EquippedWeapons.Configs:GetArrayNum() return #self end
        w.ammo, w.weaponReads = 12, 0
        function av:GetWeaponCount(i)
            w.weaponReads = w.weaponReads + 1
            return i == 2 and w.ammo or -1
        end
        w.selected = w.bomber
        for _, wing in ipairs({w.turret1, w.turret2}) do
            wing.GameObjectCategory, wing.GameObjectSubCategory = 0, 36
        end
        local filter = assert(dofile(MULTILOCK_SCRIPTS .. 'targetfilter.lua').new('', '', w.S, '', '0/36'))
        local ledger = {}
        local seek
        function w.restartWatcher()
            local watch = dofile(MULTILOCK_SCRIPTS .. 'seekerwatch.lua')(w.env, w.S, refill, ledger, searchSeconds or 6)
            seek = dofile(MULTILOCK_SCRIPTS .. 'seekerfix.lua')(w.env, w.S,
                {filter = filter, weaponOnly = weaponOnly ~= false, watch = watch})
        end
        w.restartWatcher()
        w.late = w.at(obj('LateBomber2', {GameObjectCategory = 1, GameObjectSubCategory = 9}), 100000, 100000)
        w.later = w.at(obj('LateBomber3', {GameObjectCategory = 1, GameObjectSubCategory = 9}), 100000, 110000)
        w.tsc.TargetCandidates = tarray({w.bomber, w.turret1, w.turret2, w.fighter, w.late, w.later})
        w.seekers[1].LockonTarget = w.bomber
        w.searches, w.writes, w.lists = 0, 0, 0
        function w.update(now)
            w.S.reset()
            local ctx = w.T.frame(w.pawn, w.tsc)
            local search, write, lists = ctx.bestAlternate, ctx.write, ctx.lists
            local fillEmpty = ctx.fillEmpty
            function ctx:bestAlternate(...) w.searches = w.searches + 1; return search(self, ...) end
            function ctx:write(...) w.writes = w.writes + 1; return write(self, ...) end
            function ctx:fillEmpty(e, ...)
                if w.beforeRefill then w.beforeRefill(e) end
                return fillEmpty(self, e, ...)
            end
            function ctx:lists(...)
                if not self._lists then w.lists = w.lists + 1 end
                return lists(self, ...)
            end
            seek.tick(w.pawn, w.tsc, now, ctx)
        end
        return w
    end
    do
        local w = watchScenario()
        w.update(0)
        check(w.searches == 0 and w.lists == 0 and w.weaponReads == 0,
            'watch: enabled with no pending slots performs no diagnostic search or weapon reads')
        w.seekers[2].LockonTarget, w.seekers[3].LockonTarget = w.turret1, w.turret2
        w.update(1)
        check(w.writes == 2 and w.searches == 2 and w.weaponReads == 1
            and has(w.lines, 'SEEK WATCH armed 2: special slot=1, capacity=4'),
            'watch: only verified wing clears are armed and the current weapon is checked once')
        w.update(1.125)
        check(w.searches == 2, 'watch: no poll before 250 ms')
        w.update(1.25)
        check(w.searches == 4 and w.lists == 2 and not has(w.lines, 'SEEK WATCH candidate'),
            'watch: empty geometry sample shares one candidate snapshot and ignores out-of-cone targets')
        w.at(w.late, 100000, 5000)
        w.at(w.later, 100000, 6000)
        w.update(1.5)
        check(has(w.lines, 'SEEK WATCH candidate 2: LateBomber2') and has(w.lines, 'SEEK WATCH candidate 3: LateBomber3')
            and not has(w.lines, 'SEEK WATCH candidate 4:') and w.writes == 2
            and not w.seekers[2].LockonTarget and not w.seekers[3].LockonTarget,
            'watch: detects distinct late aircraft already in the list without assigning them or watching untouched slots')
        w.update(2)
        check(w.searches == 6 and w.lists == 3, 'watch: no more searching after pending slots have a result')
    end
    do
        local w = watchScenario(7, true)
        w.tsc.MultiLockMaxTargets = 8
        w.seekers[2].LockonTarget = w.turret1
        w.update(0)
        w.at(w.late, 100000, 5000)
        w.update(0.25)
        check(w.writes == 2 and w.seekers[2].LockonTarget == w.late
            and has(w.lines, 'special slot=1, capacity=8'),
            'refill: a different multi-lock special weapon also refills a cleared wing seeker')
    end
    do
        local w = watchScenario(7, true, false)
        w.tsc.MultiLockMaxTargets = 1
        w.seekers[2].LockonTarget = w.turret1
        w.update(0); w.update(0.25)
        check(w.searches == 1 and w.writes == 1 and not has(w.lines, 'SEEK WATCH armed'),
            'watch: single-lock specials cannot refill even if ordinary part correction is enabled for them')
    end
    do
        local w = watchScenario()
        w.seekers[2].LockonTarget = w.turret1
        w.update(0)
        w.seekers[2].LockonTarget = w.fighter
        w.update(0.125); w.update(0.25)
        check(w.searches == 1 and w.writes == 1 and has(w.lines, 'SEEK WATCH occupied 2:'),
            'watch: existing game assignment cancels observation before the next poll')
    end
    do
        local w = watchScenario()
        w.seekers[2].LockonTarget = w.turret1
        w.update(0)
        w.ammo = w.ammo - 1
        w.update(0.25)
        check(w.searches == 1 and has(w.lines, 'SEEK WATCH end: ammo changed'),
            'watch: firing cancels without a diagnostic candidate search')
    end
    do
        local w = watchScenario()
        w.seekers[2].LockonTarget = w.turret1
        w.update(0)
        w.selected = w.fighter
        w.update(0.25)
        check(w.searches == 1 and has(w.lines, 'SEEK WATCH end: selected changed'),
            'watch: target switch cancels without a diagnostic candidate search')
    end
    do
        local w = watchScenario()
        w.seekers[2].LockonTarget = w.turret1
        w.update(0)
        w.seekers[1].LockonTarget = nil
        w.update(0.25)
        check(w.searches == 1 and has(w.lines, 'SEEK WATCH end: no continuing body lock'),
            'watch: loss of the previous body lock stops the watch')
    end
    do
        local w = watchScenario()
        w.seekers[2].LockonTarget = w.turret1
        w.update(0); w.update(0.25); w.update(6)
        w.seekers[2].LockonTarget = w.turret1
        w.update(6.25); w.update(6.5)
        check(w.searches == 3 and has(w.lines, 'SEEK WATCH end: expired; samples=1'),
            'watch: expiry stops further samples and a repeated clear cannot reopen the same context')
    end
    do
        local w = watchScenario(7, true)
        w.seekers[2].LockonTarget = w.turret1
        w.update(0)
        w.seekers[3].LockonTarget = w.turret2
        w.update(0.75)
        w.update(6)
        local searches, reads = w.searches, w.lists
        check(has(w.lines, 'SEEK WATCH expired 2:') and not has(w.lines, 'SEEK WATCH expired 3:')
            and not has(w.lines, 'SEEK WATCH end: expired'),
            'refill: the first deadline removes only its own slot')
        w.at(w.late, 100000, 5000)
        w.update(6.125)
        check(w.searches == searches and w.lists == reads, 'refill: expiring one slot does not bypass the shared 250 ms limit')
        w.update(6.25)
        check(w.searches == searches + 1 and w.lists == reads + 1 and w.writes == 3
            and not w.seekers[2].LockonTarget and w.seekers[3].LockonTarget == w.late
            and has(w.lines, 'SEEK REFILL assigned 3:'),
            'refill: a later-cleared slot can fill after the first slot expired')
        w.update(6.5); w.update(7)
        check(w.searches == searches + 1 and w.lists == reads + 1, 'refill: no extra candidate scans after all slots finish')
    end
    do
        local w = watchScenario(6, true, true, 8)
        w.seekers[2].LockonTarget = w.turret1
        w.update(0)
        w.update(6)
        w.at(w.late, 100000, 5000)
        w.update(6.125)
        check(w.writes == 1 and w.searches == 2, 'refill: a longer setting preserves the 250 ms polling limit')
        w.update(6.25)
        check(w.seekers[2].LockonTarget == w.late and has(w.lines, 'after 6.25 s'),
            'refill: an eight-second search can fill a candidate after the former deadline')
    end
    do
        local w = watchScenario(6, true, true, 1)
        w.seekers[2].LockonTarget = w.turret1
        w.update(0)
        w.at(w.late, 100000, 5000)
        w.update(1)
        check(w.writes == 1 and w.searches == 1 and not w.seekers[2].LockonTarget
            and has(w.lines, 'SEEK WATCH expired 2: no alternate within 1 s'),
            'refill: the configured one-second deadline prevents a sample at expiry')
    end
    do
        local w = watchScenario(6, true)
        w.seekers[2].LockonTarget, w.seekers[3].LockonTarget = w.turret1, w.turret2
        w.update(0)
        w.at(w.late, 100000, 5000); w.at(w.later, 100000, 6000)
        w.update(0.125)
        check(w.writes == 2 and w.searches == 2, 'refill: no early polling or writes before 250 ms')
        w.update(0.25)
        check(w.writes == 4 and w.lists == 2 and w.seekers[2].LockonTarget == w.late
            and w.seekers[3].LockonTarget == w.later and not w.seekers[4].LockonTarget
            and has(w.lines, 'SEEK REFILL assigned 2:'),
            'refill: fills only tracked slots with distinct aircraft from one shared late sample')
        w.seekers[2].LockonTarget = nil
        w.update(0.5); w.update(0.75)
        check(w.writes == 4 and w.searches == 4 and has(w.lines, 'SEEK REFILL lost 2:'),
            'refill: game overwrite is logged and does not trigger another search or write')

        -- Same context after reloading settings: the normal wing correction still runs,
        -- but the slot has already spent its one late refill attempt.
        w.restartWatcher()
        w.at(w.late, 100000, 100000); w.at(w.later, 100000, 110000)
        w.seekers[2].LockonTarget = w.turret1
        w.update(1)
        w.at(w.late, 100000, 5000)
        w.update(1.25)
        check(w.writes == 5 and w.searches == 5 and not w.seekers[2].LockonTarget,
            'refill: live settings reload cannot refill an already attempted slot in the same context')

        w.selected = w.fighter
        w.at(w.late, 100000, 100000)
        w.seekers[2].LockonTarget = w.turret1
        w.update(2)
        w.at(w.late, 100000, 5000)
        w.update(2.25)
        check(w.writes == 7 and w.seekers[2].LockonTarget == w.late,
            'refill: a new observable selection cycle can refill a newly cleared slot')
    end
    do
        local w = watchScenario(6, true)
        w.seekers[2].LockonTarget = w.turret1
        w.update(0)
        w.at(w.late, 100000, 5000)
        w.beforeRefill = function(e) e.seeker.LockonTarget = w.fighter end
        w.update(0.25)
        check(w.writes == 1 and w.seekers[2].LockonTarget == w.fighter
            and has(w.lines, 'SEEK REFILL skipped 2: slot already occupied'),
            'refill: rereads the slot at the write boundary and preserves a new native assignment')
    end
    do
        local w = watchScenario(6, true)
        local seeker = w.seekers[2]
        local actual = w.turret1
        local objIndex = getmetatable(seeker).__index
        setmetatable(seeker, {__index = function(_, key)
            if key == 'LockonTarget' then return actual end
            return objIndex[key]
        end, __newindex = function(o, key, value)
            if key ~= 'LockonTarget' then rawset(o, key, value)
            elseif value ~= w.late then actual = value end
        end})
        w.update(0)
        w.at(w.late, 100000, 5000)
        w.update(0.25); w.update(0.5)
        check(w.writes == 2 and actual == nil and has(w.lines, 'SEEK REFILL skipped 2: write not confirmed'),
            'refill: failed write is attempted once and has no fallback write')
    end

    dofile(H.dir .. 'one_lock.lua')({scenario=scenario, obj=obj, tarray=tarray, check=check, has=has})

    local function cycleScenario(limit)
        local w = scenario()
        w.fix = dofile(MULTILOCK_SCRIPTS .. 'selectfix.lua')(w.env, w.S,
            {filter = w.filter, broadcast = true, cycle = true, cycleLimit = limit or 8})
        local nativeCalls, forcedCalls = 0, 0
        function w.tsc.SelectTarget(_, forced, target, broadcast)
            check(forced and broadcast, 'cycle: native and root calls preserve force/broadcast arguments')
            if target then forcedCalls = forcedCalls + 1; w.selected = target
            else nativeCalls = nativeCalls + 1; if w.advance then w.advance() end end
        end
        function w.counts() return nativeCalls, forcedCalls end
        function w.begin()
            w.selected = w.bomber; w.fix.tick(w.tsc, 0)
            w.selected = w.turret1; w.fix.tick(w.tsc, 0.01)
            check(w.counts() == 0, 'cycle: no native call in the initial selection-change frame')
            w.fix.tick(w.tsc, 0.02)
        end
        return w
    end
    do
        local w = cycleScenario()
        w.advance = function() w.selected = w.selected == w.turret1 and w.turret2 or w.fighter end
        w.begin()
        check(w.counts() == 1 and w.selected == w.turret2, 'cycle: root-to-part transition advances native selection once')
        w.fix.tick(w.tsc, 0.03); w.fix.tick(w.tsc, 0.04)
        local native, forced = w.counts()
        check(native == 2 and forced == 0 and w.selected == w.fighter, 'cycle: excluded parts are skipped across frames and allowed target ends the cycle')
    end
    do
        local w = cycleScenario()
        w.begin(); w.fix.tick(w.tsc, 0.03)
        local native, forced = w.counts()
        check(native == 1 and forced == 1 and w.selected == w.bomber, 'cycle: unchanged native selection restores root without spinning')
    end
    do
        local w = cycleScenario()
        w.advance = function() w.selected = w.selected == w.turret1 and w.turret2 or w.turret1 end
        w.begin(); w.fix.tick(w.tsc, 0.03); w.fix.tick(w.tsc, 0.04)
        local native, forced = w.counts()
        check(native == 2 and forced == 1 and w.selected == w.bomber, 'cycle: repeated excluded target restores root')
    end
    do
        local w = cycleScenario(1)
        w.advance = function() w.selected = w.turret2 end
        w.begin(); w.fix.tick(w.tsc, 0.03)
        local native, forced = w.counts()
        check(native == 1 and forced == 1, 'cycle: configured native-advance limit is exact')
    end
    do
        local w = cycleScenario()
        w.advance = function() w.selected = nil end
        w.begin(); w.fix.tick(w.tsc, 0.03)
        check(w.selected == w.bomber, 'cycle: native selection returning no target safely restores root')
    end
    do
        local w = cycleScenario()
        w.advance = function() w.selected = w.turret2 end
        w.begin(); w.selected = w.fighter; w.fix.tick(w.tsc, 0.03)
        local native, forced = w.counts()
        check(native == 1 and forced == 0 and w.selected == w.fighter, 'cycle: external target change cancels pending native advancement')
    end
    do
        local w = cycleScenario()
        w.advance = function() w.selected = w.turret2 end
        w.begin(); w.tsc.UnTargetableCandidates = tarray({w.bomber}); w.fix.tick(w.tsc, 0.03)
        local native, forced = w.counts()
        check(native == 1 and forced == 0 and w.selected == w.turret2, 'cycle: newly untargetable boss root is not restored')
    end
    do
        local w = cycleScenario()
        w.advance = function() error('native advance refused') end
        w.begin(); w.fix.tick(w.tsc, 0.03)
        check(w.selected == w.bomber and has(w.lines, 'FIX cycle error'), 'cycle: native call error is bounded and restores eligible root')
    end
    do
        local w = cycleScenario()
        w.advance = function() w.selected = w.turret2 end
        w.begin(); w.fix.reset(); w.fix.tick(w.tsc, 0.03); w.fix.tick(w.tsc, 0.04)
        local native, forced = w.counts()
        check(native == 1 and forced == 1 and w.selected == w.bomber, 'cycle: reset discards a previous sortie cycle')
    end
    do
        local w = cycleScenario()
        w.selected = w.fighter; w.fix.tick(w.tsc, 0)
        w.selected = w.turret1; w.fix.tick(w.tsc, 0.01); w.fix.tick(w.tsc, 0.02)
        local native, forced = w.counts()
        check(native == 0 and forced == 1 and w.selected == w.bomber, 'cycle: entering a different root still uses normal root correction')
    end
end
