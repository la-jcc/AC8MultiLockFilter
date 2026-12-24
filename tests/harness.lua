-- Mock-game tests for AC8MultiLockFilter. Run by tests/run_tests.py with MOD_ROOT set to a temporary
-- copy of multilockfilter/ (its config.ini is rewritten here; no installed file changes).
local MOD = assert(MOD_ROOT, 'MOD_ROOT unset'):gsub('[/\\]?$', '/')
MULTILOCK_SCRIPTS = MOD .. 'Scripts/'
local passed = 0
local function check(cond, what) if not cond then error('FAIL ' .. what, 2) end; passed = passed + 1 end
local function has(lines, pattern)
    for _, l in ipairs(lines) do if l:find(pattern, 1, true) then return l end end
end
local function count(lines, pattern)
    local n = 0
    for _, l in ipairs(lines) do if l:find(pattern, 1, true) then n = n + 1 end end
    return n
end

-- Mock UObjects: methods from Obj; reflected fields are plain table fields.
local Obj = {}
Obj.__index = Obj
local nextAddr = 0x7ff600000000
local function obj(name, fields)
    nextAddr = nextAddr + 0x1000
    local o = fields or {}
    o.__name, o.__addr, o.__valid = name, nextAddr, true
    return setmetatable(o, Obj)
end
function Obj:IsValid() return self.__valid end
function Obj:GetAddress() return self.__addr end
function Obj:GetFName() local n = self.__name; return {ToString = function() return n end} end
function Obj:GetClass()
    local n = self.__class or self.__name:gsub('_%d+$', '')
    return {GetFName = function() return {ToString = function() return n end} end}
end
function Obj:GetFullName() return self.__name end
local Array = {}
Array.__index = Array
local function tarray(items) return setmetatable({items = items}, Array) end
function Array:ForEach(fn)
    for i, o in ipairs(self.items) do if fn(i, {get = function() return o end}) then break end end
end
function Array:GetArrayNum() return #self.items end

