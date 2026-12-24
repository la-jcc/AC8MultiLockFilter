-- AC8MultiLockFilter: keep the parts of multi-part enemies (bombers, ships) out of the game's
-- multi-lock, and keep duplicate-lock weapons (8AGM) from stacking seekers on one target.
-- The [general] features are independent.
-- With every fix off this factory returns nil; main may still watch config.ini.
-- Single player only: online it does nothing.
return function(options)
local VERSION = options.version
local scripts = assert(debug.getinfo(1, 'S').source:match('^@(.*[/\\])'), 'script folder unavailable')
MULTILOCK_SCRIPTS = scripts
local dir = scripts:gsub('[/\\]Scripts[/\\]$', '/')
local SUPPORTED_BUILD_SIZES = {
    [551201904] = true,
    [551534192] = true, -- Steam build 26581806
    [553301616] = true, -- Steam build 27079173
    [533229168] = true, -- Steam build 27524536
}

local function readIni(path)
    local data, section = {}, ''
    for raw in (options.raw .. '\n'):gmatch('(.-)\r?\n') do
        local line = raw:gsub('^\239\187\191', ''):match('^%s*(.-)%s*$')
        local s = line:match('^%[(.-)%]$')
        if s then section = s:lower()
        elseif line ~= '' and not line:match('^[;#]') then
            local k, v = line:match('^([%w_]+)%s*=%s*(.-)$')
            if k then data[section .. '.' .. k:lower()] = (v:gsub('%s*[;#].*$', '')) end
        end
    end
    return data
end
local ini = readIni()
local RegisterCustomProperty = options.register or RegisterCustomProperty
local searchSeconds = tonumber(ini['general.seeker_search_seconds'])
if not searchSeconds or searchSeconds % 1 ~= 0 or searchSeconds < 1 or searchSeconds > 30 then
    searchSeconds = 6
end
local function num(key, default, lo, hi)
    local v = tonumber(ini[key])
    if not v or v ~= v then v = default end
    return math.max(lo, math.min(hi, v))
end
local config = {
    selectionMode = math.floor(num('general.part_selection_filter', 0, 0, 2)),
    cycleLimit = math.floor(num('general.selection_cycle_limit', 8, 1, 64)),
    multilock = num('general.part_multilock_filter', 1, 0, 1) == 1,
    weaponOnly = num('general.multilock_weapon_only', 0, 0, 1) == 1,
    persistFlag = tonumber(ini['general.one_lock_per_target']) == 1,
    broadcast = num('general.select_broadcast', 1, 0, 1) == 1,
    diagnoseCandidates = tonumber(ini['general.diagnose_multilock_candidates']
        or ini['general.diagnose_6aam_candidates']) == 1,
}
config.selection = config.selectionMode > 0
if not (config.selection or config.multilock or config.persistFlag) then
    if options.reloading then options.log('off: all fixes are 0')
    else pcall(print, '[AC8MultiLockFilter] ' .. VERSION .. ' off: all fixes are 0\n') end
    return
end

local logPath = MULTILOCK_LOG or (dir .. 'AC8MultiLockFilter.log')
local function fileLog(text)
    local f = io.open(logPath, 'a')
    if f then f:write(os.date('%H:%M:%S '), text, '\n'); f:close() end
    pcall(print, '[AC8MultiLockFilter] ' .. text .. '\n')
end
local log = options.log or fileLog
if not options.reloading then
    local f = io.open(logPath, 'w'); if f then f:write('AC8MultiLockFilter ', VERSION, '\n'); f:close() end
end

local function valid(o)
    if o == nil then return false end
    local ok, v = pcall(function() return o:IsValid() end)
    return ok and v == true
end

