return function(H)
    local M=dofile(MULTILOCK_SCRIPTS..'liveconfig.lua')
    local function ini(mode,watch)
        return '[general]\nlive_config='..tostring(watch or 1)..'\npart_multilock_filter=0\none_lock_per_target='..tostring(mode)..'\n'
    end
    for _,raw in ipairs({'','[general]\none_lock_per_target=','[general]\none_lock_per_target=abc',
        '[general]\none_lock_per_target=2','[general]\nlive_config=1\nlive_config=0',
        '[general]\nexclude_one_lock_weapons=id:broken','[general]\nexclude_category=oops',
        '[general]\nseeker_search_seconds=0','[general]\nseeker_search_seconds=31',
        '[general]\nseeker_search_seconds=6.5'}) do
        H.check(M.parse(raw)==nil,'live config: reject incomplete/invalid values')
    end
    H.check(M.parse(ini(0))['general.seeker_search_seconds']==6
        and M.parse(ini(0)..'seeker_search_seconds=30\n')['general.seeker_search_seconds']==30,
        'live config: missing duration defaults to six seconds and the upper supported bound is accepted')
    local raw=ini(0)
    local reads,builds,closed,ticks,logs=0,0,0,0,{}
    local old={tick=function() ticks=ticks+1 end,close=function() closed=closed+1;return true end}
    local C=M.new({read=function() reads=reads+1;return raw end,log=function(s) logs[#logs+1]=s end,
        build=function() builds=builds+1;return {tick=function() ticks=ticks+10 end,close=function() return true end} end},raw,old)
    for i=0,99 do C.tick(i/100) end
    H.check(reads==1 and builds==0,'live config: at most one file read per second and no unchanged rebuild')
    raw=ini(1); C.tick(1)
    H.check(builds==0 and closed==0,'live config: first changed read cannot apply a partial save')
    C.tick(2); C.frame()
    H.check(builds==1 and closed==1 and ticks==10,'live config: stable valid change swaps exactly one runtime')
    raw=raw..'; comment only\n'; C.tick(3); C.tick(4)
    H.check(builds==1,'live config: comment-only changes do not reset locks/runtime')
    raw='[general]\none_lock_per_target=oops'; C.tick(5); C.tick(6); C.tick(7); C.frame()
    H.check(builds==1 and ticks==20,'live config: invalid config keeps old runtime running')
    H.check(#logs==2,'live config: repeated invalid content logs once')
    local ready=false
    local D=M.new({read=function() return ini(1) end,log=function() end,
        build=function() builds=builds+1; return {tick=function() ticks=ticks+100 end} end},ini(0),
        {tick=function() end,close=function() return false,'offline context pending',true end})
    D.tick(0); D.tick(1); D.tick(2)
    H.check(builds==2,'live config: pending close retries reuse prepared runtime')
    local old2={tick=function() end,close=function() return ready,'offline context pending',true end}
    local E=M.new({read=function() return ini(1) end,log=function() end,
        build=function() return {tick=function() ticks=ticks+100 end} end},ini(0),old2)
    E.tick(0);E.tick(1);ready=true;E.tick(2);E.frame()
    H.check(ticks==120,'live config: native restore can defer and then complete without editing again')
    local failedLogs={}
    local F=M.new({read=function() return ini(1) end,log=function(s) failedLogs[#failedLogs+1]=s end,
        build=function() error('prepare failed') end},ini(0),old)
    local previousClosed=closed
    F.tick(0);F.tick(1);F.tick(2)
    H.check(closed==previousClosed and #failedLogs==1,'live config: preparation failure never closes current runtime or loops errors')
    local closeAttempts,oldFrames=0,0
    local R=M.new({read=function() return ini(1) end,log=function() end,
        build=function() return {tick=function() error('new runtime must not run') end} end},ini(0),
        {tick=function() oldFrames=oldFrames+1 end,close=function() closeAttempts=closeAttempts+1;return false,'restore failed' end})
    R.tick(0);R.tick(1);R.tick(2);R.frame()
    H.check(closeAttempts==1 and oldFrames==1,'live config: hard restore failure keeps old runtime and never retries the same edit')
    local missing=true
    local S=M.new({read=function() if missing then return nil,'file unavailable' end;return ini(1) end,log=function() end,
        build=function() return nil end},ini(0),old)
    previousClosed=closed; S.tick(0);S.tick(1)
    H.check(closed==previousClosed,'live config: missing/truncated file cannot disable current settings')
    missing=false;S.tick(2);S.tick(3)
    H.check(closed==previousClosed+1,'live config: recovered stable file resumes normal application')
    local content=ini(0,1)
    local G=M.new({read=function() return content end,log=function() end,
        build=function() return nil end},content,nil)
    content=ini(0,0);G.tick(0);G.tick(1)
    H.check(not G.watching(),'live config: explicit watch disable stops file polling')
    content=ini(1,1);G.tick(2);G.tick(3)
    H.check(not G.watching(),'live config: reenable after explicit watch disable requires restart')
end