-- A bomber with two turret parts, a fighter, and the player's selection component.
local function world()
    local w = {}
    w.bomber = obj('BP_Bomber_C_1', {GameObjectCategory = 1, GameObjectSubCategory = 9})
    w.turret1 = obj('BP_Turret_C_2', {GameObjectCategory = 1, GameObjectSubCategory = 0, AttachedParentGameObject = w.bomber, DamageRateToParent = 0.5})
    w.turret2 = obj('BP_Turret_C_3', {GameObjectCategory = 1, GameObjectSubCategory = 0, AttachedParentGameObject = w.bomber, DamageRateToParent = 0.5})
    w.fighter = obj('BP_Fighter_C_4', {GameObjectCategory = 1, GameObjectSubCategory = 1})
    w.seekers = {obj('Seeker_1'), obj('Seeker_2'), obj('Seeker_3'), obj('Seeker_4')}
    w.calls = {}
    w.tsc = obj('TSC', {
        TargetCandidates = tarray({w.bomber, w.turret1, w.turret2, w.fighter}),
        UnTargetableCandidates = tarray({}),
        LockedTargets = tarray({}),
        LockonSeekers = tarray(w.seekers),
    })
    w.selected = nil
    function w.tsc.GetSelectedTarget() return w.selected end
    function w.tsc.GetAllLockedOnTargets() local t = {}; for i, o in ipairs(w.tsc.LockedTargets.items) do t[i] = {get = function() return o end} end; return t end
    function w.tsc.SelectTarget(_, forced, target, broadcast)
        w.calls[#w.calls + 1] = {forced = forced, target = target, broadcast = broadcast}
        if w.onSelect then w.onSelect(target) else w.selected = target end
        return w.selected
    end
    w.pawn = obj('BP_Player_C_0', {TargetSelectionComponent = w.tsc})
    function w.pawn.IsSpecialWeaponArmed() return w.special == true end
    return w
end
local function valid(o)
    if o == nil then return false end
    local ok, v = pcall(function() return o:IsValid() end)
    return ok and v == true
end
local function newEnv() local lines = {}; return {log = function(t) lines[#lines + 1] = t end, valid = valid}, lines end

-- [general] root scope and the actual part's category are separate decisions.
do
    local env = newEnv()
    local S = dofile(MULTILOCK_SCRIPTS .. 'state.lua')(env)
    local rules = dofile(MULTILOCK_SCRIPTS .. 'targetfilter.lua')
    local filter = assert(rules.new('', '', S, '', '0/36'))
    local t95 = obj('BP_OP0001_t95_CP', {GameObjectCategory = 1, GameObjectSubCategory = 9})
    local t160 = obj('BP_OP0012_t160_CP', {GameObjectCategory = 1, GameObjectSubCategory = 9})
    local b1 = obj('BP_OP0008_b01b_CP_MS28_C_1', {GameObjectCategory = 1, GameObjectSubCategory = 9})
    local b1old = obj('Spawned_1', {GameObjectCategory = 1, GameObjectSubCategory = 9, __class = 'BP_OP0042_b1b_CP_C'})
    local other = obj('BP_OP0043_other_CP', {GameObjectCategory = 1, GameObjectSubCategory = 9})
    local wing = obj('Wing', {GameObjectCategory = 0, GameObjectSubCategory = 36, AttachedParentGameObject = t95})
    local engine = obj('Engine', {GameObjectCategory = 0, GameObjectSubCategory = 19, AttachedParentGameObject = t95})
    check(filter.allows(t95) and filter.allows(other), 'filter: empty mainlock include covers all roots')
    check(filter.rejectsTarget(wing) and not filter.rejectsTarget(engine) and not filter.rejectsTarget(t95),
        'filter: category 0/36 rejects the wing itself, not its bomber root or other parts')
    local scoped = assert(rules.new('model:TU-95, model:TU-160, model:B-1',
        'class:BP_OP0042_b1b_CP_C', S, '', '0/36'))
    check(scoped.allows(t95) and scoped.allows(t160) and scoped.allows(b1) and not scoped.allows(b1old) and
        not scoped.allows(other), 'filter: optional mainlock scope and exclusion')
    local include = assert(rules.new('', '', S, '0/19, 0/36', '0/36'))
    check(include.rejectsTarget(wing) and not include.rejectsTarget(engine),
        'filter: category exclusion wins, included category stays targetable')
    local bad = rules.new('model:unknown', '', S)
    check(bad == nil and rules.new('model:TU-95,', '', S) == nil and rules.new('', '', S, '', '36') == nil,
        'filter: malformed mainlock and category lists fail closed')
end

-- parts.lua
do
    local parts = dofile(MULTILOCK_SCRIPTS .. 'parts.lua')
    local w = world()
    local function parentOf(o) return o.AttachedParentGameObject end
    local function id(o) return valid(o) and o:GetAddress() or nil end
    local r, d = parts.root(w.turret1, parentOf, id)
    check(r == w.bomber and d == 1, 'root of a part is its parent')
    check(parts.root(w.bomber, parentOf, id) == nil, 'a root is not a part')
    local sub = obj('Sub', {AttachedParentGameObject = w.turret1})
    r, d = parts.root(sub, parentOf, id)
    check(r == w.bomber and d == 2, 'root follows the chain')
    local a = obj('A'); local b = obj('B', {AttachedParentGameObject = a}); a.AttachedParentGameObject = b
    r = parts.root(a, parentOf, id)
    check(r == b, 'a cycle stops')
    local chain = obj('C0')
    for i = 1, 8 do chain = obj('C' .. i, {AttachedParentGameObject = chain}) end
    r, d = parts.root(chain, parentOf, id)
    check(d == parts.MAX_DEPTH, 'the chain walk has a cap')
    local dead = obj('Dead'); dead.__valid = false
    check(parts.root(obj('X', {AttachedParentGameObject = dead}), parentOf, id) == nil, 'an invalid parent is no parent')
    check(parts.decide(nil, {}, {}) == 'not_part', 'decide: not a part')
    check(parts.decide(5, {[5] = true}, {}) == 'replace', 'decide: root is a candidate')
    check(parts.decide(5, {[5] = true}, {[5] = true}) == 'keep_root_untargetable', 'decide: root untargetable keeps the part')
    check(parts.decide(5, {}, {}) == 'keep_root_not_candidate', 'decide: root not a candidate keeps the part')
end

-- selectfix.lua: one frame later, verify, boss-type kept, burst pause.
do
    local env, lines = newEnv()
    local S = dofile(MULTILOCK_SCRIPTS .. 'state.lua')(env)
    local fix = dofile(MULTILOCK_SCRIPTS .. 'selectfix.lua')(env, S, {broadcast = true})
    local w = world()
    fix.tick(w.tsc, 0)
    w.selected = w.turret1
    fix.tick(w.tsc, 0.01)
    check(#w.calls == 0, 'fix: not in the frame the part was selected')
    fix.tick(w.tsc, 0.02)
    check(#w.calls == 1 and w.calls[1].forced == true and w.calls[1].target == w.bomber and w.calls[1].broadcast == true, 'fix: SelectTarget(true, root, broadcast) next frame')
    fix.tick(w.tsc, 0.03)
    check(has(lines, 'FIX confirmed BP_Turret_C_2'), 'fix: confirmed')
    fix.tick(w.tsc, 0.04)
    check(#w.calls == 1, 'fix: root selected, nothing more')
    w.selected = w.fighter
    fix.tick(w.tsc, 0.05); fix.tick(w.tsc, 0.06)
    check(#w.calls == 1, 'fix: a non-part is left alone')
    -- the player changes selection before the fix runs
    w.selected = w.turret2
    fix.tick(w.tsc, 0.07)
    w.selected = w.fighter
    fix.tick(w.tsc, 0.08)
    check(#w.calls == 1, 'fix: a selection that changed in between is left alone')
    -- boss-type: the root is untargetable
    w.tsc.UnTargetableCandidates = tarray({w.bomber})
    w.selected = w.turret2
    fix.tick(w.tsc, 0.1); fix.tick(w.tsc, 0.11)
    check(#w.calls == 1 and has(lines, 'FIX keep part BP_Turret_C_3#') and has(lines, 'keep_root_untargetable'), 'fix: boss-type part kept')
    -- the game keeps choosing a part: rejected selection is unconfirmed, then a pause
    w.tsc.UnTargetableCandidates = tarray({})
    w.onSelect = function() end
    local t = 5   -- the first fix (t=0.02) is out of the 2 s window
    for i = 1, 12 do
        w.selected = (i % 2 == 0) and w.turret1 or w.turret2
        fix.tick(w.tsc, t); fix.tick(w.tsc, t + 0.01); fix.tick(w.tsc, t + 0.02)
        t = t + 0.05
    end
    check(has(lines, 'FIX unconfirmed'), 'fix: rejected selection logged')
    check(has(lines, 'FIX paused'), 'fix: burst pause')
    check(#w.calls == 5, 'fix: calls stop during the pause (' .. #w.calls .. ')')
    -- errors stop it
    local env3, lines3 = newEnv()
    local fix3 = dofile(MULTILOCK_SCRIPTS .. 'selectfix.lua')(env3, dofile(MULTILOCK_SCRIPTS .. 'state.lua')(env3), {broadcast = false})
    local w3 = world()
    w3.tsc.SelectTarget = function() error('boom') end
    for i = 1, 10 do
        w3.selected = (i % 2 == 0) and w3.turret1 or w3.turret2
        fix3.tick(w3.tsc, i); fix3.tick(w3.tsc, i + 0.01)
    end
    check(count(lines3, 'FIX error') == 3 and has(lines3, 'stopped for this sortie'), 'fix: three errors stop it')
end

-- seekerfix.lua: a part seeker moves to a free root or is emptied when the root is held.
do
    local env, lines = newEnv()
    local S = dofile(MULTILOCK_SCRIPTS .. 'state.lua')(env)
    local seek = dofile(MULTILOCK_SCRIPTS .. 'seekerfix.lua')(env, S, {})
    local w = world()
    local s1, s2, s3, s4 = w.seekers[1], w.seekers[2], w.seekers[3], w.seekers[4]
    seek.tick(w.pawn, w.tsc, 0)
    check(#lines == 0, 'seek: empty seekers, nothing')
    -- root held by seeker 1: the wing seeker is emptied
    s1.LockonTarget, s2.LockonTarget = w.bomber, w.turret1
    seek.tick(w.pawn, w.tsc, 0.1)
    check(s1.LockonTarget == w.bomber and s2.LockonTarget == nil, 'seek: root held, part seeker cleared')
    check(has(lines, 'SEEK clear works with nil') and has(lines, 'SEEK clear 2: BP_Turret_C_2#'), 'seek: clear logged')
    -- the game picks the wing again: cleared again, the identical line is not repeated
    local n = #lines
    s2.LockonTarget = w.turret1
    seek.tick(w.pawn, w.tsc, 0.3)
    check(s2.LockonTarget == nil and #lines == n, 'seek: repeated clear without a new line')
    -- root free: the first part seeker takes the root, the second is emptied
    s1.LockonTarget, s2.LockonTarget, s3.LockonTarget = w.fighter, w.turret1, w.turret2
    seek.tick(w.pawn, w.tsc, 0.5)
    check(s1.LockonTarget == w.fighter and s2.LockonTarget == w.bomber and s3.LockonTarget == nil, 'seek: move to the free root, then clear')
    check(has(lines, 'SEEK move 2: BP_Turret_C_2#') and has(lines, 'SEEK clear 3: BP_Turret_C_3#'), 'seek: move and clear logged')
    check(has(lines, '(1 repeats before)'), 'seek: repeats counted in the next line')
    -- the order of seekers decides who moves
    s1.LockonTarget, s2.LockonTarget, s3.LockonTarget = w.turret2, nil, w.turret1
    seek.tick(w.pawn, w.tsc, 0.6)
    check(s1.LockonTarget == w.bomber and s3.LockonTarget == nil, 'seek: lowest seeker index takes the root')
    -- a non-part is never touched
    s1.LockonTarget, s2.LockonTarget, s3.LockonTarget, s4.LockonTarget = w.fighter, w.bomber, nil, nil
    seek.tick(w.pawn, w.tsc, 0.7)
    check(s1.LockonTarget == w.fighter and s2.LockonTarget == w.bomber, 'seek: non-parts left alone')
    -- boss-type: the root is untargetable, the part stays
    w.tsc.UnTargetableCandidates = tarray({w.bomber})
    s2.LockonTarget = w.turret1
    seek.tick(w.pawn, w.tsc, 0.8)
    check(s2.LockonTarget == w.turret1 and has(lines, 'SEEK keep 2: BP_Turret_C_2#') and has(lines, 'keep_root_untargetable'), 'seek: boss-type part kept')
    w.tsc.UnTargetableCandidates = tarray({})
    -- a runaway loop pauses
    local env2, lines2 = newEnv()
    local seek2 = dofile(MULTILOCK_SCRIPTS .. 'seekerfix.lua')(env2, dofile(MULTILOCK_SCRIPTS .. 'state.lua')(env2), {})
    local t = 10
    for _ = 1, 70 do s1.LockonTarget, s2.LockonTarget = w.bomber, w.turret1; seek2.tick(w.pawn, w.tsc, t); t = t + 0.016 end
    check(has(lines2, 'SEEK paused 5 s: 60 changes in 2 s') and s2.LockonTarget == w.turret1, 'seek: burst pause leaves the game alone')
    seek2.tick(w.pawn, w.tsc, t + 6)
    check(s2.LockonTarget == nil, 'seek: resumes after the pause')
end

-- seekerfix.lua: a seeker that refuses nil is emptied with CreateInvalidObject; failed writes stop it.
do
    local env, lines = newEnv()
    local S = dofile(MULTILOCK_SCRIPTS .. 'state.lua')(env)
    local seek = dofile(MULTILOCK_SCRIPTS .. 'seekerfix.lua')(env, S, {})
    local w = world()
    local strict = {__index = function(t, k) if k == 'LockonTarget' then return rawget(t, '_target') end; return Obj[k] end,
        __newindex = function(t, k, v)
            if k ~= 'LockonTarget' then rawset(t, k, v) elseif v == nil then error('nil is no object') else rawset(t, '_target', v) end
        end}
    local s1 = obj('Seeker_1'); setmetatable(s1, strict)
    local s2 = obj('Seeker_2'); setmetatable(s2, strict)
    w.tsc.LockonSeekers = tarray({s1, s2})
    CreateInvalidObject = function() local o = obj('Invalid'); o.__valid = false; return o end
    s1.LockonTarget, s2.LockonTarget = w.bomber, w.turret1
    seek.tick(w.pawn, w.tsc, 0)
    check(has(lines, 'SEEK clear works with invalid') and not S.id(s2.LockonTarget), 'seek: invalid object empties a seeker')
    -- writes that do not stick count as errors; three stop it
    local deaf = {__index = function(t, k) if k == 'LockonTarget' then return rawget(t, '_target') end; return Obj[k] end,
        __newindex = function(t, k, v) if k ~= 'LockonTarget' then rawset(t, k, v) end end}
    local env3, lines3 = newEnv()
    local seek3 = dofile(MULTILOCK_SCRIPTS .. 'seekerfix.lua')(env3, dofile(MULTILOCK_SCRIPTS .. 'state.lua')(env3), {})
    local d1 = obj('Seeker_1'); setmetatable(d1, deaf); rawset(d1, '_target', w.turret1)
    w.tsc.LockonSeekers = tarray({d1})
    for i = 1, 5 do seek3.tick(w.pawn, w.tsc, i) end
    check(count(lines3, 'SEEK move 1 failed') == 3 and has(lines3, 'stopped for this sortie'), 'seek: three failed writes stop it')
    CreateInvalidObject = nil
end

-- The weapon-only gate keeps ordinary and single-lock weapons under the game's own selection.
do
    local env = newEnv()
    local S = dofile(MULTILOCK_SCRIPTS .. 'state.lua')(env)
    local seek = dofile(MULTILOCK_SCRIPTS .. 'seekerfix.lua')(env, S, {weaponOnly = true})
    local w = world()
    w.tsc.MultiLockMaxTargets = 1
    w.seekers[1].LockonTarget, w.seekers[2].LockonTarget = w.bomber, w.turret1
    seek.tick(w.pawn, w.tsc, 0)
    check(w.seekers[2].LockonTarget == w.turret1, 'weapon gate: ordinary weapon keeps the part lock')
    w.special = true
    seek.tick(w.pawn, w.tsc, 0.1)
    check(w.seekers[2].LockonTarget == w.turret1, 'weapon gate: single-lock special weapon keeps the part lock')
    w.tsc.MultiLockMaxTargets = 4
    seek.tick(w.pawn, w.tsc, 0.2)
    check(w.seekers[2].LockonTarget == nil, 'weapon gate: multi-lock special weapon corrects the part')
    w.seekers[2].LockonTarget, w.special = w.turret1, false
    seek.tick(w.pawn, w.tsc, 0.25)
    check(w.seekers[2].LockonTarget == w.turret1, 'weapon gate: ordinary weapon ignores a stale multi-lock capacity')
    w.special = true
    w.seekers[2].LockonTarget, w.tsc.MultiLockMaxTargets = w.turret1, nil
    seek.tick(w.pawn, w.tsc, 0.3)
    check(w.seekers[2].LockonTarget == w.turret1, 'weapon gate: unreadable lock capacity leaves the part lock')
end

-- seekerfix.lua: a seeker whose root is held takes the free target nearest the nose inside
-- its own cone and range; else it is emptied.
do
    local function at(o, x, y, z) function o.K2_GetActorLocation() return {X = x, Y = y, Z = z} end; return o end
    local function cone(env, S)
        return dofile(MULTILOCK_SCRIPTS .. 'seekerfix.lua')(env, S, {})
    end
    local w = world()
    at(w.pawn, 0, 0, 0)
    local nose = {X = 2, Y = 0, Z = 0}   -- not unit length: normalized
    w.pawn.PlaneBodyMesh = obj('Mesh')
    function w.pawn.PlaneBodyMesh.GetForwardVector() return nose end
    at(w.bomber, 100000, 0, 0); at(w.turret1, 100000, 500, 0); at(w.turret2, 100000, -500, 0)
    local b2 = at(obj('BP_Bomber_C_5', {GameObjectCategory = 1, GameObjectSubCategory = 9}), 120000, 20000, 0)   -- about 9.5 deg
    local b2wing = at(obj('BP_Wing_C_6', {GameObjectCategory = 0, AttachedParentGameObject = b2}), 120000, 20500, 0)
    local b3 = at(obj('BP_Bomber_C_7', {GameObjectCategory = 1, GameObjectSubCategory = 9}), 100000, 30000, 0)    -- about 16.7 deg
    local ship = at(obj('BP_Ship_C_8', {GameObjectCategory = 7}), 100000, 1000, 0)                                 -- nearest the nose, other kind
    at(w.fighter, -50000, 0, 0)                                                                                    -- behind
    w.tsc.TargetCandidates = tarray({w.bomber, w.turret1, w.turret2, b2, b2wing, b3, ship, w.fighter})
    for _, s in ipairs(w.seekers) do s.MultiLockSeekerAngleCos, s.MultiLockSeekerRange = math.cos(math.rad(20)), 200000 end
    local s1, s2, s3, s4 = w.seekers[1], w.seekers[2], w.seekers[3], w.seekers[4]

    local env, lines = newEnv()
    local S = dofile(MULTILOCK_SCRIPTS .. 'state.lua')(env)
    local seek = cone(env, S)
    s1.LockonTarget, s2.LockonTarget = w.bomber, w.turret1
    seek.tick(w.pawn, w.tsc, 0)
    check(s2.LockonTarget == b2 and has(lines, 'SEEK retarget 2: BP_Turret_C_2#') and has(lines, '-> BP_Bomber_C_5#'), 'cone: free target nearest the nose (not the other kind, not a part)')
    -- The nearer candidate is excluded, so the same-category one behind it is chosen.
    b2.__class = 'BP_Excluded_C'
    local envF = newEnv()
    local SF = dofile(MULTILOCK_SCRIPTS .. 'state.lua')(envF)
    local allowed = assert(dofile(MULTILOCK_SCRIPTS .. 'targetfilter.lua').new('type:1/9', 'class:BP_Excluded_C', SF, '', '1/0'))
    local seekF = dofile(MULTILOCK_SCRIPTS .. 'seekerfix.lua')(envF, SF, {filter = allowed})
    s2.LockonTarget = w.turret1
    seekF.tick(w.pawn, w.tsc, 0)
    check(s2.LockonTarget == b3, 'cone: excluded roots are not alternate targets')
    b2.__class, s2.LockonTarget = nil, b2
    -- b2 is now held: the next part seeker takes b3
    s3.LockonTarget = w.turret2
    seek.tick(w.pawn, w.tsc, 0.1)
    check(s3.LockonTarget == b3, 'cone: held targets are skipped')
    -- A fighter inside the cone must not receive a bomber wing's lock.
    at(w.fighter, 90000, 0, 0)
    -- nothing free in the cone: emptied, with the reason
    s4.LockonTarget = w.turret1
    seek.tick(w.pawn, w.tsc, 0.2)
    check(s4.LockonTarget == nil and has(lines, 'no free target in the cone'), 'cone: different subcategory is not an alternate target')
    at(w.fighter, -50000, 0, 0)
    -- range limits
    s2.LockonTarget, s3.LockonTarget, s4.LockonTarget = w.turret1, nil, nil
    for _, s in ipairs(w.seekers) do s.MultiLockSeekerRange = 110000 end
    seek.tick(w.pawn, w.tsc, 0.3)
    check(s2.LockonTarget == b3, 'cone: a target past the range is skipped')
    for _, s in ipairs(w.seekers) do s.MultiLockSeekerRange = 200000 end
    -- unreadable cone: emptied
    s2.LockonTarget, s2.MultiLockSeekerAngleCos = w.turret1, nil
    seek.tick(w.pawn, w.tsc, 0.4)
    check(s2.LockonTarget == nil and has(lines, 'seeker cone unreadable'), 'cone: unreadable cone empties')
    s2.MultiLockSeekerAngleCos = math.cos(math.rad(20))
    -- the game picked a part outside the modelled cone: the model is wrong, logged once, emptied
    local env2, lines2 = newEnv()
    local seek2 = cone(env2, dofile(MULTILOCK_SCRIPTS .. 'state.lua')(env2))
    nose = {X = 0, Y = 1, Z = 0}
    s1.LockonTarget, s2.LockonTarget, s3.LockonTarget = w.bomber, w.turret1, nil
    seek2.tick(w.pawn, w.tsc, 1)
    s2.LockonTarget = w.turret1
    seek2.tick(w.pawn, w.tsc, 1.1)
    check(s2.LockonTarget == nil and count(lines2, 'SEEK cone model does not hold') == 1, 'cone: a part outside the model empties, logged once')
    nose = {X = 1, Y = 0, Z = 0}
    -- an unreadable aircraft position empties
    local env4, lines4 = newEnv()
    local seek4 = cone(env4, dofile(MULTILOCK_SCRIPTS .. 'state.lua')(env4))
    w.pawn.K2_GetActorLocation = function() error('gone') end
    s2.LockonTarget = w.turret1
    seek4.tick(w.pawn, w.tsc, 3)
    check(s2.LockonTarget == nil and has(lines4, 'aircraft position unreadable'), 'cone: unreadable aircraft empties')
end

local testDir = assert(debug.getinfo(1, 'S').source:match('^@(.*[/\\])'))
dofile(testDir .. 'filter_regressions.lua')({dir = testDir, world = world, newEnv = newEnv, obj = obj,
    tarray = tarray, check = check, has = has})
dofile(testDir .. 'live_config.lua')({check=check})

-- main.lua: off does nothing; on registers one loop; filters need the supported build.
do
    local function writeConfig(text)
        if not text:find('live_config',1,true) then text=text:gsub('%[general%]\n','[general]\nlive_config=0\n',1) end
        local f = assert(io.open(MOD .. 'config.ini', 'w')); f:write(text); f:close()
    end
    local logFile = MOD .. 'test.log'
    MULTILOCK_LOG = logFile
    os.remove(logFile)
    local loops = 0
    LoopInGameThreadAfterFrames = function() loops = loops + 1 end
    local shipped = assert(io.open(MOD .. 'config.ini')):read('a')
    check(shipped:find('part_selection_filter = 0', 1, true) and shipped:find('part_multilock_filter = 1', 1, true) and
        shipped:find('multilock_weapon_only = 1', 1, true) and shipped:find('one_lock_per_target = 1', 1, true) and
        not shipped:find('refill_cleared_locks', 1, true) and not shipped:find('lock_detail', 1, true) and
        shipped:find('exclude_one_lock_weapons =', 1, true) and
        not shipped:find('[probe]', 1, true) and shipped:find('include_mainlock =', 1, true) and
        shipped:find('exclude_category = 0/36', 1, true), 'shipped config enables multilock for all roots and excludes wings')
    writeConfig('[general]\npart_selection_filter=0\npart_multilock_filter=0\n')
    dofile(MOD .. 'Scripts/main.lua')
    check(loops == 0 and io.open(logFile) == nil, 'main: off registers nothing and writes no log')

    -- on: drive a frame through mocked engine globals
    local w = world()
    w.selected = w.turret1
    w.seekers[1].LockonTarget = w.turret1
    local loop
    LoopInGameThreadAfterFrames = function(_, fn) loops = loops + 1; loop = fn end
    local pc = obj('PC')
    function pc.K2_GetPawn() return w.pawn end
    function pc.GetWorld() return obj('World') end
    local engine = obj('GameEngine', {GameViewport = obj('Viewport')})
    local statics = obj('Statics')
    function statics.GetPlayerController() return pc end
    function w.pawn.IsA() return true end
    function w.pawn.GetClass() return obj('BP_Player_C') end
    FindFirstOf = function() return engine end
    StaticFindObject = function(path) return path:find('GameplayStatics', 1, true) and statics or obj('Class') end
    writeConfig('[general]\npart_selection_filter = 1\npart_multilock_filter = 1\none_lock_per_target = 1\n')
    MULTILOCK_EXE = MOD .. 'config.ini'
    dofile(MOD .. 'Scripts/main.lua')
    local f = assert(io.open(logFile)); local text = f:read('a'); f:close()
    check(loops == 0 and loop == nil and
        text:find('selection, multilock and duplicate-lock fixes off: game build not recognized', 1, true),
        'main: an unrecognized build turns every fix off and registers no loop')
    os.remove(logFile)

    -- A recognized build: the two official switches run separately, with the same target filter.
    function pc.GetWorld() return obj('World') end
    local realOpen = io.open
    io.open = function(path, mode)
        if path == MULTILOCK_EXE and mode == 'rb' then
            return {seek = function() return 551201904 end, close = function() end}
        end
        return realOpen(path, mode)
    end
    PropertyTypes = {FloatProperty = 1, IntProperty = 2}
    local registered = {}
    RegisterCustomProperty = function(spec) registered[spec.Name] = spec.OffsetInternal end
    local duplicateWeapon = obj('BP_8AGM_CDO', {bMultipleLockOn = true, MultipleLockOnMaxNum = 2, WeaponID = 9})
    w.pawn.PlayerWeaponActivator = obj('Activator', {
        EquippedWeapons = obj('Equipped', {Configs = {{}, {WeaponClassDefaultObject = duplicateWeapon}}})})
    w.special = true
    w.seekers[1].LockonTarget, w.seekers[2].LockonTarget = w.bomber, w.bomber
    -- 1 keeps the flag without seeker writes or hidden fields; any other value is off.
    do
        os.remove(logFile)
        registered = {}
        writeConfig('[general]\npart_selection_filter=0\npart_multilock_filter=0\nmultilock_weapon_only=1\none_lock_per_target=1\ninclude_mainlock=invalid\nexclude_category=invalid\n')
        dofile(MOD .. 'Scripts/main.lua')
        local calls = #w.calls
        loop()
        local h = assert(io.open(logFile)); local logged = h:read('a'); h:close()
        check(duplicateWeapon.bMultipleLockOn == false and next(registered) == nil and #w.calls == calls and
            w.seekers[2].LockonTarget == w.bomber and
            logged:find('one_lock_per_target=true', 1, true) and logged:find('FLAG on:', 1, true),
            'main: one_lock_per_target=1 keeps the flag without seeker writes or registrations')
        duplicateWeapon.bMultipleLockOn = true
        loop = nil
        writeConfig('[general]\npart_selection_filter=0\npart_multilock_filter=0\none_lock_per_target=4\n')
        dofile(MOD .. 'Scripts/main.lua')
        check(loop == nil and duplicateWeapon.bMultipleLockOn == true, 'main: one_lock_per_target other than 0/1 is off')
    end
    registered = {}
    -- one_lock_per_target=1 keeps the CDO flag across frames, never edits seekers, and restores on going online.
    do
        local realClock, clock = os.clock, 100
        os.clock = function() return clock end
        local getWorld = pc.GetWorld
        local calls = #w.calls
        writeConfig('[general]\npart_selection_filter=0\npart_multilock_filter=0\none_lock_per_target=1\n')
        dofile(MOD .. 'Scripts/main.lua')
        loop(); clock = clock + 0.5; loop()
        check(duplicateWeapon.bMultipleLockOn == false and w.seekers[2].LockonTarget == w.bomber and #w.calls == calls,
            'main: one_lock_per_target=1 keeps bMultipleLockOn=false without seeker writes or selection calls')
        function pc.GetWorld() return obj('World', {NetDriver = obj('Net')}) end
        clock = clock + 2; loop()
        check(duplicateWeapon.bMultipleLockOn == true, 'main: one_lock_per_target=1 restores the CDO flag when the game goes online')
        pc.GetWorld = getWorld
        clock = clock + 2; loop()
        check(duplicateWeapon.bMultipleLockOn == false, 'main: one_lock_per_target=1 reapplies after returning offline')
        writeConfig('[general]\npart_selection_filter=0\npart_multilock_filter=0\none_lock_per_target=1\nexclude_one_lock_weapons=id:9\n')
        duplicateWeapon.bMultipleLockOn = true
        dofile(MOD .. 'Scripts/main.lua')
        loop()
        check(duplicateWeapon.bMultipleLockOn == true, 'main: one_lock_per_target=1 honours the weapon exclusion list')
        os.clock = realClock
    end
    loop = nil
    writeConfig('[general]\npart_selection_filter=0\npart_multilock_filter=0\none_lock_per_target=1\nexclude_one_lock_weapons=id:bad\n')
    dofile(MOD .. 'Scripts/main.lua')
    check(loop == nil, 'main: invalid weapon exclusion disables only one-lock-per-target')
    w.special = false
    w.selected = w.turret1
    w.seekers[1].LockonTarget, w.seekers[2].LockonTarget = w.bomber, w.turret1
    writeConfig('[general]\npart_selection_filter=1\npart_multilock_filter=0\nselect_broadcast=0\ninclude_mainlock=type:1/9\nexclude_category=1/0\n')
    dofile(MOD .. 'Scripts/main.lua')
    local before = #w.calls
    loop(); loop()
    check(#w.calls == before + 1 and w.calls[#w.calls].target == w.bomber and w.calls[#w.calls].broadcast == false and
        w.seekers[2].LockonTarget == w.turret1,
        'main: selection switch does not activate multilock correction')

    w.selected = w.turret1
    writeConfig('[general]\npart_selection_filter=0\ninclude_mainlock=type:1/9\nexclude_category=1/0\n')
    dofile(MOD .. 'Scripts/main.lua')
    before = #w.calls
    loop()
    check(#w.calls == before and w.seekers[2].LockonTarget == nil,
        'main: missing multilock key defaults on without selection correction')

    -- A later wave can reuse both the root and the part addresses in the same sortie.
    do
        local candidates = w.tsc.TargetCandidates
        local oldRoot = obj('BP_OP1017_mr2k_CP_C_1', {GameObjectCategory = 1, GameObjectSubCategory = 1})
        local oldWing = obj('OldWing', {GameObjectCategory = 0, GameObjectSubCategory = 36,
            AttachedParentGameObject = oldRoot})
        w.seekers[1].LockonTarget = oldWing
        w.tsc.TargetCandidates = tarray({oldRoot, oldWing})
        writeConfig('[general]\npart_selection_filter=0\npart_multilock_filter=1\ninclude_mainlock=model:TU-95\nexclude_category=0/36\n')
        dofile(MOD .. 'Scripts/main.lua')
        loop()
        check(w.seekers[1].LockonTarget == oldWing, 'main: old root is outside the TU-95 scope')
        local bomber = obj('BP_OP0011_tu95_CP_MS28_C_1', {GameObjectCategory = 1, GameObjectSubCategory = 9})
        local wing = obj('BP_OP0011_tu95_CP_LeftChildWing_C_1', {GameObjectCategory = 0, GameObjectSubCategory = 36,
            AttachedParentGameObject = bomber})
        bomber.__addr, wing.__addr = oldRoot.__addr, oldWing.__addr
        oldRoot.__valid, oldWing.__valid = false, false
        w.seekers[1].LockonTarget = wing
        w.tsc.TargetCandidates = tarray({bomber, wing})
        loop()
        local h = assert(io.open(logFile)); local logged = h:read('a'); h:close()
        check(w.seekers[1].LockonTarget == bomber and logged:find(
            ('-> BP_OP0011_tu95_CP_MS28_C_1#%08x'):format(bomber.__addr), 1, true),
            'main: reused addresses resolve the new part, root, scope and log label')
        w.tsc.TargetCandidates = candidates
        w.seekers[1].LockonTarget = w.bomber
    end

    w.selected = w.turret1
    w.seekers[2].LockonTarget = w.turret1
    writeConfig('[general]\npart_selection_filter=1\npart_multilock_filter=1\ninclude_mainlock=type:1/9\nexclude_mainlock=type:1/9\nexclude_category=1/0\n')
    dofile(MOD .. 'Scripts/main.lua')
    before = #w.calls
    loop(); loop()
    check(#w.calls == before and w.seekers[2].LockonTarget == w.turret1,
        'main: exclusion gates both official corrections')

    -- With no root restriction, only a part tagged 0/36 is corrected.
    w.turret1.GameObjectCategory, w.turret1.GameObjectSubCategory = 0, 36
    w.selected = w.turret1
    w.seekers[2].LockonTarget = w.turret1
    writeConfig('[general]\npart_selection_filter=1\npart_multilock_filter=1\nexclude_category=0/36\n')
    dofile(MOD .. 'Scripts/main.lua')
    before = #w.calls
    loop(); loop()
    check(#w.calls == before + 1 and w.calls[#w.calls].target == w.bomber and
        w.seekers[2].LockonTarget == nil, 'main: global category 0/36 corrects a wing')
    w.turret1.GameObjectSubCategory = 19
    w.selected = w.turret1
    w.seekers[2].LockonTarget = w.turret1
    dofile(MOD .. 'Scripts/main.lua')
    before = #w.calls
    loop(); loop()
    check(#w.calls == before and w.seekers[2].LockonTarget == w.turret1,
        'main: other part categories are untouched')

    -- The new opt-in key gates seeker correction on the current lock capacity.
    w.turret1.GameObjectSubCategory = 36
    w.seekers[2].LockonTarget = w.turret1
    w.tsc.MultiLockMaxTargets = 1
    writeConfig('[general]\npart_selection_filter=0\npart_multilock_filter=1\nmultilock_weapon_only=1\nexclude_category=0/36\n')
    dofile(MOD .. 'Scripts/main.lua')
    check(registered.MultiLockMaxTargets == 0x9c8, 'main: weapon gate reads the current lock capacity')
    w.special = false
    loop()
    check(w.seekers[2].LockonTarget == w.turret1, 'main: ordinary weapon lock is not corrected')
    w.special = true
    loop()
    check(w.seekers[2].LockonTarget == w.turret1, 'main: single-lock special weapon lock is not corrected')
    w.tsc.MultiLockMaxTargets = 4
    loop()
    check(w.seekers[2].LockonTarget == nil, 'main: multi-lock weapon lock is corrected')
    w.seekers[2].LockonTarget = w.turret1
    RegisterCustomProperty = function(spec)
        if spec.Name == 'MultiLockMaxTargets' then error('lock capacity unavailable') end
    end
    loop = nil
    dofile(MOD .. 'Scripts/main.lua')
    check(loop == nil and w.seekers[2].LockonTarget == w.turret1,
        'main: unreadable lock capacity registration disables multilock correction')
    -- Numeric mode 2 must reach the native-advance path through real INI parsing/wiring.
    writeConfig('[general]\npart_selection_filter=2 ; comment\nselection_cycle_limit=1\npart_multilock_filter=0\none_lock_per_target=0\nexclude_category=0/36\n')
    w.selected = w.bomber
    local selectTarget, nativeCalls = w.tsc.SelectTarget, 0
    function w.tsc.SelectTarget(self, forced, target, broadcast)
        if target == nil then nativeCalls = nativeCalls + 1; w.selected = w.fighter
        else return selectTarget(self, forced, target, broadcast) end
    end
    dofile(MOD .. 'Scripts/main.lua')
    loop(); w.selected = w.turret1; loop(); loop(); loop()
    check(nativeCalls == 1 and w.selected == w.fighter, 'main: mode 2 (value with a trailing comment) invokes native advancement with configured limit')
    w.tsc.SelectTarget = selectTarget
    io.open = function(path, mode)
        if path == MULTILOCK_EXE and mode == 'rb' then return {seek=function() return 551534193 end, close=function() end} end
        return realOpen(path, mode)
    end
    local registrations = 0
    RegisterCustomProperty = function() registrations=registrations+1 end
    writeConfig('[general]\npart_selection_filter=0\npart_multilock_filter=1\nmultilock_weapon_only=1\none_lock_per_target=1\n')
    duplicateWeapon.bMultipleLockOn, loop = true, nil
    dofile(MOD .. 'Scripts/main.lua')
    check(loop == nil and registrations == 0 and duplicateWeapon.bMultipleLockOn == true,
        'main: unsupported build registers no hidden field and leaves the weapon flag alone')
    local logHandle, recorded
    -- Exercise the updated game build (Steam 27524536) through the same entry point, including live INI reloads.
    io.open=function(path,mode)
        if path==MULTILOCK_EXE and mode=='rb' then return {seek=function() return 533229168 end,close=function() end} end
        return realOpen(path,mode)
    end
    local realTime,wall=os.time,1000
    os.time=function() return wall end
    local reloadLoops,pawnReads=0,0
    LoopInGameThreadAfterFrames=function(_,fn) reloadLoops=reloadLoops+1;loop=fn end
    function pc.K2_GetPawn() pawnReads=pawnReads+1;return w.pawn end
    RegisterCustomProperty=function() registrations=registrations+1 end
    local allOff='[general]\nlive_config=1\npart_selection_filter=0\npart_multilock_filter=0\none_lock_per_target=0\n'
    local partOn='[general]\nlive_config=1\npart_selection_filter=0\npart_multilock_filter=1\nmultilock_weapon_only=1\none_lock_per_target=0\nexclude_category=0/36\n'
    writeConfig(allOff);dofile(MOD..'Scripts/main.lua');loop()
    check(reloadLoops==1 and pawnReads==0,'live integration: all-off watcher leaves game objects unread')
    w.seekers[1].LockonTarget,w.seekers[2].LockonTarget=w.bomber,w.turret1
    writeConfig(partOn);wall=1001;loop()
    check(w.seekers[2].LockonTarget==w.turret1,'live integration: first changed file observation leaves runtime untouched')
    wall=1002;loop()
    check(w.seekers[2].LockonTarget==nil and reloadLoops==1,'live integration: second stable read enables filtering with no additional loop')
    check(registrations==4,'live integration: the integrated watcher registers the active slot alongside the seeker and capacity fields')
    local firstRegistrations=registrations
    writeConfig(allOff);wall=1003;loop();wall=1004;loop()
    local idleReads=pawnReads
    wall=1005;loop()
    check(pawnReads==idleReads,'live integration: disabled filters release object-reading runtime')
    w.seekers[2].LockonTarget=w.turret1
    writeConfig(partOn);wall=1006;loop();wall=1007;loop()
    check(w.seekers[2].LockonTarget==nil and reloadLoops==1 and registrations==firstRegistrations,
        'live integration: filters reenable, registrations are reused and one dispatcher remains')
    logHandle=assert(realOpen(logFile));recorded=logHandle:read('a');logHandle:close()
    check(recorded:find('LIVE applied',1,true)~=nil,'live integration: applied status is recorded without truncating prior log')
    local oneLock=partOn:gsub('one_lock_per_target=0','one_lock_per_target=1')
    duplicateWeapon.bMultipleLockOn=true
    writeConfig(oneLock);wall=1008;loop();wall=1009;loop()
    check(duplicateWeapon.bMultipleLockOn==false,'live integration: one_lock_per_target=1 applies after stable INI reads')
    writeConfig(partOn);wall=1010;loop();wall=1011;loop()
    check(duplicateWeapon.bMultipleLockOn==true and reloadLoops==1,
        'live integration: switching one_lock_per_target off restores the CDO flag with one dispatcher')
    local function latestWatchMode()
        logHandle=assert(realOpen(logFile));recorded=logHandle:read('a');logHandle:close()
        local last
        for line in recorded:gmatch('SEEK WATCH on:[^\n]*') do last = line end
        return last or ''
    end
    check(latestWatchMode():find('one refill attempt per seeker',1,true),
        'live integration: the existing multi-lock filter activates refill by default')
    writeConfig(partOn .. 'diagnose_6aam_candidates=1\n');wall=1012;loop();wall=1013;loop()
    check(registrations==firstRegistrations and reloadLoops==1 and latestWatchMode():find('read-only',1,true),
        'live integration: an older installation can still request the read-only watch')
    writeConfig(partOn .. 'diagnose_6aam_candidates=1\nrefill_6aam_candidates=0\ndiagnose_multilock_candidates=0\n')
    wall=1014;loop();wall=1015;loop()
    check(registrations==firstRegistrations and reloadLoops==1 and latestWatchMode():find('one refill attempt per seeker',1,true),
        'live integration: the canonical diagnostic flag takes priority, and the old test flag cannot disable refill')
    check(latestWatchMode():find('6 s per cleared wing seeker',1,true),
        'live integration: an existing INI without a duration keeps the six-second default')
    writeConfig(partOn .. 'seeker_search_seconds=10\n');wall=1016;loop();wall=1017;loop()
    check(registrations==firstRegistrations and reloadLoops==1 and latestWatchMode():find('up to 4 Hz, 10 s',1,true),
        'live integration: changing only search duration updates the existing watcher')
    writeConfig(partOn .. 'seeker_search_seconds=99\n');wall=1018;loop();wall=1019;loop()
    check(latestWatchMode():find('up to 4 Hz, 10 s',1,true),
        'live integration: an invalid duration preserves the prior watcher settings')
    os.time=realTime
    io.open = realOpen
    os.remove(logFile)
end

print('PASS ' .. passed .. ' checks')