local env = {log = log, valid = valid}
local S = dofile(scripts .. 'state.lua')(env)
local filter
if config.selection or config.multilock then
    local rules = dofile(scripts .. 'targetfilter.lua')
    local err
    filter, err = rules.new(ini['general.include_mainlock'], ini['general.exclude_mainlock'], S,
        ini['general.include_category'], ini['general.exclude_category'])
    if not filter then
        config.selection, config.multilock = false, false
        log('filters off: ' .. err)
    end
end

-- The fixes call a game function or write game fields, so only on the build they were looked at
-- with (fail-closed).
if config.selection or config.multilock or config.persistFlag then
    local f = io.open(MULTILOCK_EXE or (dir .. '../../../AceCombat8.exe'), 'rb')
    local size = f and f:seek('end')
    if f then f:close() end
    if not SUPPORTED_BUILD_SIZES[size] then
        config.selection, config.multilock, config.persistFlag = false, false, false
        log('selection, multilock and duplicate-lock fixes off: game build not recognized (' .. tostring(size) .. ' bytes)')
    end
end
-- Multilock correction reads each seeker's own cone from hidden fields of this build.
-- If they are unavailable, the seekers are emptied.
if config.multilock then
    local ok, err = pcall(function()
        RegisterCustomProperty({Name = 'MultiLockSeekerAngleCos', Type = PropertyTypes.FloatProperty,
            BelongsToClass = '/Script/Live.LiveTargetLockonSeeker', OffsetInternal = 0x68})
        RegisterCustomProperty({Name = 'MultiLockSeekerRange', Type = PropertyTypes.FloatProperty,
            BelongsToClass = '/Script/Live.LiveTargetLockonSeeker', OffsetInternal = 0x70})
    end)
    if not ok then log('multilock: seeker cone fields could not be registered (' .. tostring(err) .. '); seekers are emptied') end
end
local capacityReady
if config.multilock then
    capacityReady = pcall(function()
        RegisterCustomProperty({Name = 'MultiLockMaxTargets', Type = PropertyTypes.IntProperty,
            BelongsToClass = '/Script/Live.LiveTargetSelectionComponent', OffsetInternal = 0x9c8})
    end)
    if not capacityReady and config.weaponOnly then
        config.multilock = false
        log('multilock off: lock-count field could not be registered')
    end
end

local seekerWatch
if config.multilock and capacityReady then
    local ok = pcall(function()
        RegisterCustomProperty({Name = 'MultiLockActiveWeaponSlot', Type = PropertyTypes.IntProperty,
            BelongsToClass = '/Script/Live.LivePlayerWeaponActivator', OffsetInternal = 0x308})
    end)
    if ok then
        seekerWatch = dofile(scripts .. 'seekerwatch.lua')(env, S, not config.diagnoseCandidates,
            options.refillLedger, searchSeconds)
        local mode = config.diagnoseCandidates and 'read-only' or 'one refill attempt per seeker'
        log(string.format('SEEK WATCH on: multi-lock special weapons, %s, up to 4 Hz, %g s per cleared wing seeker',
            mode, searchSeconds))
    else log('SEEK WATCH off: active weapon slot unavailable') end
elseif config.multilock then log('SEEK WATCH off: lock-count field unavailable') end
local fix = config.selection and dofile(scripts .. 'selectfix.lua')(env, S,
    {broadcast = config.broadcast, filter = filter, cycle = config.selectionMode == 2, cycleLimit = config.cycleLimit}) or nil
local seek = config.multilock and dofile(scripts .. 'seekerfix.lua')(env, S,
    {filter = filter, weaponOnly = config.weaponOnly, watch = seekerWatch}) or nil
local persist
if config.persistFlag then
    local isExcluded, exErr = dofile(scripts .. 'weaponexclude.lua')(ini['general.exclude_one_lock_weapons'])
    if isExcluded then persist = dofile(scripts .. 'persistflag.lua')(env, S, isExcluded)
    else config.persistFlag = false; log('one lock per target off: ' .. exErr) end
