-- dpstp: Monte Carlo check for the Best TP / Best WS tabs, plus LandSandBoat's pDIF.
--
-- The optimizer scores sets with expected values (fast enough for ~250,000 sets).
-- This module then simulates the current and the best set swing by swing, so you
-- see the spread the averages hide: TP rounding (rounds per weaponskill), multi-
-- attack procs, crits, and pDIF rolls.
--
-- pDIF follows LandSandBoat: scripts/globals/combat/physical_utilities.lua
-- (calculateMeleePDIF, wRatioCapPC, pDifWeaponCapTable), read from a CatsEyeXI
-- mimic server, not the live server's code.
--   ratio = ATT / DEF, capped per weapon type; +1 for a crit
--   PC "pDIF spike": with 0.5 < wRatio < 1.5 there is a chance pDIF is exactly 1.0
--   otherwise pDIF = random(lower, upper), capped per weapon type, x (1.00..1.05),
--   and crits x (1 + crit damage %)
--   level correction (enemy above you): ldf = -(levels, max 38) * 3/64 is added to
--   the ratio and to the pDIF cap, and the spike becomes 1.0 + ldf
local M = {};

-- [skill] = { ratio cap, pDIF cap } (pDifWeaponCapTable)
M.CAPS = {
    [0] = { 3, 3 }, [1] = { 3.875, 3.5 }, [2] = { 3.625, 3.25 }, [3] = { 3.625, 3.25 }, [4] = { 4.125, 3.75 },
    [5] = { 3.625, 3.25 }, [6] = { 4.125, 3.75 }, [7] = { 4.375, 4 }, [8] = { 4.125, 3.75 }, [9] = { 3.625, 3.25 },
    [10] = { 3.875, 3.5 }, [11] = { 3.625, 3.25 }, [12] = { 4.125, 3.75 },
    [25] = { 3.2375, 3.25 }, [26] = { 3.475, 3.5 },
};

local function clamp(v, lo, hi) if v < lo then return lo; end if v > hi then return hi; end return v; end

-- wRatioCapPC
local function caps_pc(w, final)
    local up, lo;
    if w < 0.5 then up = w + 0.5;
    elseif w < 0.7 then up = 1;
    elseif w < 1.2 then up = w + 0.3;
    elseif w < 1.5 then up = w * 1.25;
    else up = math.min(w + 0.375, final); end
    if w < 0.38 then lo = 0;
    elseif w < 1.25 then lo = w * 1176 / 1024 - 448 / 1024;
    elseif w < 1.51 then lo = 1;
    elseif w < 2.44 then lo = w * 1176 / 1024 - 775 / 1024;
    else lo = w - 0.375; end
    return lo, up;
end

local function setup(ratio, skill, crit, ldf)
    ldf = ldf or 0;
    local c = M.CAPS[skill or 0] or M.CAPS[0];
    local base = clamp(ratio, 0, c[1]);
    local w = base + (crit and 1 or 0) + ldf;
    local final = c[2] + (crit and 1 or 0) + ldf;
    local spike = 0;
    if w > 0.5 and w < 1.5 then spike = clamp((0.5 - math.abs(w - 1)) * 1.2, 0, 1 / 3); end
    local lo, up = caps_pc(w, final);
    return spike, lo, up, final;
end

-- Expected pDIF (what the optimizer uses). critdmg in % (Crit. hit damage +N%).
function M.pdif_mean(ratio, skill, crit, critdmg, ldf)
    local spike, lo, up, final = setup(ratio, skill, crit, ldf);
    local mean;
    if up <= lo then
        mean = math.min(lo, final);
    elseif up <= final then
        mean = (lo + up) / 2;
    elseif lo >= final then
        mean = final;
    else
        -- uniform on [lo, up] clamped at final
        mean = ((final * final - lo * lo) / 2 + final * (up - final)) / (up - lo);
    end
    mean = math.max(0, mean) * 1.025;
    if crit then mean = mean * (1 + clamp(critdmg or 0, 0, 100) / 100); end
    return spike * math.max(0, 1.0 + (ldf or 0)) + (1 - spike) * mean;
end

-- One pDIF roll. rnd() returns [0, 1).
function M.pdif_roll(rnd, ratio, skill, crit, critdmg, ldf)
    local spike, lo, up, final = setup(ratio, skill, crit, ldf);
    if spike > 0 and rnd() <= spike then return math.max(0, 1.0 + (ldf or 0)); end
    local p = lo + (up - lo) * rnd();
    p = clamp(p, 0, final) * (1 + math.floor(rnd() * 6) * 0.01);
    if crit then p = p * (1 + clamp(critdmg or 0, 0, 100) / 100); end
    return p;
