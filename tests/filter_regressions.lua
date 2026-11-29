-- Behavioral and engine-read-count regressions for selection cycling and composed seeker policies.
return function(H)
    local world, newEnv, obj, tarray, check, has = H.world, H.newEnv, H.obj, H.tarray, H.check, H.has
    local function scenario()
        local w = world()
        local env, lines = newEnv()
        local S = dofile(MULTILOCK_SCRIPTS .. 'state.lua')(env)
        local T = dofile(MULTILOCK_SCRIPTS .. 'targeting.lua')(env, S)
        local filter = assert(dofile(MULTILOCK_SCRIPTS .. 'targetfilter.lua').new('', '', S, '', '1/0'))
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
        local listEach, seekerEach = w.tsc.TargetCandidates.ForEach, w.tsc.LockonSeekers.ForEach
        function w.tsc.TargetCandidates:ForEach(fn) listReads = listReads + 1; return listEach(self, fn) end
        function w.tsc.LockonSeekers:ForEach(fn) seekerReads = seekerReads + 1; return seekerEach(self, fn) end
        w.seekers[1].LockonTarget, w.seekers[2].LockonTarget, w.seekers[3].LockonTarget = w.bomber, w.turret1, w.turret2
        local ctx = w.tick(0, true)
        check(w.seekers[2].LockonTarget == b2 and w.seekers[3].LockonTarget == b3,
            'parts: two part seekers take distinct free bombers of the same subtype')
        check(listReads == 1 and seekerReads == 1, 'performance: part filter enumerates candidates and seekers once per frame')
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
        function w.S.lists(tsc) reads = reads + 1; return readLists(tsc) end
        w.tick(0, true); w.tick(0.01, true)
        check(reads == 0 and w.reads[w.pawn] == nil, 'performance: allowed parts read neither candidate lists nor geometry')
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