end
log(string.format('on: part_selection_filter=%s part_multilock_filter=%s multilock_weapon_only=%s one_lock_per_target=%s broadcast=%s selection_mode=%d selection_cycle_limit=%d',
    tostring(config.selection), tostring(config.multilock), tostring(config.weaponOnly),
    tostring(config.persistFlag), tostring(config.broadcast), config.selectionMode, config.cycleLimit))
if persist then log('FLAG on: equipped duplicate-lock weapon CDOs keep bMultipleLockOn=false; restored online/on config change') end
if not (fix or seek or persist) then return end

-- The local player's plane, asked from the engine each frame: no object scan, no actor kept.
local refs = {checked = -1e9}
local function localController()
    if not (refs.engine and refs.statics) then
        if os.clock() - refs.checked < 5 then return nil end
        refs.checked = os.clock()
        local okE, engine = pcall(function() return FindFirstOf('GameEngine') end)
        local okS, statics = pcall(StaticFindObject, '/Script/Engine.Default__GameplayStatics')
        if okE and valid(engine) and okS and valid(statics) then refs.engine, refs.statics = engine, statics else return nil end
    end
    local ok, pc = pcall(function()
        local viewport = refs.engine.GameViewport
        if not valid(viewport) then return nil end
        return refs.statics:GetPlayerController(viewport, 0)
    end)
    if ok and valid(pc) then return pc end
end
local function playerPlane(pc)
    local ok, p = pcall(function() return pc:K2_GetPawn() end)
    if not ok or not valid(p) then return nil end
    if not valid(refs.planeClass) then
        if os.clock() - (refs.planeChecked or -1e9) < 5 then return nil end
        refs.planeChecked = os.clock()
        local found, class = pcall(StaticFindObject, '/Script/Live.LivePlayerPlane')
        if found and valid(class) then refs.planeClass = class else return nil end
    end
    local typed, flying = pcall(function() return p:IsA(refs.planeClass) end)
    if typed and flying == true then return p end
end

local owner, online, onlineAt, errors = nil, false, -1e9, 0
local function frame()
    local now = os.clock()
    local pc = localController()
    if not pc then if seekerWatch then seekerWatch.reset('controller unavailable') end; return end
    if now - onlineAt >= 1 then
        onlineAt = now
        local ok, net = pcall(function() local w = pc:GetWorld(); return valid(w) and valid(w.NetDriver) end)
        local was = online
        online = ok and net == true
        if online ~= was then log(online and 'online: idle' or 'offline: active') end
    end
    if online then
        if seekerWatch then seekerWatch.reset('online') end
        if persist and persist.active() then persist.restore('online') end
        return
    end
    local pawn = playerPlane(pc)
    if not pawn then if seekerWatch then seekerWatch.reset('player aircraft unavailable') end; return end
    local a = pawn:GetAddress()
    if a ~= owner then
        owner, errors = a, 0
        if fix then fix.reset() end
        if seek then seek.reset() end
        if persist then persist.reset() end
        local okN, name = pcall(function() return pawn:GetClass():GetFName():ToString() end)
        log('sortie: ' .. (okN and tostring(name) or '?'))
    end
    if persist then persist.tick(pawn) end
    if errors >= 10 then return end
    local tsc = pawn.TargetSelectionComponent
    if not valid(tsc) then if seekerWatch then seekerWatch.reset('selector unavailable') end; return end
    if fix then fix.tick(tsc, now) end
    if seek then seek.tick(pawn, tsc, now) end
end

local function tick()
    local ok, err = pcall(frame)
    if fix or seek then S.reset() end
    if not ok then
        if seekerWatch then seekerWatch.reset('update failed') end
        errors = errors + 1
        log('error: ' .. tostring(err) .. (errors >= 10 and '; stopped for this sortie' or ''))
    end
end
local function close()
    if persist and persist.active() then
        local ok, err = persist.restore('config change/close')
        if not ok then return false, err, true end
    end
    return true
end
return {tick = tick, close = close}
end