end

---------------------------------------------------------------------------- rng
-- Own generator (Park-Miller), so the game's math.random is never touched and
-- every run of the same sets gives the same answer.
local function new_rng(seed)
    local s = seed or 20261205;
    return function()
        s = (s * 16807) % 2147483647;
        return (s - 1) / 2147483646;
    end
end
M.new_rng = new_rng;

local function percentile(sorted, q)
    if #sorted == 0 then return 0; end
    local i = math.max(1, math.min(#sorted, math.floor(q * (#sorted - 1) + 1.5)));
    return sorted[i];
end

---------------------------------------------------------------------------- one swing
-- s: hit, crit, critdmg, ratio, skill, fstr (and dmg passed in)
-- off = the off-hand weapon (dual wield): its own hit rate / attack ratio / skill
local function swing(rnd, s, dmg, off)
    local hit, ratio, skill = s.hit, s.ratio, s.skill;
    if off then hit, ratio, skill = s.hit_sub or hit, s.ratio_sub or ratio, s.skill_sub or skill; end
    if rnd() >= hit then return 0, false; end
    local crit = rnd() < s.crit;
    local d = math.max(0, dmg + s.fstr);
    return math.floor(d * M.pdif_roll(rnd, ratio, skill, crit, s.critdmg, s.ldf)), true;
end

-- extra main-hand swings from Quad / Triple / Double Attack (Quad first)
local function multi(rnd, s)
    if rnd() < s.qa then return 3; end
    if rnd() < s.ta then return 2; end
    if rnd() < s.da then return 1; end
    return 0;
end

-- LSB getHitCount: swings (1..m) of an "occasionally attacks m times" weapon
local OAX_CDF = {
    [2] = { 55, 100 }, [3] = { 30, 80, 100 }, [4] = { 20, 50, 80, 100 }, [5] = { 10, 30, 60, 90, 100 },
    [6] = { 10, 30, 50, 70, 90, 100 }, [7] = { 5, 20, 45, 70, 85, 95, 100 }, [8] = { 5, 20, 45, 70, 85, 95, 98, 100 },
};
local function oax_roll(rnd, m)
    local c = OAX_CDF[m];
    if c == nil then return 1; end
    local r = rnd() * 100;
    for k, v in ipairs(c) do if r < v then return k; end end
    return m;
end

---------------------------------------------------------------------------- weaponskill
-- w: the WS set's numbers (dpbest evaluate_ws(...).sim). Damage of one WS at tp,
-- and the TP it gives back (LandSandBoat: first hit and off-hand/2nd fist give a
-- full hit's TP, other landed hits 10 TP x Store TP, all missed = 0).
function M.ws_roll(rnd, w, tp, dpws)
    if w == nil then return 0, 0; end
    local ws = w.ws;
    local L = dpws and dpws.lerp3;
    local ftp1 = (ws and L) and L(ws.f, tp) or w.ftp1;
    local ftp_rest = ws and (ws.r and ftp1 or 1.0) or w.ftp_rest;
    -- only weaponskills with a critical-hit row can crit
    local crit = w.crit;
    if ws and ws.crit and L then crit = clamp(w.crit_base + L(ws.crit, tp) / 100, 0, 1); end
    local hit = w.hit;
    if ws and ws.acc and L then hit = clamp(w.hit_base + L(ws.acc, tp) * 0.005, 0.20, 0.95); end
    local ratio = w.ratio;
    if ws and L and (ws.atkp or ws.ign) then
        local atk = w.atk_base * (1 + (ws.atkp and L(ws.atkp, tp) or 0) / 100);
        local def = w.def * (1 - (ws.ign and L(ws.ign, tp) or 0) / 100);
        ratio = atk / math.max(1, def);
    end
    -- off hand (dual wield): its own Accuracy / Attack, the same WS bonuses on top
    local hit_sub, ratio_sub = w.hit_sub or hit, w.ratio_sub or ratio;
    if w.hit_sub_base and ws and ws.acc and L then hit_sub = clamp(w.hit_sub_base + L(ws.acc, tp) * 0.005, 0.20, 0.95); end
    if w.atk_sub_base and ws and L and (ws.atkp or ws.ign) then
        local atk = w.atk_sub_base * (1 + (ws.atkp and L(ws.atkp, tp) or 0) / 100);
        local def = w.def * (1 - (ws.ign and L(ws.ign, tp) or 0) / 100);
        ratio_sub = atk / math.max(1, def);
    end
    local s = { hit = hit, crit = crit, critdmg = w.critdmg, ratio = ratio, skill = w.skill, fstr = w.fstr + w.wsc,
                hit_sub = hit_sub, ratio_sub = ratio_sub, skill_sub = w.skill_sub, ldf = w.ldf };
    local total, tp_hits, extra_hits = 0, 0, 0;
    if not w.physical then
        total = math.max(0, w.mdmg + w.fstr + w.wsc) * ftp1;
        tp_hits = 1;
    else
        local function one(dmg, ftp, off)
            local d, landed = swing(rnd, s, dmg, off);
            return d * ftp, landed;
        end
        local extra = multi(rnd, w);
        local off = w.off and 1 or 0;
        local n_main = math.min(w.hits + extra, 8 - off);
        local d, landed = one(w.mdmg, ftp1);
        total = d;
        if landed then tp_hits = 1; end
        for _ = 2, n_main do
            d, landed = one(w.mdmg, ftp_rest);
            total = total + d;
            if landed then extra_hits = extra_hits + 1; end
        end
        if w.off then
            -- off-hand weapon; H2H's second fist uses the main damage (sdmg is 0)
            d, landed = one((w.sdmg or 0) > 0 and w.sdmg or w.mdmg, ftp_rest, (w.sdmg or 0) > 0);
            total = total + d;
            if landed then tp_hits = tp_hits + 1; end
        end
    end
    local tp_back = math.floor(tp_hits * (w.tp_full or 0) + extra_hits * (w.tp_extra or 0));
    total = total * (1 + (w.wsd or 0) / 100);
    if ws and ws.ae then total = total * (0.80 + 0.20 * clamp((tp - 1000) / 1000, 0, 1)); end
    if w.granted then total = total * 1.10; end
    return math.floor(total), math.min(3000, tp_back);
end

---------------------------------------------------------------------------- runs
-- Job abilities used on cooldown (dpbest.attach_ja): x.ja = { groups = { { dur, recast } },
-- phases = { [mask] = sim numbers } }. Every group is used at the start of the fight
-- and again each time its recast is over; bit i of mask = group i is up at time t.
local function ja_mask(groups, t)
    local m = 0;
    for i, g in ipairs(groups) do
        if (t % g.recast) < g.dur then m = m + 2 ^ (i - 1); end
    end
    return m;
end
local function ja_phase(x, t)
    local ja = x and x.ja;
    if ja == nil then return x; end
    return ja.phases[ja_mask(ja.groups, t)] or x;
end
M.ja_mask = ja_mask;

-- Melee + weaponskills for `minutes` minutes of attacking (one long fight, cut into
-- one-minute windows). s = dpbest evaluate(...).sim, w = the WS set's .sim.
function M.run_tp(s, w, minutes, seed, dpws)
    local rnd = new_rng(seed);
    local window = 60;
    local t, tp, dmg_win, win_end = 0, s.ws_return or 0, 0, window;
    local per_min, rounds_hist, ws_dmgs, ws_tps = {}, {}, {}, {};
    local rounds_since, total_dmg, n_ws = 0, 0, 0;
    local ret_sum, ret_zero = 0, 0;
    local melee_sum, ws_sum = 0, 0;   -- damage by source (white damage vs weaponskills)
    local threshold = s.ws_at or 1000;
    local guard = 0;
    while #per_min < minutes and guard < 2000000 do
        guard = guard + 1;
        -- long runs hand the frame back to the game now and then (dpbest's background work)
        if M.yield_hook and guard % 512 == 0 then M.yield_hook(#per_min / math.max(1, minutes)); end
        -- one attack round (with the job abilities that are up now)
        local cs = ja_phase(s, t);
        local two = cs.dual or cs.h2h;
        local mx = multi(rnd, cs);
        local n_main = 1 + mx;
        if mx == 0 and cs.oax_m then n_main = math.min(oax_roll(rnd, cs.oax_m), two and 7 or 8); end
        local rdmg = 0;
        local addhit = cs.addhit or 0;   -- En-spell damage on a landed hit
        for sw = 1, n_main do
            local d, landed = swing(rnd, cs, cs.mdmg);
            rdmg = rdmg + d;
            if landed then
                tp = tp + cs.tp_hit; rdmg = rdmg + addhit;
                if sw == 1 then rdmg = rdmg + (cs.addround or 0); end   -- En-spell II
            end
        end
        if two then
            -- off hand / second fist: its own Quad / Triple / Double Attack roll (LSB)
            local mx2 = multi(rnd, cs);
            local n_sub = 1 + mx2;
            if mx2 == 0 and cs.oax_s then n_sub = oax_roll(rnd, cs.oax_s); end
            n_sub = math.min(n_sub, 8 - n_main);
            for _ = 1, math.max(1, n_sub) do
                local d, landed = swing(rnd, cs, cs.dual and cs.sdmg or cs.mdmg, cs.dual);
                rdmg = rdmg + d;
                if landed then tp = tp + cs.tp_hit; rdmg = rdmg + addhit; end
            end
        end
        tp = tp + (cs.regain or 0) / 3 * cs.seconds;   -- Regain: TP every 3 seconds
        tp = math.min(3000, tp);
        dmg_win = dmg_win + rdmg;
        melee_sum = melee_sum + rdmg;
        t = t + cs.seconds;
        rounds_since = rounds_since + 1;
        if tp >= threshold then
            local wd, back = M.ws_roll(rnd, ja_phase(w, t), tp, dpws);
            if w == nil then wd, back = cs.ws_fixed or 0, s.ws_return or 0; end
            dmg_win = dmg_win + wd;
            ws_sum = ws_sum + wd;
            ws_dmgs[#ws_dmgs + 1] = wd;
            ws_tps[#ws_tps + 1] = tp;
            rounds_hist[rounds_since] = (rounds_hist[rounds_since] or 0) + 1;
            rounds_since, n_ws = 0, n_ws + 1;
            -- the WS spends all your TP, then its landed hits give some back
            tp = back;
            ret_sum = ret_sum + back;
            if back == 0 then ret_zero = ret_zero + 1; end
            t = t + (s.ws_time or 1.5);
        end
        while t >= win_end and #per_min < minutes do
            per_min[#per_min + 1] = dmg_win / window;
            total_dmg = total_dmg + dmg_win;
            dmg_win = 0;
            win_end = win_end + window;
        end
    end
    local mean = total_dmg / math.max(1, #per_min * window);
    local samples = {};
    for i, v in ipairs(per_min) do samples[i] = v; end
    table.sort(per_min);
    local tp_sum = 0;
    for _, v in ipairs(ws_tps) do tp_sum = tp_sum + v; end
    local rlist = {};
    for r, n in pairs(rounds_hist) do rlist[#rlist + 1] = { rounds = r, pct = n / math.max(1, n_ws) * 100 }; end
    table.sort(rlist, function(a, b) return a.rounds < b.rounds; end);
    return {
        mean = mean, p10 = percentile(per_min, 0.10), p50 = percentile(per_min, 0.50), p90 = percentile(per_min, 0.90),
        samples = samples, rounds = rlist, ws_count = n_ws, ws_per_min = n_ws / math.max(1, #per_min),
        avg_ws_tp = n_ws > 0 and tp_sum / n_ws or 0,
        avg_ws_return = n_ws > 0 and ret_sum / n_ws or 0,
        ws_return_zero_pct = n_ws > 0 and ret_zero / n_ws * 100 or 0,
        ws_share = (melee_sum + ws_sum) > 0 and ws_sum / (melee_sum + ws_sum) or 0,   -- of all damage dealt
    };
end

-- n weaponskills at tp with the WS set's numbers.
function M.run_ws(w, tp, n, seed, dpws)
    local rnd = new_rng(seed);
    -- job abilities on cooldown: each weaponskill at a random moment of the fight
    -- (its own random numbers, so the sets compared still share the same rolls)
    local rnd_t = w and w.ja and new_rng(seed + 1) or nil;
    local list, sum, zero = {}, 0, 0;
    for i = 1, n do
        if M.yield_hook and i % 512 == 0 then M.yield_hook(i / n); end
        local wi = rnd_t and ja_phase(w, rnd_t() * 36000) or w;
        local d = M.ws_roll(rnd, wi, tp, dpws);
        list[i] = d;
        sum = sum + d;
        if d == 0 then zero = zero + 1; end
    end
    local samples = {};
    for i = 1, n do samples[i] = list[i]; end
    table.sort(list);
    return {
        mean = sum / math.max(1, n), p10 = percentile(list, 0.10), p50 = percentile(list, 0.50),
        p90 = percentile(list, 0.90), zero_pct = zero / math.max(1, n) * 100, samples = samples,
    };
end

-- How often a sample from b beats one from a (paired by index, ties count half).
function M.win_rate(a, b)
    local n = math.min(#a, #b);
    if n == 0 then return 0.5; end
    local w = 0;
    for i = 1, n do
        if b[i] > a[i] then w = w + 1; elseif b[i] == a[i] then w = w + 0.5; end
    end
    return w / n;
end

return M;
