-- dpstp: "Best set" optimizer.
--
-- Scores every usable item in your bags / wardrobes with a DPS model and searches
-- for the combination of armour and accessories that hits hardest, with your
-- current weapons. The model is the same TP / delay maths the rest of DPSTP uses:
--
--   * attack round delay = (main + sub) x (1 - DW) x (1 - haste), floored at 20%
--     (so Dual Wield past the cap, and haste past 25%, are wasted - and the search
--     knows it)
--   * hit chance from your ACC vs a reference enemy EVA, damage from ATT vs DEF,
--     STR (fSTR), crits, and Double / Triple / Quad Attack
--   * TP per hit from the delay-reduced weapon delay and Store TP, so Store TP
--     shortens the time to the next weaponskill
--   * one weaponskill per 1000 TP (hits x fTP x WSD)
--
-- Item stats come from: the game's own item text, LandSandBoat's item tables (via
-- dpstp.lua) for Dual Wield / Haste / Store TP, and the decoded augments.
--
-- Two modes (two tabs):
--   'tp' - the set you melee in: fastest TP and melee damage. The weaponskill's
--          damage is held fixed (you swap to your WS set to use it).
--   'ws' - the set you weaponskill in: the damage of one weaponskill, using the
--          CatsEyeXI numbers in dpws.lua (stat modifiers, fTP at your TP, hits,
--          attack / crit / accuracy bonuses, replication and the Aeonic curve).
local M = {};
local H;                       -- helpers handed over by dpstp.lua (M.setup)
local okws, dpws = pcall(require, 'dpws');
if not okws or type(dpws) ~= 'table' then dpws = nil; end
M.dpws = dpws;
local okf, dpfood = pcall(require, 'dpfood');
if not okf or type(dpfood) ~= 'table' then dpfood = nil; end
M.dpfood = dpfood;
local oka, dpam = pcall(require, 'dpam');
if not oka or type(dpam) ~= 'table' then dpam = nil; end
M.dpam = dpam;
local okgd, dpgeardb = pcall(require, 'dpgeardb');
if not okgd or type(dpgeardb) ~= 'table' then dpgeardb = nil; end
-- most swings of an "occasionally attacks X times" weapon (number, or dpstp's profile table)
local function oaxn(w)
    local o = w and w.oax or nil;
    if type(o) == 'table' then return o.max; end
    return o;
end
M.oaxn = oaxn;
local oks, dpsim = pcall(require, 'dpsim');
if not oks or type(dpsim) ~= 'table' then dpsim = nil; end
M.dpsim = dpsim;
-- (dpsim's long loops call this; M.yield is defined further down)
if dpsim ~= nil then dpsim.yield_hook = function() if M.yield then M.yield(); end end; end
-- Expected pDIF: LandSandBoat's formula when dpsim.lua is there, else the old ratio cap.
local function pdif_mean(ratio, skill, crit, critdmg, ldf)
    if dpsim then return dpsim.pdif_mean(ratio, skill, crit, critdmg, ldf); end
    ldf = ldf or 0;
    if crit then return math.max(0, math.min(ratio + 1.0 + ldf, 3.0 + ldf)) * (1 + (critdmg or 0) / 100); end
    return math.max(0, math.min(ratio + ldf, 2.0 + ldf));
end
-- Main-hand base damage. Hand-to-hand adds the fists' own damage, floor(H2H skill x 0.11) + 3
-- (LSB attack.cpp m_naturalH2hDamage; weaponskills.lua adds skill x 0.11 + 3 the same way).
local function main_dmg(ctx)
    return (ctx.main and ctx.main.damage or 0) + ((ctx.h2h and ctx.h2h_nat) or 0);
end
-- fSTR for players (LSB scripts/combat/physical_utilities.lua calculateMeleeStatFactor):
-- dSTR = STR - enemy VIT, clamped by the main weapon's damage rank, a stepped offset, / 4,
-- then capped at -rank .. rank + 8. Rank = floor(main weapon damage / 9) (+3 damage for H2H).
function M.fstr_pc(dstr, rank)
    rank = math.max(0, rank or 0);
    local d = math.max((7 + rank * 2) * -2, math.min((14 + rank * 2) * 2, dstr));
    local f;
    if d >= 12 then f = d + 4; elseif d >= 6 then f = d + 6; elseif d >= 1 then f = d + 7;
    elseif d >= -2 then f = d + 8; elseif d >= -7 then f = d + 9; elseif d >= -15 then f = d + 10;
    elseif d >= -21 then f = d + 12; else f = d + 13; end
    local lo = (rank == 0) and -1 or -rank;
    return math.max(lo, math.min(rank + 8, f / 4));
end
local function weapon_rank(ctx)
    local w = ctx.main;
    if w == nil then return 0; end
    return math.floor(((w.damage or 0) + (w.h2h and 3 or 0)) / 9);
end
local function fstr_ctx(ctx, str, vit) return M.fstr_pc((str or 0) - (vit or 0), weapon_rank(ctx)); end

local FOOD_FLAT = { 'str', 'dex', 'vit', 'agi', 'int', 'mnd', 'chr', 'acc', 'atk', 'store_tp', 'da', 'ta', 'wsd' };

local STATS7 = { 'str', 'dex', 'vit', 'agi', 'int', 'mnd', 'chr' };
local KEYS = { 'acc', 'atk', 'attp', 'str', 'dex', 'vit', 'agi', 'int', 'mnd', 'chr', 'da', 'ta', 'qa',
               'crit', 'critdmg', 'wsd', 'store_tp', 'dual_wield', 'haste', 'martial_arts',
               'addhit',   -- added damage on every landed melee hit (En-spells, Enlight): not on weaponskills
               'addround', -- added damage on the first hit of each round (En-spell II)
               'regain' }; -- TP every 3 seconds
M.KEYS = KEYS;

-- Slots the search is allowed to change. Weapons and the ranged slot stay as they are.
local SEARCH_SLOTS = { 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 3 };
local FIXED_SLOTS  = { 0, 1, 2 };
local SLOT_NAME = {
    [0] = 'Main', [1] = 'Sub', [2] = 'Range', [3] = 'Ammo', [4] = 'Head', [5] = 'Body',
    [6] = 'Hands', [7] = 'Legs', [8] = 'Feet', [9] = 'Neck', [10] = 'Waist', [11] = 'Ear 1',
    [12] = 'Ear 2', [13] = 'Ring 1', [14] = 'Ring 2', [15] = 'Back',
};
M.SLOT_NAME = SLOT_NAME;
M.SEARCH_SLOTS = SEARCH_SLOTS;

M.params = {
    eva      = nil,      -- enemy EVA set by hand (nil = estimated from enemy_lv / enemy_kind)
    def      = nil,      -- enemy DEF set by hand (nil = estimated)
    vit      = nil,      -- enemy VIT set by hand (fSTR; nil = estimated)
    enemy_lv = nil,      -- enemy level (nil = your level)
    enemy_kind = 'normal', -- 'normal' | 'def' | 'eva' | 'both' (high defense / evasion)
    enemy_name = nil,    -- the monster (from your /check or a fight): its /check bounds / calibration apply
    enemy_family = nil,  -- monster family id (VanaCore monster_families), nil = generic
    enemy_mjob = nil,    -- its jobs (job ids), nil = an average job
    enemy_sjob = nil,
    ws_name  = nil,      -- weaponskill to optimise for (nil = auto: your best one for the weapon)
    aftermath = 'auto',  -- relic / mythic / empyrean Aftermath: 'auto' | 'off' | 1000 | 2000 | 3000 (TP for its WS)
    ws_tp    = 1000,     -- TP you weaponskill at
    ws_tp_at = nil,      -- TP the weaponskill actually lands at (overflow; set by calculate_all from the TP set)
    joint    = true,     -- Calculate works out both sets together (WS at the TP the TP set really reaches)
    ws_granted = false,  -- the weapon grants this WS (relic / mythic ...): +10% damage on CatsEyeXI
    ws_hits  = 2,        -- fallback profile when the WS has no data
    ws_ftp   = 2.5,
    ws_time  = 1.5,      -- seconds a weaponskill takes
    food     = 'current',-- 'current' (keep what you're eating), 'best' (try every food you carry), 'none', or an item id
};


---------------------------------------------------------------------------- the enemy
-- Estimated enemy Evasion / Defense / VIT from its level (LandSandBoat mob formulas,
-- after studiogobli): Evasion = f(level, evasion rank) + AGI / 2, Defense =
-- f(level, defense rank) + 8 + VIT / 2. Stats = family rank + job rank (+ half for
-- the sub job). Most monsters are rank C; "high" uses rank A for that side.
M.ENEMY_KINDS = {
    { k = 'normal', n = 'Normal' },
    { k = 'def',    n = 'High defense' },
    { k = 'eva',    n = 'High evasion' },
    { k = 'both',   n = 'High defense + evasion' },
};
local RANK = { A = 1, B = 2, C = 3, D = 4, E = 5 };
local function def_eva_base(rank, lv)
    local hi = { { 153, 5.0 }, { 147, 4.9 }, { 142, 4.8 }, { 136, 4.7 }, { 126, 4.5 } };
    local lo = { { 6, 3.0 }, { 5, 2.9 }, { 5, 2.8 }, { 4, 2.7 }, { 4, 2.5 } };
    if lv > 50 then return hi[rank][1] + (lv - 50) * hi[rank][2]; end
    return lo[rank][1] + (lv - 1) * lo[rank][2];
end
local function stat_base(rank, lv)
    local t = { { 5, 0.50 }, { 4, 0.45 }, { 4, 0.40 }, { 3, 0.35 }, { 3, 0.30 } };
    return t[rank][1] + (lv - 1) * t[rank][2];
end
-- the enemy model (dpenemy.lua): family / job ranks, /check bounds, fight calibration
local oke, dpenemy = pcall(require, 'dpenemy');
if not oke or type(dpenemy) ~= 'table' then dpenemy = nil; end
M.dpenemy = dpenemy;
M.enemy_cal = {};      -- monster name -> calibration from your last fight with it

-- the family / jobs that apply: the named monster's own picks, else the generic ones
function M.enemy_setup(name)
    local P = M.params;
    local ms = (dpenemy and name and dpenemy.mob_settings[name]) or nil;
    if ms then return ms.family, ms.mjob, ms.sjob; end
    return P.enemy_family, P.enemy_mjob, P.enemy_sjob;
end

-- { eva, def, vit, agi, lv, kind, ... }
-- o.raw = true: the formula only (no /check bounds, no fight calibration)
function M.enemy_estimate(lv, kind, o)
    o = o or {};
    if dpenemy then
        local name = o.name;
        if name == nil and not o.raw then name = M.params.enemy_name; end
        local fam, mj, sj = M.enemy_setup(name);
        local est = dpenemy.estimate({ lv = lv, kind = kind, family = fam, mjob = mj, sjob = sj });
        if name and not o.raw then
            est = dpenemy.refine(est, dpenemy.checked[name], M.enemy_cal[name]);
            est.name = name;
        end
        return est;
    end
    lv = math.max(1, math.min(150, math.floor(tonumber(lv) or 75)));
    kind = kind or 'normal';
    local def_r = (kind == 'def' or kind == 'both') and RANK.A or RANK.C;
    local eva_r = (kind == 'eva' or kind == 'both') and RANK.A or RANK.C;
    local job = stat_base(RANK.C, lv) * 1.5;           -- main job + half a sub job
    local vit = math.floor(stat_base(def_r, lv) + job);
    local agi = math.floor(stat_base(eva_r, lv) + job);
    local eva = math.floor(def_eva_base(eva_r, lv) + agi / 2);
    local def = math.floor(def_eva_base(def_r, lv) + 8 + vit / 2);
    return { eva = eva, def = def, vit = vit, agi = agi, lv = lv, kind = kind };
end

local function new_state() return { result = nil, error = nil }; end
M.states = { tp = new_state(), ws = new_state() };
M.state = M.states.tp;     -- (old name)

---------------------------------------------------------------------------- helpers
local function clamp(v, lo, hi)
    if v < lo then return lo; end
    if v > hi then return hi; end
    return v;
end

local function zero_stats()
    local t = {};
    for _, k in ipairs(KEYS) do t[k] = 0; end
    return t;
end

---------------------------------------------------------------------------- item text
-- Lines that describe a conditional / pet / set effect never count.
local SKIP_LINE = { 'latent', 'set:', 'set bonus', 'pet:', 'avatar:', 'wyvern:', 'automaton:', 'luopan:',
    'enchantment:', 'during', 'when ', 'while ', 'vs. ', 'nighttime', 'daytime', 'weather', 'campaign',
    'assault', 'besieged', 'salvage', 'in areas', 'reives', 'ambuscade', 'odyssey', 'unity', 'dynamis',
    'if ', 'enhances', 'augments' };

local function bad_prefix(l, s, words)
    local before = l:sub(math.max(1, s - 14), s - 1);
    for _, w in ipairs(words) do
        if before:find(w) then return true; end
    end
    return false;
end

local function each_match(l, pat, fn)
    local init = 1;
    while true do
        local s, e, num = l:find(pat, init);
        if not s then break; end
        fn(s, e, num);
        init = e + 1;
    end
end

-- Parse the numbers DPSTP cares about out of an item's description.
-- (Dual Wield, Haste and Store TP are handled separately, by item ID.)
function M.parse_description(desc)
    local st = zero_stats();
    if desc == nil or desc == '' then return st; end
    -- a latent effect's stats follow its header on the next lines ("Latent Effect (under
    -- Lv.31):\nAccuracy+50"): stop at the header (M.apply_latents counts latents)
    local lat_at = desc:lower():find('latent', 1, true);
    if lat_at then desc = desc:sub(1, lat_at - 1); end
    for raw in (desc .. '\n'):gmatch('([^\r\n]*)[\r\n]') do
        local l = raw:lower();
        local skip = false;
        for _, k in ipairs(SKIP_LINE) do
            if l:find(k, 1, true) then skip = true; break; end
        end
        if not skip then
            for _, k in ipairs(STATS7) do
                each_match(l, '%f[%a]' .. k .. '%s*([%+%-]%d+)', function(s, e, n)
                    st[k] = st[k] + tonumber(n);
                end);
            end
            -- Accuracy / Acc. (melee only: ranged, magic and weaponskill accuracy are different stats)
            each_match(l, '%f[%a]acc[a-z]*%.?%s*([%+%-]%d+)', function(s, e, n)
                if not bad_prefix(l, s, { 'rang', 'rng', 'mag', 'skill', 'ws ', 'r%.' }) then
                    st.acc = st.acc + tonumber(n);
                end
            end);
            -- Attack (flat or %), not Ranged Attack, Double/Triple/Quad Attack, Magic Attack
            each_match(l, '%f[%a]at[tk][a-z]*%.?%s*([%+%-]%d+)(%%?)', function(s, e, n)
                if not bad_prefix(l, s, { 'rang', 'rng', 'mag', 'doub', 'trip', 'quad', 'pet', 'skill', 'r%.' }) then
                    local pct = l:sub(e, e) == '%';
                    -- (e points at the % when present, because each_match's pattern ends with it)
                    if pct then st.attp = st.attp + tonumber(n); else st.atk = st.atk + tonumber(n); end
                end
            end);
            each_match(l, 'double%s*at[tk][%a%.]*"?%s*([%+%-]%d+)', function(s, e, n) st.da = st.da + tonumber(n); end);
            each_match(l, 'triple%s*at[tk][%a%.]*"?%s*([%+%-]%d+)', function(s, e, n) st.ta = st.ta + tonumber(n); end);
            each_match(l, 'quad[a-z]*%s*at[tk][%a%.]*"?%s*([%+%-]%d+)', function(s, e, n) st.qa = st.qa + tonumber(n); end);
            each_match(l, 'crit[%a%.]*%s*hit%s*rate%s*([%+%-]%d+)', function(s, e, n) st.crit = st.crit + tonumber(n); end);
            each_match(l, 'crit[%a%.]*%s*hit%s*damage%s*([%+%-]%d+)', function(s, e, n) st.critdmg = st.critdmg + tonumber(n); end);
            each_match(l, 'weapon%s*skill%s*damage"?%s*([%+%-]%d+)', function(s, e, n) st.wsd = st.wsd + tonumber(n); end);
        end
    end
    return st;
end

---------------------------------------------------------------------------- per-item stats
local desc_cache = {};

-- Item stats as the CatsEyeXI server has them (dpsrvstats.lua, read from the item
-- pages on catseyexi.com). When an item is listed there, those numbers are used
-- instead of reading its description; latent effects are not counted either way.
local okbf, dpbuffs = pcall(require, 'dpbuffs');
if not okbf or type(dpbuffs) ~= 'table' then dpbuffs = nil; end
M.dpbuffs = dpbuffs;
do
    local okch, dpchar = pcall(require, 'dpchar');
    M.dpchar_names = (okch and type(dpchar) == 'table') and dpchar.SKILL_NAMES or {};
end

local oksrv, SRV = pcall(require, 'dpsrvstats');
if not oksrv or type(SRV) ~= 'table' then SRV = nil; end
M.server_stats = SRV;

-- Everything an item contributes: server stats (else description + the addon's
-- tables) + decoded augments. Returns stats, aug_info ({ decoded, unknown }).
function M.item_stats(item, res, id)
    local srv = SRV and id and SRV[id] or nil;
    if srv ~= nil then
        local st = {};
        for _, k in ipairs(KEYS) do st[k] = srv[k] or 0; end
        local aug = H.decode_augments(item) or { stats = {}, decoded = {}, unknown = {} };
        for k, v in pairs(aug.stats or {}) do
            if st[k] ~= nil then st[k] = st[k] + v; end
        end
        st._lat = srv.lat;   -- latent effects, applied per calculation (M.apply_latents)
        st._set = srv.set;   -- set bonus group (sum_assign)
        return st, aug;
    end
    local base = desc_cache[id];
    if base == nil then
        base = M.parse_description(H.description(res));
        desc_cache[id] = base;
    end
    local st = {};
    for _, k in ipairs(KEYS) do st[k] = base[k] or 0; end

    -- Haste / Dual Wield / Store TP: the addon's own item tables first, then text.
    st.haste      = H.item_haste(res) or 0;
    st.dual_wield = H.item_dual_wield(res) or 0;
    st.store_tp   = H.item_store_tp(res) or 0;
    st.martial_arts = H.item_martial_arts and H.item_martial_arts(res) or 0;

    local aug = H.decode_augments(item) or { stats = {}, decoded = {}, unknown = {} };
    for k, v in pairs(aug.stats or {}) do
        if st[k] ~= nil then st[k] = st[k] + v; end
    end
    return st, aug;
end

---------------------------------------------------------------------------- background work
-- Calculate and Simulate run in a coroutine, a slice at a time from the frame
-- callback (M.tick), so the game keeps drawing instead of freezing. M.yield() inside
-- the work hands the frame back once the slice is used up; outside a job it does nothing.
local JOB = nil;
M.SLICE = 0.012;            -- seconds of work per frame
local slice_start, ycount = 0, 0;
function M.busy() return JOB ~= nil; end
function M.job() return JOB; end
-- progress: the stage runs from a to b (0..1) of the whole job
function M.stage(a, b, text)
    local J = JOB;
    if J == nil then return; end
    J.a, J.b, J.frac = a, b, math.max(J.frac or 0, a);
    if text then J.text = text; end
end
function M.yield(sub)
    local J = JOB;
    if J == nil or coroutine.running() ~= J.co then return; end
    if J.cancel then error('Cancelled.', 0); end
    if sub then J.frac = math.max(J.frac or 0, (J.a or 0) + ((J.b or 1) - (J.a or 0)) * math.min(1, sub)); end
    if os.clock() - slice_start >= M.SLICE then coroutine.yield(); end
end
-- cheap check for hot loops: looks at the clock every 32 calls
local function maybe_yield()
    if JOB == nil then return; end
    ycount = ycount + 1;
    if ycount >= 32 then ycount = 0; M.yield(); end
end
function M.start_job(label, fn, done)
    if JOB ~= nil then return false; end
    JOB = { label = label, frac = 0, a = 0, b = 1, text = '', t0 = os.clock(), done = done, work = 0 };
    JOB.co = coroutine.create(fn);
    return true;
end
function M.cancel_job() if JOB ~= nil then JOB.cancel = true; end end
-- M.paused: set by the addon each frame (a reason string, e.g. while you fight or the
-- window is hidden); the job waits without using any CPU. A cancel still goes through.
M.paused = nil;
function M.tick()
    local J = JOB;
    if J == nil then return; end
    J.paused = (not J.cancel) and M.paused or nil;
    if J.paused then return; end
    slice_start = os.clock();
    local ok, err = coroutine.resume(J.co);
    J.work = J.work + (os.clock() - slice_start);
    if not ok or coroutine.status(J.co) == 'dead' then
        JOB = nil;
        J.secs, J.ok, J.err = os.clock() - J.t0, ok, (not ok) and tostring(err) or nil;
        M.last_job = J;
        if J.done then pcall(J.done, ok, err, J); end
    end
end

---------------------------------------------------------------------------- the DPS model
local function multi_attack_extra(t)
    local qa = clamp((t.qa or 0) / 100, 0, 1);
    local ta = clamp((t.ta or 0) / 100, 0, 1);
    local da = clamp((t.da or 0) / 100, 0, 1);
    -- retail order: Quad, then Triple, then Double
    return qa * 3 + (1 - qa) * (ta * 2 + (1 - ta) * da);
end

-- gear = summed gear stats of the whole set (weapons included). Returns a table
-- with .dps (the score), plus every intermediate value for the UI.
-- gear + the buffs the calculation counts (dpbuffs.lua); a scratch table per caller
local function with_buffs(gear, ctx, slot, which)
    local bf = ctx[which or 'buff'];
    if bf == nil then return gear; end
    local g = ctx[slot];
    if g == nil then g = {}; ctx[slot] = g; end
    -- a job-ability phase (M.attach_ja): from the uptime average to on / off
    local d = ctx._jadelta and ctx._jadelta[which or 'buff'] or nil;
    if d ~= nil then
        for _, k in ipairs(KEYS) do g[k] = (gear[k] or 0) + (bf[k] or 0) + (d[k] or 0); end
    else
        for _, k in ipairs(KEYS) do g[k] = (gear[k] or 0) + (bf[k] or 0); end
    end
    return g;
end

-- Job abilities used on cooldown (ctx.ja_groups, dpbuffs.compute): the search counts
-- them at their uptime. For the simulation the set is evaluated once for every
-- on / off combination; e.sim.ja = { groups = { { dur, recast } }, phases = { [mask] = sim } }
-- (bit i of mask = group i is up). gear = the summed set, evalf = the evaluator used.
local MAX_JA_GROUPS = 4;
function M.attach_ja(e, gear, ctx, evalf)
    local G = ctx.ja_groups;
    if e == nil or e.sim == nil or G == nil or #G == 0 or #G > MAX_JA_GROUPS then return e; end
    local save_ja = ctx.ja_haste;
    local phases, groups = {}, {};
    for i, g in ipairs(G) do groups[i] = { dur = g.dur, recast = g.recast, u = g.u, names = g.names }; end
    local ok, err = pcall(function()
        for mask = 0, 2 ^ #G - 1 do
            local d, dws, dja = {}, {}, 0;
            for i, g in ipairs(G) do
                local on = (math.floor(mask / 2 ^ (i - 1)) % 2 == 1) and 1 or 0;
                local f = on - g.u;
                for k, v in pairs(g.add) do d[k] = (d[k] or 0) + f * v; end
                for k, v in pairs(g.add_ws) do dws[k] = (dws[k] or 0) + f * v; end
                dja = dja + f * (g.ja or 0);
            end
            ctx._jadelta = { buff = d, buff_ws = dws };
            if ctx.ja_plan and save_ja ~= nil then ctx.ja_haste = save_ja + dja; end
            local ev = evalf(gear, ctx);
            phases[mask] = ev and ev.sim or nil;
        end
    end);
    ctx._jadelta, ctx.ja_haste = nil, save_ja;
    if ok then e.sim.ja = { groups = groups, phases = phases }; end
    return e;
end

local function evaluate(gear, ctx)
    gear = with_buffs(gear, ctx, '_bg_tp');
    -- Aftermath up (ctx._am_on, set by evaluate_tp): its stats on top
    local am = ctx._am_on;
    if am ~= nil then
        local g = ctx._bg_am;
        if g == nil then g = {}; ctx._bg_am = g; end
        for _, k in ipairs(KEYS) do g[k] = (gear[k] or 0) + (am[k] or 0); end
        gear = g;
    end
    local b = ctx.bare;
    local str = b.str + gear.str;
    local acc = b.acc + gear.acc + math.floor((b.dex + gear.dex) * (ctx.dex_acc or 0));
    local atk = (b.atk + gear.atk + str * (ctx.str_atk or 0)) * (1 + gear.attp / 100);
    local f = ctx.food;
    if f and dpfood then acc = acc + dpfood.pct(acc, f.accp, f.acc_cap); atk = atk + dpfood.pct(atk, f.attp, f.atk_cap); end

    -- haste / dual wield / delay (same rules as compute_calculation)
    local gear_haste = clamp(gear.haste, -100, 25);
    local magic = clamp(ctx.magic_haste, -100, 43.75);
    local ja = clamp(ctx.ja_haste + (am and am.ja_haste or 0), -30, 30);   -- CatsEyeXI: job ability haste caps at 30%
    local total_haste = clamp(gear_haste + magic + ja, -100, 80);
    local dw = 0;
    if ctx.dual then dw = clamp(ctx.trait_dw + gear.dual_wield, 0, 95); end

    local dmult = 1 + (ctx.delayp or 0) / 100;   -- Sword Strap, Blitzer's Roll
    local required_dw = 0;
    local speed = (1 - total_haste / 100) * dmult;
    if speed > 0.20 then
        required_dw = clamp(math.ceil((1 - (0.20 / speed)) * 100 - 0.0001), 0, 95);
    end
    local eff_dw = math.min(dw, required_dw);

    local mdelay = ctx.main.delay;
    local sdelay = ctx.dual and ctx.sub.delay or 0;
    local round_delay, avg_mod;
    if ctx.h2h then
        -- LSB: Martial Arts off the delay; TP per hit from half of it.
        local ma = (ctx.ma_base or 0) + (gear.martial_arts or 0);
        round_delay = clamp((mdelay - ma) * (1 - total_haste / 100) * dmult, mdelay * 0.20, mdelay * 2);
        avg_mod = math.floor(clamp((mdelay - ma) * dmult, mdelay * 0.20, mdelay * 2) / 2);
    elseif ctx.dual then
        local both = mdelay + sdelay;
        round_delay = clamp(both * (1 - eff_dw / 100) * (1 - total_haste / 100) * dmult, both * 0.20, both * 2);
        avg_mod = math.floor(clamp(both * (100 - dw) / 100 * dmult, both * 0.20, both * 2) / 2);
    else
        round_delay = clamp(mdelay * (1 - total_haste / 100) * dmult, mdelay * 0.20, mdelay * 2);
        avg_mod = math.floor(clamp(mdelay * dmult, mdelay * 0.20, mdelay * 2));
    end
    local seconds = round_delay / 60;

    -- Store TP -> TP per hit (server formula passed in by dpstp.lua)
    local stp = b.store_tp + gear.store_tp;
    local tp_hit = H.tp_with_stp(H.base_tp_from_delay(avg_mod), stp);

    -- hit chance: 75% + 1% per 2 ACC over the enemy's EVA, 20..95%
    local hit = clamp(0.75 + (acc + (ctx.lvl_acc or 0) - ctx.eva) * 0.005, 0.20, 0.95);

    local ratio = clamp(atk / ctx.def, 0.1, 10);
    local skill = ctx.skill or 0;
    local pdif = pdif_mean(ratio, skill, false, 0, ctx.ldf);
    local cpdif = pdif_mean(ratio, skill, true, gear.critdmg or 0, ctx.ldf);   -- crit damage included
    local dstr = str - ctx.vit;
    local fstr = M.fstr_pc(dstr, weapon_rank(ctx));
    local crit = clamp(0.05 + gear.crit / 100, 0, 1);

    -- off hand: its own Accuracy / Attack (off-hand skill, STR x 0.5)
    local hit_s, ratio_s, pdif_s, cpdif_s, acc_s, atk_s = hit, ratio, pdif, cpdif, acc, atk;
    if ctx.dual then
        acc_s = acc + (ctx.sub_acc_delta or 0);
        hit_s = clamp(0.75 + (acc_s + (ctx.lvl_acc or 0) - ctx.eva) * 0.005, 0.20, 0.95);
        atk_s = (b.atk + (ctx.sub_atk_delta or 0) + gear.atk + str * M.STR_ATK_OFFHAND) * (1 + gear.attp / 100);
        if f and dpfood then atk_s = atk_s + dpfood.pct(atk_s, f.attp, f.atk_cap); end
        ratio_s = clamp(atk_s / ctx.def, 0.1, 10);
        pdif_s = pdif_mean(ratio_s, ctx.sub_skill or skill, false, 0, ctx.ldf);
        cpdif_s = pdif_mean(ratio_s, ctx.sub_skill or skill, true, gear.critdmg or 0, ctx.ldf);
    end

    local function swing(dmg, off)
        local d = dmg + fstr;
        if d < 0 then d = 0; end
        if off then return hit_s * ((1 - crit) * d * pdif_s + crit * d * cpdif_s); end
        return hit * ((1 - crit) * d * pdif + crit * d * cpdif);
    end

    -- Quad / Triple / Double Attack: LSB rolls them for every hand (main, off hand,
    -- both fists), each on its own; a round is 8 swings at most.
    local extra = multi_attack_extra(gear);
    local extra0 = extra;
    local main_swing = swing(main_dmg(ctx));
    if am ~= nil then
        -- mythic: a main-hand attack that didn't multi-attack becomes 2 (3) attacks
        if am.occ2 or am.occ3 then
            local q, t, d = clamp((gear.qa or 0) / 100, 0, 1), clamp((gear.ta or 0) / 100, 0, 1), clamp((gear.da or 0) / 100, 0, 1);
            local none = (1 - q) * (1 - t) * (1 - d);
            extra = extra + none * ((am.occ2 or 0) / 100 + 2 * (am.occ3 or 0) / 100);
        end
        -- empyrean: hits that deal double (triple) damage
        if am.dbl or am.trip then main_swing = main_swing * (1 + (am.dbl or 0) / 100 + 2 * (am.trip or 0) / 100); end
    end
    -- "Occasionally attacks X times" weapons (LSB): a hand that didn't Quad / Triple /
    -- Double Attack (or mythic Aftermath) swings 1..X times; a round is 8 swings at most.
    local oax_m, oax_s = 0, 0;
    local none = 1;
    if dpgeardb ~= nil and (oaxn(ctx.main) or (ctx.dual and oaxn(ctx.sub))) then
        local q_, t_, d_ = clamp((gear.qa or 0) / 100, 0, 1), clamp((gear.ta or 0) / 100, 0, 1), clamp((gear.da or 0) / 100, 0, 1);
        none = (1 - q_) * (1 - t_) * (1 - d_);
        local two = ctx.dual or ctx.h2h;
        if oaxn(ctx.main) then
            local p_am = am and (1 - (1 - (am.occ3 or 0) / 100) * (1 - (am.occ2 or 0) / 100)) or 0;
            oax_m = none * (1 - p_am) * (dpgeardb.oax_mean(oaxn(ctx.main), two and 7 or 8) - 1);
            extra = extra + oax_m;
        end
        if ctx.dual and oaxn(ctx.sub) then
            oax_s = none * (dpgeardb.oax_mean(oaxn(ctx.sub), 7) - 1);
        end
    end
    local dmg_round = main_swing * (1 + extra);
    local landed = hit * (1 + extra);
    local extra_s = 0;
    if ctx.dual then
        -- off hand: its own Quad / Triple / Double Attack roll, then its own extra swings
        extra_s = extra0 + oax_s;
        dmg_round = dmg_round + swing(ctx.sub.damage, true) * (1 + extra_s);
        landed = landed + hit_s * (1 + extra_s);
    elseif ctx.h2h then
        -- hand-to-hand swings the second fist every round (the same weapon: same extra swings)
        if oaxn(ctx.main) and dpgeardb ~= nil then oax_s = none * (dpgeardb.oax_mean(oaxn(ctx.main), 7) - 1); end
        extra_s = extra0 + oax_s;
        dmg_round = dmg_round + main_swing * (1 + extra_s);
        landed = landed + hit * (1 + extra_s);
    end
    -- En-spells / Enlight: their damage on every landed hit (no pDIF, no crit)
    local addhit = gear.addhit or 0;
    if addhit > 0 then dmg_round = dmg_round + addhit * landed; end
    local addround = gear.addround or 0;   -- En-spell II: the first hit of a round
    if addround > 0 then dmg_round = dmg_round + addround * hit; end
    -- Regain: TP every 3 seconds, so this much per round
    local tp_round = tp_hit * landed + (gear.regain or 0) / 3 * seconds;

    -- weaponskill at ctx.ws_tp. You start each cycle with the TP the last WS gave
    -- back (worked out from the WS gear; else the return last seen in game).
    local ws_return = (ctx.ws_sim and ctx.ws_sim.tp_ret) or ctx.ws_return or 0;
    local tp_needed = math.max(1, (ctx.ws_tp or 1000) - ws_return);
    local rounds_c = tp_needed / math.max(1, tp_round);
    local rounds = math.ceil(rounds_c - 1e-9);
    -- the WS itself is done in the WS set, so its damage is a constant here
    local ws_dmg = ctx.ws_fixed or (ctx.ws_hits * swing(main_dmg(ctx)) * ctx.ws_ftp * (1 + gear.wsd / 100));
    local cycle = rounds * seconds + ctx.ws_time;
    local dps = (rounds * dmg_round + ws_dmg) / cycle;
    local cycle_c = rounds_c * seconds + ctx.ws_time;
    local dps_c = (rounds_c * dmg_round + ws_dmg) / cycle_c;
    -- 1000 TP from 0, and from what the WS gives back.
    --   base:    every swing lands, one swing per hand a round (TP a swing only)
    --   average: hit rate, Double / Triple / Quad Attack and multi-hit weapons included
    local hands = (ctx.dual or ctx.h2h) and 2 or 1;
    local swings_round = (1 + extra) + ((ctx.dual or ctx.h2h) and (1 + extra_s) or 0);
    local after_ws = math.max(0, 1000 - ws_return);
    local swings_1k = math.ceil(1000 / math.max(1, tp_hit) - 1e-9);
    local swings_1k_ws = math.ceil(after_ws / math.max(1, tp_hit) - 1e-9);
    local rounds_1k = 1000 / math.max(1, tp_round);
    local rounds_1k_ws = after_ws / math.max(1, tp_round);
    local base_r_1k, base_r_1k_ws = math.ceil(swings_1k / hands), math.ceil(swings_1k_ws / hands);

    return {
        score = dps + dps_c * 0.001,          -- the continuous term only breaks ties
        dps = dps, melee_dps = dmg_round / seconds, ws_dmg = ws_dmg,
        acc = acc, atk = atk, str = str, hit = hit, crit = crit, extra = extra, extra_sub = extra_s, oax_main = oax_m, oax_sub = oax_s,
        acc_sub = ctx.dual and acc_s or nil, atk_sub = ctx.dual and atk_s or nil, hit_sub = ctx.dual and hit_s or nil,
        round_delay = round_delay, seconds = seconds, dw = dw, required_dw = required_dw,
        total_haste = total_haste, gear_haste = gear.haste, tp_hit = tp_hit, tp_round = tp_round,
        rounds = rounds, stp = stp, dmg_round = dmg_round, cycle = cycle, ws_return = ws_return,
        swings_1k = swings_1k, swings_1k_ws = swings_1k_ws, rounds_1k_ws = rounds_1k_ws, time_1k_ws = rounds_1k_ws * seconds,
        rounds_1k = rounds_1k, time_1k = rounds_1k * seconds, swings_round = swings_round,
        swings_1k_avg = rounds_1k * swings_round, swings_1k_ws_avg = rounds_1k_ws * swings_round,
        base_rounds_1k = base_r_1k, base_rounds_1k_ws = base_r_1k_ws, base_tp_round = tp_hit * hands,
        base_time_1k = base_r_1k * seconds, base_time_1k_ws = base_r_1k_ws * seconds,
        -- for the Monte Carlo check (dpsim.run_tp)
        sim = {
            hit = hit, crit = crit, critdmg = gear.critdmg or 0, ratio = ratio, skill = skill, fstr = fstr, ldf = ctx.ldf,
            hit_sub = hit_s, ratio_sub = ratio_s, skill_sub = ctx.sub_skill or skill,
            mdmg = main_dmg(ctx), sdmg = ctx.dual and ctx.sub.damage or 0, dual = ctx.dual, h2h = ctx.h2h,
            qa = clamp((gear.qa or 0) / 100, 0, 1), ta = clamp((gear.ta or 0) / 100, 0, 1), da = clamp((gear.da or 0) / 100, 0, 1),
            oax_m = oaxn(ctx.main), oax_s = ctx.dual and oaxn(ctx.sub) or (ctx.h2h and oaxn(ctx.main)) or nil,
            seconds = seconds, tp_hit = tp_hit, ws_return = ws_return, ws_at = ctx.ws_tp or 1000,
            addhit = addhit, addround = addround, regain = gear.regain or 0,
            ws_time = ctx.ws_time, ws_fixed = ws_dmg,
        },
    };
end
M._evaluate = evaluate;

-- Aftermath cycle (relic / mythic / empyrean weapon, ctx.am_plan): build plan.tp TP and
-- use the Aftermath weaponskill (its own WS set: plan.dmg, plan.ret TP back), then use
-- your damage weaponskill k times at ctx.ws_tp while Aftermath lasts (plan.dur s), then
-- build plan.tp TP again. Aftermath's stats count while it is up. k is the best whole
-- number. Continuous model (fractions of rounds); the gain over the same model without
-- Aftermath scales the normal DPS.
--   Mythic / empyrean level 2-3 can't be refreshed while it is up (LSB): the next
--   Aftermath WS must come after it ends. Relic / level 1 may refresh it early.
local function am_cycle(e0, e1, ctx, plan)
    local r0 = e0.tp_round / math.max(1e-6, e0.seconds);
    local m0 = e0.dmg_round / math.max(1e-6, e0.seconds);
    local r1 = e1.tp_round / math.max(1e-6, e1.seconds);
    local m1 = e1.dmg_round / math.max(1e-6, e1.seconds);
    local wst = ctx.ws_time or 2;
    local ws_main = e0.ws_dmg or 0;
    local ret_main = e0.ws_return or 0;
    local wtp = ctx.ws_tp or 1000;
    local T, D, ret_am = plan.tp, plan.dur, plan.ret or 0;
    local M0 = math.max(1, wtp - ret_main) / math.max(1e-6, r0);
    local base = (m0 * M0 + ws_main) / (M0 + wst);
    local best, bk, bu = nil, 0, 0;
    for k = 0, 120 do
        local need;
        if k == 0 then need = math.max(1, T - ret_am);
        else need = math.max(1, wtp - ret_am) + (k - 1) * math.max(1, wtp - ret_main) + math.max(1, T - ret_main); end
        local Dm = math.max(0, D - k * wst);   -- WS after it ends are fine too
        local Ma, Mb;
        if need <= r1 * Dm then
            if plan.can_early then Ma, Mb = need / math.max(1e-6, r1), 0; end
        else
            Ma, Mb = Dm, (need - r1 * Dm) / math.max(1e-6, r0);
        end
        if Ma ~= nil then
            local C = Ma + Mb + (k + 1) * wst;
            local dps = (m1 * Ma + m0 * Mb + k * ws_main + (plan.dmg or 0)) / C;
            if best == nil or dps > best then best, bk, bu = dps, k, Ma / C; end
        end
    end
    return best or 0, base, bk, bu;
end

local function evaluate_tp(gear, ctx)
    local plan = ctx.am_plan;
    local e0 = evaluate(gear, ctx);
    if plan == nil then return e0; end
    ctx._am_on = plan.st;
    local e1 = evaluate(gear, ctx);
    ctx._am_on = nil;
    local dps_am, base, k, up = am_cycle(e0, e1, ctx, plan);
    local g = (base > 0) and dps_am / base or 1;
    e0.am = { gain = g, k = k, uptime = up, plan = plan, dps_none = e0.dps, melee_on = e1.melee_dps, hit_on = e1.hit };
    e0.dps = e0.dps * g;
    e0.score = e0.score * g;
    return e0;
end
M._evaluate_tp = evaluate_tp;

-- Damage of one weaponskill (ctx.ws = a dpws.lua entry, or nil for the fallback profile).
--   per hit: (weapon D + fSTR + WSC) x fTP x pDIF, the first hit at the WS's fTP and the
--   rest at 1.0 (unless it replicates), plus Double/Triple/Quad Attack and the off-hand
--   hit, at most 8 hits; then WSD, the Aeonic TP curve and the granting-weapon bonus.
-- Delay used for TP per hit (same rule as evaluate's avg_mod): DW and H2H halve it.
local function tp_delay(gear, ctx)
    local dmult = 1 + (ctx.delayp or 0) / 100;
    local mdelay = ctx.main.delay;
    if ctx.h2h then
        local ma = (ctx.ma_base or 0) + (gear.martial_arts or 0);
        return math.floor(clamp((mdelay - ma) * dmult, mdelay * 0.20, mdelay * 2) / 2);
    elseif ctx.dual then
        local dw = clamp(ctx.trait_dw + gear.dual_wield, 0, 95);
        local both = mdelay + ctx.sub.delay;
        return math.floor(clamp(both * (100 - dw) / 100 * dmult, both * 0.20, both * 2) / 2);
    end
    return math.floor(clamp(mdelay * dmult, mdelay * 0.20, mdelay * 2));
end

-- TP you keep after a weaponskill (LandSandBoat; battleutils::TakeWeaponskillDamage
-- and weaponskills.lua): the WS empties your TP, then gives some back, using the
-- Store TP of the gear you WS in:
--   first hit landed            full TP of one melee hit
--   off-hand / 2nd fist landed  full TP of one melee hit (DW / H2H)
--   every other hit landed      10 TP x Store TP
--   magical WS                  one full hit
-- All hits miss: 0 TP.
local function ws_tp_values(gear, ctx)
    local stp = ctx.bare.store_tp + gear.store_tp;
    return H.tp_with_stp(H.base_tp_from_delay(tp_delay(gear, ctx)), stp), 10 * (1 + stp / 100);
end

local function evaluate_ws(gear, ctx)
    gear = with_buffs(gear, ctx, '_bg_ws', 'buff_ws');
    local b = ctx.bare;
    local ws = ctx.ws;
    local tp = ctx.ws_tp_at or ctx.ws_tp or 1000;
    local L = dpws and dpws.lerp3 or function(v) return type(v) == 'table' and v[1] or v; end;
    local stats = {};
    for _, k in ipairs(STATS7) do stats[k] = (b[k] or 0) + (gear[k] or 0); end
    local acc = b.acc + gear.acc + math.floor(stats.dex * (ctx.dex_acc or 0));
    local atk = (b.atk + gear.atk + stats.str * (ctx.str_atk or 0)) * (1 + gear.attp / 100);
    local f = ctx.food;
    if f and dpfood then acc = acc + dpfood.pct(acc, f.accp, f.acc_cap); atk = atk + dpfood.pct(atk, f.attp, f.atk_cap); end

    local cls = ws and ws.c or 'P';
    local hits = ws and ws.h or ctx.ws_hits;
    local ftp1 = ws and L(ws.f, tp) or ctx.ws_ftp;
    local ftp_rest = ws and (ws.r and ftp1 or 1.0) or ctx.ws_ftp;
    local wsc = 0;
    if ws then for k, v in pairs(ws.s or {}) do wsc = wsc + v * (stats[k] or 0); end end

    local watk = atk * (ws and ws.a or 1) * (1 + ((ws and ws.atkp) and L(ws.atkp, tp) or 0) / 100);
    local def = ctx.def * (1 - ((ws and ws.ign) and L(ws.ign, tp) or 0) / 100);
    local acc_bonus = (ws and ws.acc) and L(ws.acc, tp) or 0;
    local hit = clamp(0.75 + (acc + acc_bonus + (ctx.lvl_acc or 0) - ctx.eva) * 0.005, 0.20, 0.95);
    local ratio = clamp(watk / math.max(1, def), 0.1, 10);
    local skill = ctx.skill or 0;
    local pdif = pdif_mean(ratio, skill, false, 0, ctx.ldf);
    local cpdif = pdif_mean(ratio, skill, true, gear.critdmg or 0, ctx.ldf);
    local fstr = fstr_ctx(ctx, stats.str, ctx.vit);
    -- only weaponskills with a critical-hit row can crit
    local crit = 0;
    if ws and ws.crit then crit = clamp(0.05 + gear.crit / 100 + L(ws.crit, tp) / 100, 0, 1); end
    local physical = (cls == 'P' or cls == 'H');

    -- off-hand hit (dual wield): LandSandBoat recalculates the hit rate with the
    -- off-hand Accuracy and uses the off-hand weapon's Attack / skill for it
    local hit_s, pdif_s, cpdif_s, ratio_s, atk_s = hit, pdif, cpdif, ratio, atk;
    if ctx.dual then
        hit_s = clamp(0.75 + (acc + (ctx.sub_acc_delta or 0) + acc_bonus + (ctx.lvl_acc or 0) - ctx.eva) * 0.005, 0.20, 0.95);
        atk_s = (b.atk + (ctx.sub_atk_delta or 0) + gear.atk + stats.str * M.STR_ATK_OFFHAND) * (1 + gear.attp / 100);
        if f and dpfood then atk_s = atk_s + dpfood.pct(atk_s, f.attp, f.atk_cap); end
        local watk_s = atk_s * (ws and ws.a or 1) * (1 + ((ws and ws.atkp) and L(ws.atkp, tp) or 0) / 100);
        ratio_s = clamp(watk_s / math.max(1, def), 0.1, 10);
        pdif_s = pdif_mean(ratio_s, ctx.sub_skill or skill, false, 0, ctx.ldf);
        cpdif_s = pdif_mean(ratio_s, ctx.sub_skill or skill, true, gear.critdmg or 0, ctx.ldf);
    end

    local function one(dmg, ftp, off)
        local d = math.max(0, dmg + fstr + wsc);
        if not physical then return d * ftp; end
        if off then return hit_s * ((1 - crit) * d * ftp * pdif_s + crit * d * ftp * cpdif_s); end
        return hit * ((1 - crit) * d * ftp * pdif + crit * d * ftp * cpdif);
    end

    local mdmg = main_dmg(ctx);
    local tp_full, tp_extra = ws_tp_values(gear, ctx);
    local total, nhits, tp_ret;
    if physical then
        local extra = multi_attack_extra(gear);
        local off = (ctx.dual or ctx.h2h) and 1 or 0;
        -- 8 hits at most: multi-attack procs are what gets cut
        extra = math.max(0, math.min(extra, 8 - hits - off));
        nhits = hits + extra + off;
        total = one(mdmg, ftp1) + (hits - 1 + extra) * one(mdmg, ftp_rest);
        if ctx.dual then total = total + one(ctx.sub.damage, ftp_rest, true);
        elseif ctx.h2h then total = total + one(mdmg, ftp_rest); end
        local hit_off = ctx.dual and hit_s or hit;
        tp_ret = hit * tp_full + off * hit_off * tp_full + hit * (hits - 1 + extra) * tp_extra;
    else
        nhits = 1;
        total = one(mdmg, ftp1);
        tp_ret = tp_full;
    end
    total = total * (1 + gear.wsd / 100);
    local aeonic = 1;
    if ws and ws.ae then aeonic = 0.80 + 0.20 * clamp((tp - 1000) / 1000, 0, 1); end
    total = total * aeonic;
    if ctx.ws_granted then total = total * (1 + (dpws and dpws.GRANTING_WEAPON_BONUS or 0.10)); end

    return {
        score = total, dps = total, ws_dmg = total, ftp = ftp1, ftp_rest = ftp_rest, hits = nhits,
        wsc = wsc, stats = stats, acc = acc + acc_bonus, atk = watk, hit = hit, crit = crit,
        hit_sub = ctx.dual and hit_s or nil,
        wsd = gear.wsd, aeonic = aeonic, physical = physical, class = cls, tp_ret = tp_ret,
        -- for the Monte Carlo check (dpsim.ws_roll; fTP / TP rows are re-read at the real TP)
        sim = {
            tp_ret = tp_ret, tp_full = tp_full, tp_extra = tp_extra,
            ws = ws, ftp1 = ftp1, ftp_rest = ftp_rest, hits = hits, wsc = wsc, fstr = fstr,
            hit = hit, hit_base = clamp(0.75 + (acc + (ctx.lvl_acc or 0) - ctx.eva) * 0.005, 0.20, 0.95), ldf = ctx.ldf,
            hit_sub = hit_s, hit_sub_base = clamp(0.75 + (acc + (ctx.sub_acc_delta or 0) + (ctx.lvl_acc or 0) - ctx.eva) * 0.005, 0.20, 0.95),
            ratio_sub = ratio_s, atk_sub_base = atk_s * (ws and ws.a or 1), skill_sub = ctx.sub_skill or skill,
            crit_base = clamp(0.05 + gear.crit / 100, 0, 1), crit = crit, critdmg = gear.critdmg or 0,
            ratio = ratio, atk_base = atk * (ws and ws.a or 1), def = ctx.def, skill = skill,
            mdmg = mdmg, sdmg = ctx.dual and ctx.sub.damage or 0, off = (ctx.dual or ctx.h2h) and true or false,
            qa = clamp((gear.qa or 0) / 100, 0, 1), ta = clamp((gear.ta or 0) / 100, 0, 1), da = clamp((gear.da or 0) / 100, 0, 1),
            physical = physical, wsd = gear.wsd, granted = ctx.ws_granted,
        },
    };
end
M._evaluate_ws = evaluate_ws;

---------------------------------------------------------------------------- search
local function add_into(sum, v, sign)
    for _, k in ipairs(KEYS) do sum[k] = sum[k] + sign * v[k]; end
end

local function new_sum(ctx)
    local s = zero_stats();
    add_into(s, ctx.fixed, 1);
    return s;
end

---------------------------------------------------------------------------- set bonuses
-- SRV.SETS[i] = { min = pieces for the first bonus, b = { stat = { at min, min+1, ... } } }
local SETS = (SRV and SRV.SETS) or {};
M.SETS = SETS;
-- counts = { [set] = pieces } -> adds the bonuses into s
local function add_set_bonus(s, counts)
    for set, n in pairs(counts) do
        local d = SETS[set];
        if d ~= nil and n >= d.min then
            for k, vs in pairs(d.b) do
                local v = vs[math.min(n - d.min + 1, #vs)];
                if v and s[k] ~= nil then s[k] = s[k] + v; end
            end
        end
    end
end
M.add_set_bonus = add_set_bonus;

local function sum_assign(assign, ctx)
    maybe_yield();
    local s = new_sum(ctx);
    local sc = nil;
    for _, slot in ipairs(SEARCH_SLOTS) do
        local c = assign[slot];
        if c ~= nil then
            add_into(s, c.st, 1);
            local set = c.st._set;
            if set then
                if sc == nil then
                    sc = {};
                    for k, v in pairs(ctx.fixed_sets or {}) do sc[k] = v; end
                end
                sc[set] = (sc[set] or 0) + 1;
            end
        end
    end
    if sc == nil and ctx.fixed_sets ~= nil then sc = ctx.fixed_sets; end
    if sc ~= nil then add_set_bonus(s, sc); end
    return s;
end

local function conflicts(assign, slot, cand)
    if cand == nil then return false; end
    for _, s in ipairs(SEARCH_SLOTS) do
        local o = assign[s];
        if o ~= nil and s ~= slot then
            if o.key == cand.key then return true; end
            if cand.rare and o.id == cand.id then return true; end
        end
    end
    return false;
end

local function copy_assign(a)
    local t = {};
    for _, s in ipairs(SEARCH_SLOTS) do t[s] = a[s]; end
    return t;
end

local function optimize(ctx, cands, start, budget)
    local evals = 0;
    local function score(assign)
        evals = evals + 1;
        return ctx.eval(sum_assign(assign, ctx), ctx).score;
    end

    local function climb(assign)
        local cur = score(assign);
        for _pass = 1, 14 do
            local improved = false;
            for _, slot in ipairs(SEARCH_SLOTS) do
                local keep = assign[slot];
                local best_c, best_s = keep, cur;
                local list = cands[slot];
                -- try empty, then every candidate
                if keep ~= nil then
                    assign[slot] = nil;
                    local s = score(assign);
                    if s > best_s + 1e-9 then best_c, best_s = nil, s; end
                end
                for i = 1, #list do
                    local c = list[i];
                    if c ~= keep and not conflicts(assign, slot, c) then
                        assign[slot] = c;
                        local s = score(assign);
                        if s > best_s + 1e-9 then best_c, best_s = c, s; end
                    end
                end
                assign[slot] = best_c;
                if best_c ~= keep then improved = true; cur = best_s; end
                if evals > budget then return cur; end
            end

            -- pair moves: change two slots together (gets past DW / haste cap cliffs)
            if not improved then
                for i = 1, #SEARCH_SLOTS - 1 do
                    for j = i + 1, #SEARCH_SLOTS do
                        local sa, sb = SEARCH_SLOTS[i], SEARCH_SLOTS[j];
                        local ka, kb = assign[sa], assign[sb];
                        local la, lb = cands[sa].top, cands[sb].top;
                        local best_a, best_b, best_s = ka, kb, cur;
                        for x = 0, #la do
                            local ca = (x == 0) and ka or la[x];
                            for y = 0, #lb do
                                local cb = (y == 0) and kb or lb[y];
                                if not (x == 0 and y == 0) then
                                    assign[sa], assign[sb] = nil, nil;
                                    if not conflicts(assign, sa, ca) then
                                        assign[sa] = ca;
                                        if not conflicts(assign, sb, cb) then
                                            assign[sb] = cb;
                                            local s = score(assign);
                                            if s > best_s + 1e-9 then best_a, best_b, best_s = ca, cb, s; end
                                        end
                                    end
                                end
                            end
                        end
                        assign[sa], assign[sb] = best_a, best_b;
                        if best_a ~= ka or best_b ~= kb then improved = true; cur = best_s; end
                        if evals > budget then return cur; end
                    end
                end
            end
            if not improved then break; end
        end
        return cur;
    end

    -- Starts that don't depend on what you're wearing, so the same gear gives the
    -- same best set whatever you have on: an empty set, then a greedy set (each slot's
    -- best piece on its own). Your current set is only tried at the end.
    local best_assign = {};
    local best_score = climb(best_assign);

    local greedy = {};
    for _, slot in ipairs(SEARCH_SLOTS) do
        local list = cands[slot];
        local bc, bs = nil, -math.huge;
        for i = 1, #list do
            local c = list[i];
            if not conflicts(greedy, slot, c) then
                greedy[slot] = c;
                local s = score(greedy);
                if s > bs then bc, bs = c, s; end
            end
        end
        greedy[slot] = bc;
    end
    local sg = climb(greedy);
    if sg > best_score + 1e-9 then best_assign, best_score = copy_assign(greedy), sg; end

    -- set moves: put on every piece of one set at once, then climb. A bonus that
    -- needs 3+ pieces is out of reach of one- and two-slot moves (each piece alone
    -- or in a pair gives nothing).
    local by_set, set_ids = {}, {};
    for _, slot in ipairs(SEARCH_SLOTS) do
        for _, c in ipairs(cands[slot]) do
            local set = c.st and c.st._set;
            if set and SETS[set] then
                if by_set[set] == nil then by_set[set] = {}; set_ids[#set_ids + 1] = set; end
                by_set[set][slot] = by_set[set][slot] or {};
                table.insert(by_set[set][slot], c);   -- lists are ranked: best first
            end
        end
    end
    table.sort(set_ids);
    for _, set in ipairs(set_ids) do
        local n = 0;
        for _ in pairs(by_set[set]) do n = n + 1; end
        if n >= math.max(2, SETS[set].min) then
            for _, from in ipairs({ best_assign, {} }) do
                if evals > budget then break; end
                local a = copy_assign(from);
                for _, slot in ipairs(SEARCH_SLOTS) do
                    for _, c in ipairs(by_set[set][slot] or {}) do
                        if not conflicts(a, slot, c) then a[slot] = c; break; end
                    end
                end
                local s = climb(a);
                if s > best_score + 1e-9 then best_assign, best_score = a, s; end
            end
        end
    end

    local seed = 12345;
    local function rnd(n) seed = (seed * 1103515245 + 12345) % 2147483648; return (seed % n) + 1; end
    for _ = 1, 30 do
        if evals > budget then break; end
        local a = copy_assign(best_assign);
        for _k = 1, 3 do
            local slot = SEARCH_SLOTS[rnd(#SEARCH_SLOTS)];
            local list = cands[slot];
            if #list > 0 then
                local c = list[rnd(#list)];
                if not conflicts(a, slot, c) then a[slot] = c; end
            end
        end
        local s = climb(a);
        if s > best_score + 1e-9 then best_assign, best_score = a, s; end
    end

    -- last: your current set (only wins if it climbs to something better still)
    if evals <= budget then
        local cs = copy_assign(start);
        local s = climb(cs);
        if s > best_score + 1e-6 then best_assign, best_score = cs, s; end
    end

    -- polish: three slots at once (each: keep, empty or one of its top 3), for
    -- interactions no one- or two-slot move sees (accuracy / haste thresholds, a set
    -- piece moving to another slot while two others change). Only while there is
    -- budget left; then climb again from anything better.
    local TOP3 = 3;
    for _round = 1, 3 do
        if evals > budget then break; end
        local a = copy_assign(best_assign);
        local cur = best_score;
        local found = false;
        local opts = {};
        for _, slot in ipairs(SEARCH_SLOTS) do
            local o, keep = { a[slot] or false, false }, a[slot];
            local top = cands[slot].top or cands[slot];
            for i = 1, math.min(TOP3, #top) do if top[i] ~= keep then o[#o + 1] = top[i]; end end
            opts[slot] = o;
        end
        local NS = #SEARCH_SLOTS;
        for i = 1, NS - 2 do
            for j = i + 1, NS - 1 do
                for k = j + 1, NS do
                    if evals > budget then break; end
                    local si, sj, sk = SEARCH_SLOTS[i], SEARCH_SLOTS[j], SEARCH_SLOTS[k];
                    local ki, kj, kk = a[si], a[sj], a[sk];
                    local bi, bj, bk, bs = ki, kj, kk, cur;
                    for _, oi in ipairs(opts[si]) do
                        local ci = oi or nil;
                        for _, oj in ipairs(opts[sj]) do
                            local cj = oj or nil;
                            for _, okk in ipairs(opts[sk]) do
                                local ck = okk or nil;
                                local changed = (ci ~= ki) and 1 or 0;
                                if cj ~= kj then changed = changed + 1; end
                                if ck ~= kk then changed = changed + 1; end
                                if changed == 3 then   -- smaller moves were tried by climb
                                    a[si], a[sj], a[sk] = nil, nil, nil;
                                    if not conflicts(a, si, ci) then
                                        a[si] = ci;
                                        if not conflicts(a, sj, cj) then
                                            a[sj] = cj;
                                            if not conflicts(a, sk, ck) then
                                                a[sk] = ck;
                                                local s = score(a);
                                                if s > bs + 1e-9 then bi, bj, bk, bs = ci, cj, ck, s; end
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end
                    a[si], a[sj], a[sk] = bi, bj, bk;
                    if bs > cur + 1e-9 then cur = bs; found = true; end
                end
            end
        end
        if not found then break; end
        local s = climb(a);
        if s > best_score + 1e-9 then best_assign, best_score = a, s; else break; end
    end
    return best_assign, best_score, evals;
end
M._optimize = optimize;
M._sum_assign = sum_assign;

---------------------------------------------------------------------------- calculate
-- env is what H.gather() returns (see dpstp.lua / the test harness):
--   equipped = { [slot] = { id, bag, index, name, st } }
--   items    = { { id, bag, index, name, slots, rare, usable, st } }
--   bare/ctx values, see below.
local auto_ws;   -- below

---------------------------------------------------------------------------- latent effects
-- LandSandBoat latent conditions (data/enums/latent.yaml). Each returns how much of
-- the time the latent is on in this calculation (0..1), from a situation:
--   { mode = 'tp'|'ws', ws_tp, level, mj, sj, food_id, status = {[id]=true},
--     song_roll, party_size, party_jobs = {[job]=true} }
-- Anything that depends on where you are or what you fight (zone, weather, day,
-- moon, nation, pet, enemy type, low HP...) is off.
local function frac(x) return math.max(0, math.min(1, x)); end
M.LATENT = {
    [1]  = { 'HP above %d%%',       function(s, p) return 1; end },                 -- assume healthy
    [3]  = { 'HP above %d%% and TP under 1000', function(s, p) return s.mode == 'tp' and 1 or 0; end },
    [6]  = { 'TP under %d',         function(s, p) if s.mode == 'ws' then return (s.ws_tp < p) and 1 or 0; end return frac(p / 1000); end },
    [7]  = { 'TP over %d',          function(s, p) if s.mode == 'ws' then return (s.ws_tp > p) and 1 or 0; end return frac(1 - p / 1000); end },
    [8]  = { 'support job %s',      function(s, p) return (s.sj == p) and 1 or 0; end, 'job' },
    [10] = { 'weapon drawn',        function(s, p) return 1; end },
    [13] = { 'status effect %d active', function(s, p) return s.status[p] and 1 or 0; end },
    [14] = { 'no food',             function(s, p) return (s.food_id == nil) and 1 or 0; end },
    [15] = { '%d+ in party',        function(s, p) return ((s.party_size or 1) >= p) and 1 or 0; end },
    [16] = { '%d+ in party (zone)', function(s, p) return ((s.party_size or 1) >= p) and 1 or 0; end },
    [22] = { '%s in party',         function(s, p) return s.party_jobs[p] and 1 or 0; end, 'job' },
    [25] = { 'song or roll active', function(s, p) return s.song_roll and 1 or 0; end },
    [38] = { 'level multiple of %d', function(s, p)
        local lv = s.level or 75;
        if p == 0 then return (lv % 2 == 1) and 1 or 0; end
        if p == 2 then return (lv % 2 == 0) and 1 or 0; end
        return (p > 0 and lv % p == 0) and 1 or 0;
    end },
    [41] = { 'during weaponskill',  function(s, p) return s.mode == 'ws' and 1 or 0; end },
    [49] = { 'food %d active',      function(s, p) return (s.food_id == p) and 1 or 0; end },
    [50] = { 'level below %d',      function(s, p) return ((s.level or 75) < p) and 1 or 0; end },
    [51] = { 'level %d+',           function(s, p) return ((s.level or 75) >= p) and 1 or 0; end },
    [62] = { 'main job %s',         function(s, p) return (s.mj == p) and 1 or 0; end, 'job' },
};
M.LATENT_NAMES = {   -- the ones never counted, for tooltips
    [0] = 'HP under %d%%', [2] = 'HP under %d%% and TP under 1000', [4] = 'MP under %d%%', [5] = 'MP under %d',
    [9] = 'pet', [11] = 'weapon sheathed', [12] = 'Signet', [21] = 'avatar in party', [23] = 'in zone %d',
    [24] = 'synth trainee', [26] = 'time of day', [27] = 'hour of day', [28] = 'Firesday', [29] = 'Earthsday',
    [30] = 'Watersday', [31] = 'Windsday', [32] = 'Darksday', [34] = 'Iceday', [35] = 'Lightningsday',
    [36] = 'Lightsday', [37] = 'moon phase', [39] = 'level multiple at night', [40] = 'equipped in slot',
    [42] = 'weather', [43] = 'weapon drawn, HP under %d%%', [44] = 'nation citizen', [47] = 'weapon broken',
    [48] = 'in Dynamis', [52] = 'weather element', [53] = 'nation control', [54] = 'home nation zone',
    [55] = 'MP over %d', [56] = 'weapon drawn, MP over %d', [58] = 'in Assault', [59] = 'vs. ecosystem',
    [60] = 'vs. species', [61] = 'vs. family', [63] = 'in Adoulin', [64] = 'condition 64',
};

function M.latent_situation(env, mode)
    local P = M.params;
    local ch = env.char or {};
    local s = {
        mode = mode or 'tp', ws_tp = clamp(tonumber(P.ws_tp_at or P.ws_tp) or 1000, 1000, 3000),
        level = env.level or ch.ml, mj = ch.mj, sj = ch.sj, food_id = env.food_id,
        status = {}, song_roll = false,
        party_size = env.party_size or 1, party_jobs = env.party_jobs or {},
    };
    for id, n in pairs(env.buff_counts or {}) do if (n or 0) > 0 then s.status[id] = true; end end
    if dpbuffs ~= nil then
        for _, b in ipairs(dpbuffs.LIST or {}) do
            local on = (P.plan_buffs and P.buffs and P.buffs[b.k]) or (b.s and s.status[b.s]);
            if on then
                if b.s then s.status[b.s] = true; end
                if b.g == 'Songs' or b.g == 'Rolls' then s.song_roll = true; end
            end
        end
    end
    return s;
end

-- latent lines of one item: list of { text, key, value, on (0..1) }
function M.latent_lines(lat, sit)
    local out = {};
    for _, l in ipairs(lat or {}) do
        local cond, p, k, v = l[1], l[2], l[3], l[4];
        local d = M.LATENT[cond];
        local fmt = d and d[1] or M.LATENT_NAMES[cond] or ('condition ' .. tostring(cond));
        local arg = p;
        if d and d[3] == 'job' and dpws and dpws.JOB_ABBR then arg = dpws.JOB_ABBR[p] or p; end
        local ok_, txt = pcall(string.format, fmt, arg);
        if not ok_ then txt = fmt; end
        local on = (d and sit) and d[2](sit, p) or 0;
        out[#out + 1] = { text = txt, key = k, value = v, on = on };
    end
    return out;
end

-- Put each item's latents that are on in this calculation into its stats (kept
-- apart in st._base so it can be redone for the other mode / a new situation).
function M.apply_latents(env, mode)
    local sit = M.latent_situation(env, mode);
    local function apply(st)
        if st == nil or st._lat == nil then return; end
        if st._base == nil then
            st._base = {};
            for _, k in ipairs(KEYS) do st._base[k] = st[k] or 0; end
        end
        for _, k in ipairs(KEYS) do st[k] = st._base[k]; end
        for _, l in ipairs(M.latent_lines(st._lat, sit)) do
            if l.on > 0 and st[l.key] ~= nil then st[l.key] = st[l.key] + l.value * l.on; end
        end
    end
    for _, it in ipairs(env.items or {}) do apply(it.st); end
    for _, e in pairs(env.equipped or {}) do apply(e.st); end
    for _, d in ipairs(env.db_items or {}) do apply(d.st); end
    M.last_latent_sit = sit;
    return sit;
end

-- LandSandBoat main.lua defaults: 1 DEX = 0.75 Accuracy; 1 STR = 0.75 Attack with a
-- one-handed weapon, 1.0 with a two-handed or hand-to-hand weapon.
M.DEX_ACC = 0.75;
function M.str_atk_mult(w)
    if w ~= nil and (w.two_handed or w.h2h) then return 1.0; end
    return 0.75;
end
-- Off hand (dual wield). LandSandBoat builds off-hand Accuracy / Attack exactly like
-- the main hand's, with the off-hand weapon's skill (and STR x 0.5 for Attack):
--   ACC(sub) = ACC(main) - skill curve(main skill) + skill curve(sub skill)
--   ATT(sub) = (8 + sub skill + STR x 0.5 + Attack) x (1 + Attack%)
-- When /checkparam's sub-hand line was read (and the off hand is the one you wear),
-- the Accuracy gap is taken from it instead.
--   ctx.sub_acc_delta  added to the main-hand Accuracy of a set
--   ctx.sub_atk_delta  added to bare Attack (before % attack) for the off hand
--   ctx.sub_skill      the off-hand weapon's skill (pDIF caps)
M.STR_ATK_OFFHAND = 0.5;
function M.set_offhand(ctx, env, sub, live_ok)
    ctx.sub_acc_delta, ctx.sub_atk_delta, ctx.sub_skill, ctx.sub_from = 0, 0, ctx.skill, nil;
    if not ctx.dual or sub == nil then return; end
    local sk = env.skills or {};
    local ms, ss = ctx.skill, (sub.h2h and 1) or sub.skill or ctx.skill;
    ctx.sub_skill = ss;
    local mv, sv = sk[ms], sk[ss];
    if mv ~= nil and sv ~= nil then
        ctx.sub_acc_delta = M.acc_from_skill(sv) - M.acc_from_skill(mv);
        ctx.sub_atk_delta = sv - mv;
        ctx.sub_from = 'skill';
    end
    if live_ok and env.live_acc and env.live_sub_acc then
        ctx.sub_acc_delta = env.live_sub_acc - env.live_acc;
        ctx.sub_from = 'checkparam';
    end
end

-- combat skill -> Accuracy (LandSandBoat GetAccFromSkill)
function M.acc_from_skill(s)
    s = tonumber(s) or 0;
    if s > 600 then return math.floor((s - 600) * 0.9) + 540; end
    if s > 400 then return math.floor((s - 400) * 0.8) + 380; end
    if s > 200 then return math.floor((s - 200) * 0.9) + 200; end
    return s;
end

function M.build_context(env, c)
    local params = M.params;
    local ctx = {
        main = env.main, sub = env.sub,
        h2h = (env.main ~= nil and env.main.h2h) or false,
        skill = (env.main ~= nil) and ((env.main.h2h and 1) or env.main.skill or 0) or 0,
        dual = (env.main ~= nil and env.sub ~= nil and not (env.main and env.main.h2h)),
        delayp = c.delayp or 0,
        trait_dw = c.trait_dw or 0,
        magic_haste = c.magic_haste or 0, ja_haste = c.ja_haste or 0,
        ws_return = c.ws_return or 0,
        ws_hits = params.ws_hits, ws_ftp = params.ws_ftp, ws_time = params.ws_time,
        vit = params.vit,   -- (set below from the enemy estimate when not set by hand)
    };

    -- stats of everything worn right now (so we can strip it back to "bare")
    local worn = zero_stats();
    local worn_sets, fixed_sets = {}, nil;
    for slot = 0, 15 do
        local e = env.equipped[slot];
        if e ~= nil then
            add_into(worn, e.st, 1);
            local set = e.st and e.st._set;
            if set then
                worn_sets[set] = (worn_sets[set] or 0) + 1;
                if slot <= 2 then fixed_sets = fixed_sets or {}; fixed_sets[set] = (fixed_sets[set] or 0) + 1; end
            end
        end
    end
    add_set_bonus(worn, worn_sets);   -- what you have on now includes its set bonus
    ctx.fixed_sets = fixed_sets;

    -- LandSandBoat (battle_entity.cpp ACC / ATT, default settings):
    --   Accuracy = skill curve + floor(DEX * 0.75) + Accuracy (+ food %)
    --   Attack   = (8 + skill + STR * m + Attack) * (1 + Attack% / 100) (+ food %),
    --              m = 0.75 one-handed, 1.0 two-handed / hand-to-hand
    -- "bare" below has no STR / DEX part at all; the evaluators add it from the
    -- set's total STR / DEX, so the base no longer depends on what you're wearing.
    ctx.dex_acc = M.DEX_ACC;
    ctx.str_atk = M.str_atk_mult(env.main);
    local live_acc = env.live_acc;
    local acc_known = live_acc ~= nil;
    local live_atk = env.live_atk or 1000;
    local live_stp = c.store_tp or 0;

    -- Live numbers include the food you're eating: take it back out (the % part
    -- with its cap, then the flat part) so any food can be put on instead.
    local cur = env.food_stats;
    local function unpct(v, p, cap)
        if (p or 0) == 0 then return v; end
        local part = (v / (1 + p / 100)) * p / 100;
        if cap and cap > 0 and part > cap then part = cap; end
        return v - part;
    end
    if cur then
        if live_acc then live_acc = unpct(live_acc, cur.accp, cur.acc_cap) - (cur.acc or 0); end
        live_atk = unpct(live_atk, cur.attp, cur.atk_cap) - (cur.atk or 0);
        live_stp = live_stp - (cur.store_tp or 0);
    end

    -- your STR / DEX right now (everything included) and without gear / food
    local live_str = env.live_str or 100;
    local live_dex = env.live_dex or 100;
    ctx.bare = { store_tp = math.max(0, live_stp - worn.store_tp) };
    -- base stats: straight from the game when it gives them (no gear / food / buffs,
    -- merits included), else your total minus what the addon thinks gear/food add
    local ch = env.char or {};
    local base = ch.base or {};
    local from_base = {};
    local blu_st = ch.blu_stats or {};
    for _, k in ipairs(STATS7) do
        if base[k] ~= nil then
            -- base + your set blue spells' stat bonuses (in the game's "+N", not the base)
            ctx.bare[k] = base[k] + (blu_st[k] or 0);
            from_base[k] = true;
        else
            ctx.bare[k] = (env['live_' .. k] or 100) - (worn[k] or 0) - (cur and cur[k] or 0);
        end
    end
    ctx.char = ch;

    -- buffs (dpbuffs.lua): out of the live numbers, then the chosen set back in
    local B = nil;
    ctx.buff, ctx.buff_ws, ctx.buffs = nil, nil, nil;
    if dpbuffs ~= nil then
        B = dpbuffs.compute(params, env.buff_counts or {}, env.main and env.main.two_handed, env.job);
        if not from_base.str then ctx.bare.str = ctx.bare.str - B.live_flat.str; end
        if not from_base.dex then ctx.bare.dex = ctx.bare.dex - B.live_flat.dex; end
        ctx.bare.store_tp = math.max(0, ctx.bare.store_tp - B.live_flat.store_tp);
        local add, add_ws = {}, {};
        for _, k in ipairs(KEYS) do add[k] = B.add[k] or 0; add_ws[k] = B.add_ws[k] or 0; end
        ctx.buff, ctx.buff_ws = add, add_ws;
        if B.plan then ctx.magic_haste, ctx.ja_haste = B.mh, B.ja; end
        ctx.buffs = B;
        -- job abilities used on cooldown (counted at their uptime; the simulation
        -- switches them on and off: M.attach_ja)
        ctx.ja_groups = (B.timed and #B.timed > 0) and B.timed or nil;
        ctx.ja_plan = B.plan;
    end
    local lf = B and B.live_flat or {};

    -- job traits + merits the game numbers don't already hold: Double / Triple
    -- Attack, crit rate (+ the SAM Store TP merit). Counted in every set, TP and WS.
    local traits, merit = ch.traits or {}, ch.merit or {};
    local always = {};
    for _, k in ipairs({ 'da', 'ta', 'qa', 'crit', 'critdmg' }) do
        local v = (traits[k] or 0) + (merit[k] or 0);
        if v ~= 0 then always[k] = v; end
    end
    if (merit.store_tp or 0) ~= 0 then always.store_tp = merit.store_tp; end
    if next(always) ~= nil then
        if ctx.buff == nil then
            ctx.buff, ctx.buff_ws = {}, {};
            for _, k in ipairs(KEYS) do ctx.buff[k] = 0; ctx.buff_ws[k] = 0; end
        end
        for k, v in pairs(always) do
            ctx.buff[k] = (ctx.buff[k] or 0) + v;
            ctx.buff_ws[k] = (ctx.buff_ws[k] or 0) + v;
        end
    end
    ctx.always = always;

    -- Attack: % attack (gear + buffs) comes off first, then every flat part.
    ctx.bare.atk = live_atk / (1 + (worn.attp + (B and B.live_attp or 0)) / 100)
        - worn.atk - (lf.atk or 0) - live_str * ctx.str_atk;

    -- Accuracy: from /checkparam when it has been read (everything included);
    -- otherwise built the way the server does it: your combat skill (merits are
    -- already in it) through the skill curve + Accuracy traits + Accuracy merits.
    -- DEX and gear are added per set by the evaluators.
    local main_skill = (env.skills or {})[ctx.skill];
    ctx.h2h_nat = math.floor(((env.skills or {})[1] or (env.level or 75) * 3) * 0.11) + 3;   -- fists' own damage (H2H)
    ctx.acc_parts = {
        skill = main_skill, skill_acc = M.acc_from_skill(main_skill or ((env.level or 75) * 3)),
        trait = traits.acc or 0, merit = merit.acc or 0, blu = blu_st.acc or 0,
    };
    if acc_known then
        ctx.bare.acc = live_acc - worn.acc - (lf.acc or 0) - math.floor(live_dex * ctx.dex_acc);
        -- what /checkparam has beyond skill + traits + merits (BLU spell traits, etc.)
        ctx.acc_parts.other = ctx.bare.acc - ctx.acc_parts.skill_acc - ctx.acc_parts.trait - ctx.acc_parts.merit - ctx.acc_parts.blu;
    else
        ctx.bare.acc = ctx.acc_parts.skill_acc + ctx.acc_parts.trait + ctx.acc_parts.merit + ctx.acc_parts.blu;
    end
    ctx.acc_estimated = not acc_known;
    M.set_offhand(ctx, env, env.sub, true);

    -- Martial Arts without the searchable gear's part (trait + weapon/manual).
    ctx.ma_base = math.max(0, (c.martial_arts or 0) - (worn.martial_arts or 0));

    local est = M.enemy_estimate(params.enemy_lv or env.level or 75, params.enemy_kind);
    ctx.enemy = est;
    ctx.eva = params.eva or est.eva;
    -- level correction (LandSandBoat physical_hit_rate / physical_utilities): an enemy
    -- above you costs 4 Accuracy per level and 3/64 pDIF per level (max 38 levels).
    -- Nothing extra when it is below you.
    local dlv = math.min(0, (env.level or 75) - est.lv);
    ctx.lvl_diff = -dlv;
    ctx.lvl_acc = dlv * 4;
    ctx.ldf = math.max(dlv, -38) * 3 / 64;
    ctx.def = params.def or est.def;
    ctx.vit = params.vit or est.vit;
    -- enemy debuffs you ticked (Dancer steps, Geo-Frailty / Torpor)
    if ctx.buffs then
        ctx.eva = ctx.eva - (ctx.buffs.evadown or 0);
        ctx.def = math.max(1, ctx.def * (1 - (ctx.buffs.defdown or 0) / 100));
    end
    ctx.acc_known = acc_known;

    ctx.fixed_base = zero_stats();
    for _, slot in ipairs(FIXED_SLOTS) do
        local e = env.equipped[slot];
        if e ~= nil then add_into(ctx.fixed_base, e.st, 1); end
    end
    ctx.race = env.race;
    ctx.food_unknown = env.food_unknown;
    ctx.food_owned = env.food_owned or {};
    M.last_food_owned = ctx.food_owned;
    M.last_food_current = env.food_id;
    M.set_food(ctx, env.food_id, cur);

    -- the weaponskill
    ctx.job, ctx.level = env.job, env.level;
    M.last_job, M.last_level, M.last_weapon_type = env.job, env.level, M.weapon_type(env.main);
    ctx.weapon_type = M.weapon_type(env.main);
    ctx.ws_options = M.ws_options(ctx.weapon_type, env.job, env.level);
    ctx.ws_name = M.pick_ws(ctx.ws_options, env.job, env.last_ws);
    ctx.ws_tp = clamp(tonumber(params.ws_tp) or 1000, 1000, 3000);
    ctx.ws_tp_at = clamp(tonumber(params.ws_tp_at) or ctx.ws_tp, ctx.ws_tp, 3000);
    ctx.ws_auto = ctx.ws_name == nil;
    if ctx.ws_auto and dpws and #ctx.ws_options > 0 then ctx.ws_name = auto_ws(ctx, worn); end
    M.ws_weapon_rules(ctx);
    ctx.ws = (dpws and ctx.ws_name) and dpws.LIST[ctx.ws_name] or nil;
    M.last_ws_name = ctx.ws_name;   -- (the Attributes panel's TP-after-WS estimate)
    return ctx, worn;
end

---------------------------------------------------------------------------- food
-- Put a food on the context: flat stats go with the weapons (ctx.fixed, counted in
-- every set), the Accuracy / Attack % parts are applied in the evaluators.
function M.set_food(ctx, id, stats)
    local fx = zero_stats();
    add_into(fx, ctx.fixed_base, 1);
    if stats then
        for _, k in ipairs(FOOD_FLAT) do fx[k] = fx[k] + (stats[k] or 0); end
    end
    ctx.fixed = fx;
    ctx.food_id, ctx.food = id, stats;
end

function M.food_name(id)
    if id == nil or dpfood == nil or dpfood.LIST[id] == nil then return nil; end
    local n = H and H.item_name and H.item_name(id) or nil;
    return (n ~= nil and n ~= '') and n or dpfood.LIST[id].n;
end

---------------------------------------------------------------------------- food favourites
-- Starred foods and the "compare these" list, saved in the addon folder.
-- Simulation length (Best tabs): defaults and limits, kept low to spare the CPU.
M.SIM_DEFAULT = { tp = 120, ws = 2000 };
M.SIM_LIMITS = { tp = { 1, 1200 }, ws = { 100, 20000 } };
M.params.food_favs = M.params.food_favs or {};
M.params.food_compare = M.params.food_compare or {};
local function prefs_file() return ((addon and addon.path) or '') .. 'dpstp_food_prefs.txt'; end
function M.save_food_prefs()
    pcall(function()
        local f = io.open(prefs_file(), 'w');
        if f == nil then return; end
        for id in pairs(M.params.food_favs) do f:write(('fav %d\n'):format(id)); end
        for id in pairs(M.params.food_compare) do f:write(('cmp %d\n'):format(id)); end
        -- simulation length: only when changed from the default
        if M.params.sim_minutes and M.params.sim_minutes ~= M.SIM_DEFAULT.tp then f:write(('simmin %d\n'):format(M.params.sim_minutes)); end
        if M.params.sim_ws and M.params.sim_ws ~= M.SIM_DEFAULT.ws then f:write(('simws %d\n'):format(M.params.sim_ws)); end
        f:close();
    end);
end
function M.load_food_prefs()
    pcall(function()
        local f = io.open(prefs_file(), 'r');
        if f == nil then return; end
        for line in f:lines() do
            local k, id = line:match('^(%a+)%s+(%d+)');
            id = tonumber(id);
            if id and k == 'fav' then M.params.food_favs[id] = true; end
            if id and k == 'cmp' then M.params.food_compare[id] = true; end
            if id and k == 'simmin' then M.params.sim_minutes = math.max(M.SIM_LIMITS.tp[1], math.min(M.SIM_LIMITS.tp[2], id)); end
            if id and k == 'simws' then M.params.sim_ws = math.max(M.SIM_LIMITS.ws[1], math.min(M.SIM_LIMITS.ws[2], id)); end
        end
        f:close();
    end);
end
M.load_food_prefs();
function M.toggle_food_fav(id)
    M.params.food_favs[id] = (not M.params.food_favs[id]) or nil;
    M.save_food_prefs();
end
function M.toggle_food_compare(id)
    M.params.food_compare[id] = (not M.params.food_compare[id]) or nil;
    M.save_food_prefs();
end

---------------------------------------------------------------------------- weaponskill choice
function M.weapon_type(main)
    if main == nil or dpws == nil then return nil; end
    if main.h2h then return 'Hand-to-Hand'; end
    return dpws.SKILL_TO_WEAPON[main.skill or 0];
end

-- CatsEyeXI weapon-given weaponskills (dpam): a relic WS needs its relic weapon in the main
-- hand; a mythic / empyrean WS can be learned by quest and used with any weapon of the type,
-- and does +10% with the weapon that gives it. Sets x.ws_granted / x.ws_blocked for x.ws_name.
function M.ws_weapon_rules(x)
    local id = x.main and x.main.id or nil;
    local kind = (dpam and x.ws_name) and dpam.ws_kind(x.ws_name) or nil;
    local gives = kind ~= nil and dpam.grants(id, x.ws_name);
    x.ws_kind = kind;
    x.ws_granted = gives or (kind == nil and M.params.ws_granted) or false;
    x.ws_blocked = kind == 'relic' and not gives;
end

-- Every weaponskill for the weapon type this job can use (physical ones first).
function M.ws_options(weapon_type, job, level)
    if dpws == nil or weapon_type == nil then return {}; end
    local list = dpws.for_weapon(weapon_type, job, level, true);
    local phys, other = {}, {};
    for _, n in ipairs(list) do
        local c = dpws.LIST[n].c;
        if c == 'P' or c == 'H' then phys[#phys + 1] = n; else other[#other + 1] = n; end
    end
    local function lv(n) return dpws.job_level(dpws.LIST[n], job) or 0; end
    table.sort(phys, function(a, b) if lv(a) ~= lv(b) then return lv(a) > lv(b); end return a < b; end);
    for _, n in ipairs(other) do phys[#phys + 1] = n; end
    return phys;
end

-- The chosen WS if it is in the list, else the last one you used (nil = decide by damage).
function M.pick_ws(options, job, last_used)
    local function find(want)
        if want == nil then return nil; end
        for _, n in ipairs(options) do if n:lower() == want:lower() then return n; end end
        return nil;
    end
    return find(M.params.ws_name) or find(last_used);
end

-- Auto: the WS that hits hardest in what you wear now, out of every physical /
-- hybrid WS your job can use at your level - merit / Aeonic / 75 ones included
-- (on CatsEyeXI Requiescat, Expiacion and the like are the strong ones). Entries
-- with no job list (custom / reward WS) are skipped. A WS that needs a special
-- weapon you don't have: pick another one by hand.
auto_ws = function(ctx, worn)
    local best_n, best_v = nil, -1;
    for _, name in ipairs(ctx.ws_options) do
        local w = dpws.LIST[name];
        ctx.ws_name = name;
        M.ws_weapon_rules(ctx);   -- a relic WS only with its relic; +10% with the weapon that gives it
        if (w.c == 'P' or w.c == 'H') and dpws.job_level(w, ctx.job) ~= nil and not ctx.ws_blocked then
            ctx.ws = w;
            local v = evaluate_ws(worn, ctx).ws_dmg;
            if v > best_v then best_n, best_v = name, v; end
        end
    end
    return best_n or ctx.ws_options[1];
end

-- Gear left out of every calculation (ticked on the Upgrades / Equipment tabs), by
-- item name (all copies, augmented or not). Saved in dpstp_excluded.txt.
M.excluded = M.excluded or {};
M.excl_version = M.excl_version or 0;
local function excl_key(name) return tostring(name or ''):lower(); end
local function excl_file() return ((addon and addon.path) or '') .. 'dpstp_excluded.txt'; end
function M.is_excluded(name) return name ~= nil and M.excluded[excl_key(name)] ~= nil; end
function M.excluded_count() local n = 0; for _ in pairs(M.excluded) do n = n + 1; end return n; end
function M.save_excluded()
    pcall(function()
        local f = io.open(excl_file(), 'w');
        if f == nil then return; end
        local names = {};
        for _, n in pairs(M.excluded) do names[#names + 1] = n; end
        table.sort(names);
        for _, n in ipairs(names) do f:write(n .. '\n'); end
        f:close();
    end);
end
function M.load_excluded()
    pcall(function()
        local f = io.open(excl_file(), 'r');
        if f == nil then return; end
        for line in f:lines() do
            local n = line:gsub('^%s+', ''):gsub('%s+$', '');
            if n ~= '' then M.excluded[excl_key(n)] = n; end
        end
        f:close();
    end);
    M.excl_version = M.excl_version + 1;
end
function M.set_excluded(name, on)
    if name == nil then return; end
    M.excluded[excl_key(name)] = on and tostring(name) or nil;
    M.excl_version = M.excl_version + 1;
    M.save_excluded();
end
function M.clear_excluded() M.excluded = {}; M.excl_version = M.excl_version + 1; M.save_excluded(); end
M.load_excluded();

local function slot_candidates(env, ctx)
    local cands = {};
    for _, slot in ipairs(SEARCH_SLOTS) do cands[slot] = {}; end
    local bit_of = function(s) return 2 ^ s; end
    local function has_slot(mask, s) return math.floor(mask / bit_of(s)) % 2 == 1; end

    for _, it in ipairs(env.items) do
        if it.usable then
            local relevant = false;
            for _, k in ipairs(KEYS) do if it.st[k] ~= 0 then relevant = true; break; end end
            for _, slot in ipairs(SEARCH_SLOTS) do
                if has_slot(it.slots, slot) and (relevant or it.equipped_slot == slot) then
                    cands[slot][#cands[slot] + 1] = {
                        id = it.id, bag = it.bag, index = it.index, name = it.name, st = it.st,
                        key = it.bag * 256 + it.index, rare = it.rare, slot = slot,
                    };
                end
            end
        end
    end
    return cands;
end

-- Rank each slot's candidates by how much they help on their own, and keep a
-- short "top" list for the pair moves.
local function rank_candidates(cands, ctx, start)
    local base = ctx.eval(sum_assign(start, ctx), ctx).score;
    for _, slot in ipairs(SEARCH_SLOTS) do
        local list = cands[slot];
        for _, c in ipairs(list) do
            local a = copy_assign(start);
            a[slot] = c;
            -- a duplicate of something worn in another slot scores like the real swap
            for _, s in ipairs(SEARCH_SLOTS) do
                if s ~= slot and a[s] ~= nil and a[s].key == c.key then a[s] = nil; end
            end
            c.gain = ctx.eval(sum_assign(a, ctx), ctx).score - base;
        end
        table.sort(list, function(x, y)
            if x.gain ~= y.gain then return x.gain > y.gain; end
            return x.key < y.key;
        end);
        -- keep the useful ones (cap the list; the long tail never wins)
        local keep = {};
        for i = 1, math.min(#list, 60) do keep[i] = list[i]; end
        local top = {};
        for i = 1, math.min(#keep, 8) do top[i] = keep[i]; end
        keep.top = top;
        cands[slot] = keep;
    end
end

---------------------------------------------------------------------------- upgrades
-- Gear you don't have (or have only in storage), from env.db_items (dpgeardb.lua):
--   singles: for each slot, the best item to swap into the best set on its own;
--            the top M.params.upgrade_count are kept, biggest gain first.
--   bis:     the best set when every item is allowed (owned + database), and which
--            of its pieces you don't have.
M.params.upgrades = (M.params.upgrades ~= false);
M.params.upgrade_count = M.params.upgrade_count or 5;
M.params.gear_mode = M.params.gear_mode or 'ACE';   -- 'any' | 'ACE' | 'CW' | 'WEW' (gear you don't have: only what this mode can get)

local function has_slot(mask, s) return math.floor((mask or 0) / 2 ^ s) % 2 == 1; end

-- How hard an item is to get, from where it comes from: 0 you have it .. 4 very
-- hard, with a word for it. A guess from the source text (bg-wiki CatsEyeXI pages).
local DIFF_WORDS = {
    { 4, 'very hard', { 'hnm', 'sky', 'sea', 'kirin', 'absolute virtue', 'jailer', 'einherjar', 'odin', 'king behemoth',
        'nidhogg', 'aspidochelone', 'tiamat', 'jormungand', 'vrtra', 'relic', 'mythic', 'empyrean', 'ark angel' } },
    { 3, 'hard', { 'nm', 'notorious', 'dynamis', 'limbus', 'salvage', 'nyzul', 'zeni', 'voidwatch', 'abyssea', 'vnm', 'drop' } },
    { 2, 'medium', { 'quest', 'mission', 'bcnm', 'kcnm', 'enm', 'assault', 'campaign', 'reward', 'trade', 'exchange', 'points' } },
    { 1, 'easy', { 'vendor', 'shop', 'purchase', 'guild', 'craft', 'synth', 'auction', 'sold', 'npc' } },
};
function M.difficulty(d)
    if d == nil then return 2, 'unknown'; end
    if d.owned and d.owned ~= 'carried' then return 0, 'you have it (' .. tostring(d.owned) .. ')'; end
    if d.owned and d.aug then return 1, 'augment yours'; end
    if not d.wiki then return 2, 'retail item, source unknown'; end
    -- "drop/craft/quest" = any of these: the easiest alternative counts; within one
    -- alternative the hardest word ("Smithing Guild NMs" is an NM)
    local best_r = nil;
    for alt in ((d.src or '') .. '/'):gmatch('([^/]*)/') do
        local t = ' ' .. alt:lower():gsub('[^%w]+', ' ') .. ' ';
        local hit = nil;
        for _, row in ipairs(DIFF_WORDS) do
            for _, w in ipairs(row[3]) do
                if t:find(' ' .. w .. ' ', 1, true) or t:find(' ' .. w .. 's ', 1, true) or t:find(' ' .. w .. 'ed ', 1, true)
                    or t:find(' ' .. w .. 'ped ', 1, true) then
                    hit = row; break;
                end
            end
            if hit then break; end
        end
        if hit and (best_r == nil or hit[1] < best_r[1]) then best_r = hit; end
    end
    if best_r then return best_r[1], best_r[2]; end
    return 2, 'medium';
end

-- The upgrade path. dbc = database candidates per slot (find_upgrades). Each step
-- tries the most promising few per slot on top of the current set, re-picks the
-- other slots around it (one-slot moves over your gear + the path so far), and
-- keeps the biggest gain. Stops at M.params.plan_steps steps or below 0.2%.
M.params.plan_steps = M.params.plan_steps or 8;
function M.upgrade_plan(ctx, cands, start, dbc, base)
    local function dps(a) return ctx.eval(sum_assign(a, ctx), ctx).dps; end
    local allowed = {};
    for _, slot in ipairs(SEARCH_SLOTS) do
        local l = {};
        local src = cands[slot].top or cands[slot];
        for i = 1, math.min(#src, 10) do l[#l + 1] = src[i]; end
        if start[slot] then
            local f = false;
            for _, c in ipairs(l) do if c == start[slot] then f = true; end end
            if not f then l[#l + 1] = start[slot]; end
        end
        allowed[slot] = l;
    end
    local cur, cur_dps = copy_assign(start), base;
    local function refit(a)
        local s = dps(a);
        for _pass = 1, 3 do
            local improved = false;
            for _, slot in ipairs(SEARCH_SLOTS) do
                if not (a[slot] and a[slot]._pinned) then
                    local keep, bs, bc = a[slot], s, a[slot];
                    for _, c in ipairs(allowed[slot]) do
                        if c ~= keep then
                            a[slot] = nil;
                            if not conflicts(a, slot, c) then
                                a[slot] = c;
                                local v = dps(a);
                                if v > bs + 1e-9 then bs, bc = v, c; end
                            end
                        end
                    end
                    a[slot] = bc;
                    if bc ~= keep then s = bs; improved = true; end
                end
            end
            if not improved then break; end
        end
        return s;
    end
    local steps, used = {}, {};
    for _step = 1, M.params.plan_steps do
        local best_g, best_a, best_c, best_slot = nil, nil, nil, nil;
        for _, slot in ipairs(SEARCH_SLOTS) do
            -- quick score of every candidate in this slot, then refit the top 3
            local scored = {};
            for _, c in ipairs(dbc[slot]) do
                if not used[c.db] then
                    local a = copy_assign(cur);
                    a[slot] = nil;
                    if not conflicts(a, slot, c) then
                        a[slot] = c;
                        local g = dps(a) - cur_dps;
                        if g > -0.02 * math.max(1, cur_dps) then scored[#scored + 1] = { c = c, g = g }; end
                    end
                end
            end
            table.sort(scored, function(x, y) return x.g > y.g; end);
            for i = 1, math.min(3, #scored) do
                local c = scored[i].c;
                local a = copy_assign(cur);
                a[slot] = nil;
                a[slot] = c;
                c._pinned = true;
                local v = refit(a);
                c._pinned = nil;
                local g = v - cur_dps;
                if best_g == nil or g > best_g then best_g, best_a, best_c, best_slot = g, a, c, slot; end
            end
        end
        if best_g == nil or best_g < 0.002 * math.max(1, cur_dps) then break; end
        used[best_c.db] = true;
        -- from now on the item is yours: every slot it fits may use it
        for _, slot in ipairs(SEARCH_SLOTS) do
            for _, c in ipairs(dbc[slot]) do
                if c.db == best_c.db then allowed[slot][#allowed[slot] + 1] = c; end
            end
        end
        local diff, dword = M.difficulty(best_c.db);
        cur, cur_dps = best_a, cur_dps + best_g;
        local swapped = {};
        for _, slot in ipairs(SEARCH_SLOTS) do
            if slot ~= best_slot and cur[slot] ~= (steps[#steps] and steps[#steps].assign or start)[slot] then
                swapped[#swapped + 1] = slot;
            end
        end
        steps[#steps + 1] = {
            slot = best_slot, item = best_c, gain = best_g, pct = base > 0 and best_g / base * 100 or 0,
            total = cur_dps, total_pct = base > 0 and (cur_dps / base - 1) * 100 or 0,
            diff = diff, diff_word = dword, assign = copy_assign(cur), also = swapped,
        };
    end
    return steps;
end

function M.find_upgrades(ctx, cands, best, env)
    local db = env.db_items;
    if db == nil or #db == 0 then return nil; end
    local usable_ids = {};
    for _, it in ipairs(env.items or {}) do if it.usable then usable_ids[it.id] = true; end end
    for _, e in pairs(env.equipped or {}) do usable_ids[e.id] = true; end

    local base_eval = ctx.eval(sum_assign(best, ctx), ctx);
    local base = base_eval.dps;
    -- database candidates per slot (items you can already wear are in the normal search)
    local dbc = {};
    for _, slot in ipairs(SEARCH_SLOTS) do dbc[slot] = {}; end
    for i, d in ipairs(db) do
        -- items you can already wear are in the normal search; the exception is a
        -- fully augmented version of one of them (augment headroom: "augment yours")
        if (d.id == nil or not usable_ids[d.id] or (d.wiki and d.aug and not d.pick)) and not M.is_excluded(d.name) then
            for _, slot in ipairs(SEARCH_SLOTS) do
                if has_slot(d.slots, slot) then
                    dbc[slot][#dbc[slot] + 1] = {
                        id = d.id or -i, name = d.name, st = d.st, rare = d.rare, slot = slot,
                        key = -(i * 16 + slot), db = d,
                    };
                end
            end
        end
    end

    -- singles
    local per_slot = {};
    for _, slot in ipairs(SEARCH_SLOTS) do
        local top;
        for _, c in ipairs(dbc[slot]) do
            local a = copy_assign(best);
            a[slot] = nil;
            if not conflicts(a, slot, c) then
                a[slot] = c;
                local d = ctx.eval(sum_assign(a, ctx), ctx).dps - base;
                if d > 1e-6 and (top == nil or d > top.gain) then
                    top = { slot = slot, item = c, gain = d, replaces = best[slot] };
                end
            end
        end
        if top ~= nil then per_slot[#per_slot + 1] = top; end
    end
    -- ear 1 / ear 2 and ring 1 / ring 2: the same item once, at its better slot
    table.sort(per_slot, function(a, b) return a.gain > b.gain; end);
    local singles, seen = {}, {};
    for _, u in ipairs(per_slot) do
        local k = u.item.db;
        if not seen[k] then
            seen[k] = true;
            u.pct = base > 0 and u.gain / base * 100 or 0;
            singles[#singles + 1] = u;
            if #singles >= M.params.upgrade_count then break; end
        end
    end

    -- upgrade path: one item at a time, each the biggest gain on top of the ones
    -- before (the rest of the set re-picked around it), with the running total
    local plan = M.upgrade_plan(ctx, cands, best, dbc, base);

    -- best in slot: owned + database together
    local all = {};
    for _, slot in ipairs(SEARCH_SLOTS) do
        local l = {};
        for _, c in ipairs(cands[slot]) do l[#l + 1] = c; end
        for _, c in ipairs(dbc[slot]) do l[#l + 1] = c; end
        all[slot] = l;
    end
    rank_candidates(all, ctx, best);
    local bis_assign = optimize(ctx, all, best, 120000);
    local bis_eval = ctx.eval(sum_assign(bis_assign, ctx), ctx);
    local missing = {};
    for _, slot in ipairs(SEARCH_SLOTS) do
        local c = bis_assign[slot];
        if c ~= nil and c.db ~= nil then missing[#missing + 1] = { slot = slot, item = c }; end
    end
    return {
        singles = singles, base = base, all = all, plan = plan,
        bis = { dps = bis_eval.dps, pct = base > 0 and (bis_eval.dps / base - 1) * 100 or 0,
            assign = bis_assign, missing = missing },
        db_count = #db,
    };
end

---------------------------------------------------------------------------- weapons
-- Other main-hand weapons (yours, and the database's when env.db_items is there).
-- Each weapon gets its own damage, delay, combat skill (your skill level for that
-- weapon type: Accuracy / Attack) and weaponskill (your chosen WS if the weapon
-- can use it, else the hardest-hitting one). They are scored with the armour held
-- at the best set, then the best few have their armour searched again.
-- Off hand: two-handed and hand-to-hand weapons take none; a one-handed weapon
-- keeps your current off-hand (weapon when dual wielding, shield otherwise).
-- When dual wielding, off-hand weapons are tried too, with your main hand.
-- Not modelled for other weapons: "occasionally attacks N times", weapon-granted
-- WS bonuses, Martial Arts / delay % on the weapon itself.
local function clone(t) local o = {}; for k, v in pairs(t) do o[k] = v; end return o; end
local function skill_of(w) return (w == nil) and 1 or (w.h2h and 1 or (w.skill or 0)); end

function M.weapon_ctx(ctx, env, armor, main, sub, main_st, sub_st)
    local x = clone(ctx);
    x.bare = clone(ctx.bare);
    local sk = env.skills or {};
    local from, to = sk[skill_of(env.main)], sk[skill_of(main)];
    x.skill_delta = 0;
    if from ~= nil and to ~= nil and from ~= to then
        -- combat skill: Accuracy through the skill curve, Attack 1:1 (before % attack)
        x.bare.acc = x.bare.acc + M.acc_from_skill(to) - M.acc_from_skill(from);
        x.bare.atk = x.bare.atk + (to - from);
        x.skill_delta = to - from;
    end
    x.str_atk = M.str_atk_mult(main);
    x.main, x.sub = main, sub;
    x.h2h = main.h2h and true or false;
    x.skill = skill_of(main);
    x.dual = sub ~= nil and not main.h2h;
    -- the off hand's Accuracy / Attack for this pair (checkparam's gap only fits your own pair)
    M.set_offhand(x, env, sub, sub == env.sub and x.skill == skill_of(env.main));
    local fb = zero_stats();
    local e2 = env.equipped and env.equipped[2] or nil;
    if e2 ~= nil then add_into(fb, e2.st, 1); end
    if main_st ~= nil then add_into(fb, main_st, 1); end
    if sub_st ~= nil then add_into(fb, sub_st, 1); end
    x.fixed_base = fb;
    M.set_food(x, ctx.food_id, ctx.food);
    x.weapon_type = M.weapon_type(main);
    x.ws_options = M.ws_options(x.weapon_type, env.job, env.level);
    x.ws_name = M.pick_ws(x.ws_options, env.job, env.last_ws);
    x.ws_auto = x.ws_name == nil;
    x.ws = nil;
    if x.ws_auto and dpws and #x.ws_options > 0 then x.ws_name = auto_ws(x, sum_assign(armor, x)); end
    M.ws_weapon_rules(x);
    x.ws = (dpws and x.ws_name) and dpws.LIST[x.ws_name] or nil;
    x.ws_fixed, x.ws_fixed_from, x.ws_sim = nil, nil, nil;
    if x.mode ~= 'ws' and x.ws ~= nil then
        -- TP set: the WS is scored in the same armour (for every weapon alike)
        local we = evaluate_ws(sum_assign(armor, x), x);
        x.ws_fixed, x.ws_fixed_from, x.ws_sim = we.ws_dmg, 'same set', we.sim;
    end
    -- another weapon: not this weapon's Aftermath
    if not (main and ctx.main and main.id ~= nil and main.id == ctx.main.id) then x.am_plan = nil; end
    return x;
end

function M.find_weapons(ctx, env, cands, best, up)
    if env.main == nil then return nil; end
    local eq = env.equipped or {};
    local e0, e1 = eq[0], eq[1];
    local cur_main, cur_sub = env.main, env.sub;
    local main_st = e0 and e0.st or zero_stats();
    local sub_st = e1 and e1.st or nil;

    -- the off hand that goes with main-hand weapon w
    local function sub_for(w)
        if w.h2h then return nil, nil; end
        if w.two_handed then
            if cur_main.two_handed then return nil, sub_st; end   -- your grip
            return nil, nil;
        end
        if ctx.dual then return cur_sub, sub_st; end
        if not cur_main.two_handed and not cur_main.h2h then return nil, sub_st; end   -- your shield
        return nil, nil;
    end

    local list = {};
    local seen = {};
    if e0 ~= nil then seen[e0.id] = true; end
    local usable_ids = {};
    for _, it in ipairs(env.items or {}) do
        if it.usable then usable_ids[it.id] = true; end
        if it.usable and it.w ~= nil and has_slot(it.slots, 0) and not seen[it.id] and not M.is_excluded(it.name) then
            seen[it.id] = true;
            list[#list + 1] = { w = it.w, st = it.st, name = it.name, id = it.id, rare = it.rare, owned = 'carried' };
        end
    end
    for _, d in ipairs(env.db_items or {}) do
        if d.w ~= nil and has_slot(d.slots, 0) and (d.id == nil or not usable_ids[d.id]) and not (d.id and e0 and d.id == e0.id)
            and not M.is_excluded(d.name) then
            list[#list + 1] = { w = d.w, st = d.st, name = d.name, id = d.id, rare = d.rare, db = d, owned = d.owned };
        end
    end

    local function score(x, armor) return x.eval(sum_assign(armor, x), x); end
    local cur_x = M.weapon_ctx(ctx, env, best, cur_main, cur_sub, main_st, sub_st);
    local cur_args = { cur_main, cur_sub, main_st, sub_st };
    -- score a weapon in armour `a` (its WS worked out in that same armour)
    local function rescore(args, a)
        local x2 = M.weapon_ctx(ctx, env, a, args[1], args[2], args[3], args[4]);
        return score(x2, a).dps, x2;
    end
    local base = score(cur_x, best).dps;
    local res = {
        base = base, cur = { name = (e0 and e0.name) or cur_main.name or 'Unarmed', ws = cur_x.ws_name },
        list = {}, subs = {}, count = #list,
    };

    -- main hands: only the weapon type the weaponskill is picked for (the WS row's
    -- weapon type; "Your weapon" = the type you hold), so the sets can do that WS
    local want_type = M.params.ws_type or M.weapon_type(cur_main);
    if M.params.ws_type == nil and M.params.ws_name ~= nil and dpws ~= nil then
        -- a WS picked for your weapon: its type (the same, unless the data says otherwise)
        local ws_ = dpws.LIST[M.params.ws_name];
        if ws_ ~= nil and ws_.w ~= nil then want_type = ws_.w; end
    end
    res.weapon_type = want_type;
    local scored = {};
    for _, c in ipairs(list) do
        local skip = want_type ~= nil and M.weapon_type(c.w) ~= want_type;
        local sub, sst = sub_for(c.w);
        -- one rare item can't be in both hands
        if sub ~= nil and c.rare and c.id ~= nil and sub.id == c.id then skip = true; end
        if not skip then
            local x = M.weapon_ctx(ctx, env, best, c.w, sub, c.st, sst);
            -- a relic WS picked by hand: only its relic weapon can do it
            if not (ctx.mode == 'ws' and x.ws == nil) and not (x.ws_blocked and not x.ws_auto) then
                local e = score(x, best);
                scored[#scored + 1] = { item = c, x = x, dps = e.dps, gain = e.dps - base, ws = x.ws_name, args = { c.w, sub, c.st, sst } };
            end
        end
    end
    table.sort(scored, function(a, b) return a.dps > b.dps; end);
    res.scored = scored;        -- every weapon tried (the Upgrades tab lists the top few)

    -- the best few: search the armour again for that weapon (your armour)
    for i = 1, math.min(#scored, 3) do
        local s = scored[i];
        local a = optimize(s.x, cands, best, 30000);
        s.dps2 = rescore(s.args, a);
        s.assign2 = a;
    end
    local cur_a = optimize(cur_x, cands, best, 30000);
    res.base2 = rescore(cur_args, cur_a);
    for i = 1, math.min(#scored, 3) do
        local s = scored[i];
        s.pct2 = res.base2 > 0 and (s.dps2 / res.base2 - 1) * 100 or 0;
    end

    for _, s in ipairs(scored) do
        if s.gain > 1e-6 and #res.list < M.params.upgrade_count then
            s.pct = base > 0 and s.gain / base * 100 or 0;
            res.list[#res.list + 1] = s;
        end
        if res.owned_best == nil and s.item.db == nil and s.gain > 1e-6 then
            s.pct = base > 0 and s.gain / base * 100 or 0;
            res.owned_best = s;
        end
    end

    -- off-hand weapons (dual wielding): your main hand, each other one-handed weapon
    if ctx.dual and cur_sub ~= nil then
        local sbase = base;
        local subs = {};
        for _, c in ipairs(list) do
            if not c.w.two_handed and not c.w.h2h and not (c.rare and e0 and c.id == e0.id) then
                local x = M.weapon_ctx(ctx, env, best, cur_main, c.w, main_st, c.st);
                local e = score(x, best);
                if e.dps - sbase > 1e-6 then
                    subs[#subs + 1] = { item = c, dps = e.dps, gain = e.dps - sbase, pct = sbase > 0 and (e.dps / sbase - 1) * 100 or 0, ws = x.ws_name };
                end
            end
        end
        table.sort(subs, function(a, b) return a.gain > b.gain; end);
        for i = 1, math.min(#subs, M.params.upgrade_count) do res.subs[i] = subs[i]; end
    end

    -- best in slot with weapons: the top weapons (and yours) with every armour piece
    if up ~= nil and up.all ~= nil then
        local tries = { { item = nil, x = cur_x, args = cur_args } };
        for i = 1, math.min(#scored, 3) do tries[#tries + 1] = scored[i]; end
        local top;
        for _, t in ipairs(tries) do
            local a = optimize(t.x, up.all, (up.bis and up.bis.assign) or best, 40000);
            local d, x2 = rescore(t.args, a);
            if top == nil or d > top.dps then top = { item = t.item, x = x2, dps = d, assign = a }; end
        end
        local missing = {};
        for _, slot in ipairs(SEARCH_SLOTS) do
            local c = top.assign[slot];
            if c ~= nil and c.db ~= nil then missing[#missing + 1] = { slot = slot, item = c }; end
        end
        res.bis = {
            item = top.item, ws = top.x.ws_name, dps = top.dps, assign = top.assign, missing = missing,
            pct = base > 0 and (top.dps / base - 1) * 100 or 0,
        };
    end
    return res;
end

---------------------------------------------------------------------------- whole sets
-- For the Equipment tab's set views. A set is { [slot 0..15] = { id, name, st, w } }
-- (w = weapon numbers for slots 0 / 1, from dpgeardb.weapon). Scored with the last
-- result of `mode`, with the food you eat now, so every set is scored alike.
-- Returns the evaluation (dps, ws_dmg, acc, hit, total_haste, stp, ...) and the WS name.
function M.score_set(mode, set)
    local r = M.states[mode].result;
    if r == nil or r.env == nil then return nil, 'no result'; end
    local ctx, env = r.ctx, r.env;
    local x = clone(ctx);
    M.set_food(x, ctx.cur_food_id, ctx.cur_food);
    local assign = {};
    for _, s in ipairs(SEARCH_SLOTS) do
        local e = set[s];
        if e ~= nil and e.st ~= nil then assign[s] = { st = e.st, id = e.id, key = -2000 - s }; end
    end
    local m, sb = set[0], set[1];
    local e0, e1 = env.equipped[0], env.equipped[1];
    local same = ((m and m.id) == (e0 and e0.id)) and ((sb and sb.id) == (e1 and e1.id));
    if same then
        if mode ~= 'ws' then x.ws_fixed, x.ws_fixed_from, x.ws_sim = ctx.cur_ws_fixed, ctx.cur_ws_fixed_from, ctx.cur_ws_sim; end
    else
        local mw = m and m.w or nil;
        if mw == nil then return nil, 'no weapon in the main hand'; end
        local sw = sb and sb.w or nil;
        if mw.two_handed or mw.h2h then sw = nil; end
        x = M.weapon_ctx(x, env, assign, mw, sw, m.st, sb and sb.st or nil);
        if mode == 'ws' and x.ws == nil then return nil, 'no weaponskill for that weapon'; end
    end
    local e = x.eval(sum_assign(assign, x), x);
    return e, x.ws_name;
end

-- The sets a result found, in the set format above:
--   'mine' - best set of your gear (with the weapons you hold);
--   'all'  - best in slot with every item, weapons included when they were searched.
function M.result_set(mode, which)
    local r = M.states[mode].result;
    if r == nil or r.env == nil then return nil; end
    local env = r.env;
    local set = {};
    for s = 0, 2 do
        local e = env.equipped[s];
        if e ~= nil then
            set[s] = { id = e.id, name = e.name, st = e.st, bag = e.bag, index = e.index,
                w = (s == 0 and env.main) or (s == 1 and env.sub) or nil };
        end
    end
    local assign = r.assign;
    if which == 'all' then
        local wp, up = r.weapons, r.upgrades;
        if wp ~= nil and wp.bis ~= nil then
            assign = wp.bis.assign;
            local it = wp.bis.item;
            if it ~= nil then
                set[0] = { id = it.id, name = it.name, st = it.st, w = it.w, db = it.db };
                if it.w.two_handed or it.w.h2h then
                    set[1] = (env.main and env.main.two_handed and not it.w.h2h) and set[1] or nil;
                elseif not (env.sub ~= nil) and env.main and (env.main.two_handed or env.main.h2h) then
                    set[1] = nil;
                end
            end
        elseif up ~= nil and up.bis ~= nil then
            assign = up.bis.assign;
        else
            return nil;
        end
    end
    for _, s in ipairs(SEARCH_SLOTS) do
        local c = assign and assign[s] or nil;
        if c ~= nil then
            set[s] = { id = c.id, name = c.name, st = c.st, bag = c.bag, index = c.index, db = c.db };
        end
    end
    return set;
end

local SKILL_NAME = { 'H2H', 'Dagger', 'Sword', 'G.Sword', 'Axe', 'G.Axe', 'Scythe', 'Polearm', 'Katana', 'G.Katana', 'Club', 'Staff' };
M.SKILL_NAME = SKILL_NAME;
function M.weapon_where(c)
    if c == nil then return ''; end
    if c.db ~= nil then return M.upgrade_where(c.db); end
    return 'you have it';
end
-- "Main: Woodlander +1 (Axe 40/276, Rampage) +12.3 (+4.1%) - Obtained via ..."
function M.describe_weapon(s, hand)
    local w = s.item.w;
    local line = ('%s: %s (%s %d/%d%s) %+.1f (%+.1f%%)'):format(hand or 'Main', s.item.name,
        SKILL_NAME[w.skill] or '?', w.damage or 0, w.delay or 0, s.ws and (', ' .. s.ws) or '', s.gain, s.pct or 0);
    if s.pct2 ~= nil and math.abs(s.pct2 - (s.pct or 0)) >= 0.1 then
        line = line .. (' [%+.1f%% with armour re-picked for it]'):format(s.pct2);
    end
    return line .. ' - ' .. M.weapon_where(s.item);
end

-- "Head: Walahra Turban +3.1 (+2.4%) for Optical Hat - Obtained via Gajaad [ACE/CW/WEW]"
local function short_src(s)
    if s == nil or s == '' then return nil; end
    s = s:gsub('%s+', ' ');
    if #s > 70 then s = s:sub(1, 67) .. '...'; end
    return s;
end
function M.upgrade_where(d)
    local parts = {};
    if d.owned and d.owned ~= 'carried' then parts[#parts + 1] = 'you have it: ' .. d.owned;
    elseif d.owned and d.aug then parts[#parts + 1] = 'yours, once fully augmented'; end
    if d.wiki then
        parts[#parts + 1] = short_src(d.src) or 'CatsEyeXI gear';
        if d.aug then parts[#parts + 1] = d.pick and 'augments picked by you (not counted)' or 'fully augmented'; end
    else
        parts[#parts + 1] = 'retail item (not on the CatsEyeXI list)';
    end
    if d.modes and d.modes ~= '' then parts[#parts + 1] = '[' .. d.modes .. ']'; end
    return table.concat(parts, ' - ');
end
function M.describe_upgrade(u)
    local d = u.item.db;
    local slot = SLOT_NAME[u.slot] or '?';
    slot = slot:gsub(' %d$', '');
    return ('%s: %s %+.1f (%+.1f%%)%s - %s'):format(slot, u.item.name, u.gain, u.pct,
        u.replaces and (' over ' .. u.replaces.name) or '', M.upgrade_where(d));
end

-- Upgrades tab: for every slot, the best set's item and the top `n` other items
-- for it (yours and the gear list's), each swapped alone into the best set with
-- everything else kept. Main hand: every weapon the weapon search tried.
-- Returned per slot: { slot, now = { name, value }, list = { { item, value, delta,
-- pct, owned, where, diff, diff_word } } }, value = DPS (TP) or damage (WS).
-- Cached on the result.
function M.slot_options(mode, n)
    n = n or 5;
    local r = M.states[mode] and M.states[mode].result;
    if r == nil or r.ctx == nil or r.assign == nil then return nil; end
    if r.slot_opts ~= nil and r.slot_opts.n == n then return r.slot_opts; end
    local ctx, best = r.ctx, r.assign;
    local function value(e) return (mode == 'ws') and (e.ws_dmg or e.score or e.dps) or e.dps; end
    local base_e = ctx.eval(sum_assign(best, ctx), ctx);
    local base = value(base_e);
    local up = r.upgrades;
    if up ~= nil and up.error ~= nil then up = nil; end
    local out = { n = n, base = base, slots = {} };
    for _, slot in ipairs(SEARCH_SLOTS) do
        -- your gear, then the gear list's (when the upgrade search ran)
        local pool, seen = {}, {};
        local function add(c)
            if c == nil then return; end
            local k = c.db and ('db' .. tostring(c.db.id or c.db.name) .. (c.db.aug and 'a' or '')) or ('k' .. tostring(c.key));
            if not seen[k] then seen[k] = true; pool[#pool + 1] = c; end
        end
        for _, c in ipairs((r.cands or {})[slot] or {}) do add(c); end
        if up ~= nil and up.all ~= nil then
            for _, c in ipairs(up.all[slot] or {}) do if c.db ~= nil then add(c); end end
        end
        local cur = best[slot];
        local rows, names = {}, {};
        for _, c in ipairs(pool) do
            if cur == nil or c.key ~= cur.key then
                local a = copy_assign(best);
                a[slot] = nil;
                -- the same item worn in another slot moves here
                for _, s2 in ipairs(SEARCH_SLOTS) do
                    if a[s2] ~= nil and a[s2].key == c.key then a[s2] = nil; end
                end
                if not conflicts(a, slot, c) then
                    a[slot] = c;
                    local v = value(ctx.eval(sum_assign(a, ctx), ctx));
                    rows[#rows + 1] = { item = c, value = v, delta = v - base, pct = base > 0 and (v / base - 1) * 100 or 0 };
                end
            end
        end
        table.sort(rows, function(x, y)
            if x.value ~= y.value then return x.value > y.value; end
            return tostring(x.item.name) < tostring(y.item.name);
        end);
        local list = {};
        for _, row in ipairs(rows) do
            -- one row per item name (two copies, a +1 kept apart by its name)
            local nm = tostring(row.item.name) .. (row.item.db and row.item.db.aug and ' (aug)' or '');
            if not names[nm] and not (cur and cur.name == row.item.name and row.item.db == nil) then
                names[nm] = true;
                local d = row.item.db;
                row.owned = (d == nil) or (d.owned ~= nil and d.owned ~= 'carried' and not d.aug) or false;
                row.where = d and M.upgrade_where(d) or 'you have it';
                row.diff, row.diff_word = M.difficulty(d);
                if d == nil then row.diff, row.diff_word = 0, 'you have it'; end
                list[#list + 1] = row;
                if #list >= n then break; end
            end
        end
        out.slots[#out.slots + 1] = { slot = slot, now = cur and { name = cur.name, item = cur, value = base } or nil, list = list };
    end
    -- main hand: the weapon search (each weapon with its own WS and skill)
    local wp = r.weapons;
    if wp ~= nil and wp.error == nil and wp.scored ~= nil then
        local list, names = {}, {};
        local wbase = wp.base or 0;
        for _, s in ipairs(wp.scored) do
            local nm = tostring(s.item.name);
            if not names[nm] and nm ~= tostring(wp.cur and wp.cur.name) then
                names[nm] = true;
                local d = s.item.db;
                local row = { item = s.item, value = s.dps, delta = s.dps - wbase, pct = wbase > 0 and (s.dps / wbase - 1) * 100 or 0,
                    ws = s.ws, owned = (d == nil) or (d.owned ~= nil and d.owned ~= 'carried'), where = M.weapon_where(s.item) };
                row.diff, row.diff_word = M.difficulty(d);
                if d == nil then row.diff, row.diff_word = 0, 'you have it'; end
                list[#list + 1] = row;
                if #list >= n then break; end
            end
        end
        table.insert(out.slots, 1, { slot = 0, now = { name = wp.cur and wp.cur.name or '?', value = wbase, ws = wp.cur and wp.cur.ws }, list = list, weapon = true });
    end
    r.slot_opts = out;
    return out;
end

-- mode: 'tp' (default) or 'ws'. Results are kept per mode (M.states[mode]).
function M.calculate(c, mode)
    mode = (mode == 'ws') and 'ws' or 'tp';
    local S = M.states[mode];
    S.error = nil;

    local ok, err = pcall(function()
        local env = H.gather();
        if env == nil or env.main == nil then error('Equip a main-hand weapon first.'); end
        local sit = M.apply_latents(env, mode);
        local ctx, worn = M.build_context(env, c);
        ctx.mode = mode;
        ctx.latent_sit = sit;
        ctx.eval = (mode == 'ws') and evaluate_ws or evaluate_tp;
        -- Aftermath of the weapon you hold (its WS sets come from M.calc_am_sets)
        ctx.am, ctx.am_plan = nil, nil;
        if mode == 'tp' and dpam ~= nil and M.params.aftermath ~= 'off' then
            local e0 = env.equipped[0];
            local a = e0 and dpam.for_weapon(e0.id) or nil;
            local sets = M.am_sets;
            if a ~= nil and sets ~= nil and sets.weapon == e0.id and next(sets.levels) ~= nil then ctx.am = a; end
        end
        if mode == 'ws' and ctx.ws == nil then
            if dpws == nil then error('dpws.lua is missing from the addon folder.'); end
            error(('No CatsEyeXI weaponskill data for %s on %s.'):format(ctx.weapon_type or 'this weapon', env.job or 'this job'));
        end

        -- starting assignment = what you are wearing
        local start = {};
        local cands = slot_candidates(env, ctx);
        for _, slot in ipairs(SEARCH_SLOTS) do
            local e = env.equipped[slot];
            if e ~= nil then
                local key = e.bag * 256 + e.index;
                for _, cd in ipairs(cands[slot]) do
                    if cd.key == key then start[slot] = cd; break; end
                end
                if start[slot] == nil then
                    start[slot] = { id = e.id, bag = e.bag, index = e.index, name = e.name, st = e.st,
                        key = key, rare = e.rare, slot = slot };
                    table.insert(cands[slot], start[slot]);
                end
            end
        end
        -- gear you left out: not a candidate, and the search starts without it (your
        -- current set is still scored as you wear it)
        local seed = start;
        if next(M.excluded) ~= nil then
            seed = {};
            for _, slot in ipairs(SEARCH_SLOTS) do
                local l = {};
                for _, cd in ipairs(cands[slot]) do if not M.is_excluded(cd.name) then l[#l + 1] = cd; end end
                cands[slot] = l;
                if start[slot] ~= nil and not M.is_excluded(start[slot].name) then seed[slot] = start[slot]; end
            end
        end

        -- Food choices to try. The current set is always scored with the food
        -- you're eating now, so the gain includes a food change.
        local cur_food_id, cur_food = ctx.food_id, ctx.food;
        local choices = {};
        local fp = M.params.food;
        local function add_choice(id)
            for _, ch in ipairs(choices) do if ch.id == id then return; end end
            local st_ = (id ~= nil and dpfood) and dpfood.stats(id, ctx.race) or nil;
            if id ~= nil and st_ == nil then return; end
            choices[#choices + 1] = { id = id, stats = st_ };
        end
        if fp == 'best' then
            add_choice(cur_food_id);
            for _, id in ipairs(env.food_owned or {}) do add_choice(id); end
            add_choice(nil);
        elseif fp == 'compare' or fp == 'favs' then
            -- the foods you ticked (or starred), against what you eat now
            add_choice(cur_food_id);
            local set = (fp == 'favs') and M.params.food_favs or M.params.food_compare;
            for id in pairs(set or {}) do add_choice(id); end
        elseif fp == 'none' then
            add_choice(nil);
        elseif type(fp) == 'number' then
            add_choice(fp);
        else
            choices[1] = { id = cur_food_id, stats = cur_food };
        end
        if #choices == 0 then choices[1] = { id = cur_food_id, stats = cur_food }; end

        -- TP set: the weaponskill is done in the WS set (if one was found for this
        -- WS and food), otherwise in what you wear now.
        local function use_food(ch)
            M.set_food(ctx, ch.id, ch.stats);
            ctx.ws_fixed, ctx.ws_fixed_from, ctx.ws_sim = nil, nil, nil;
            if mode == 'tp' and ctx.ws ~= nil then
                local wr = M.states.ws.result;
                if wr ~= nil and wr.ctx.ws_name == ctx.ws_name and wr.ctx.ws_tp == ctx.ws_tp and wr.ctx.food_id == ch.id then
                    ctx.ws_fixed, ctx.ws_fixed_from, ctx.ws_sim = wr.best.ws_dmg, 'best WS set', wr.best.sim;
                else
                    local wg = sum_assign(start, ctx);
                    local we = evaluate_ws(wg, ctx);
                    if ctx.ja_groups then M.attach_ja(we, wg, ctx, evaluate_ws); end
                    ctx.ws_fixed, ctx.ws_fixed_from, ctx.ws_sim = we.ws_dmg, 'current gear', we.sim;
                end
            end
        end

        use_food({ id = cur_food_id, stats = cur_food });
        local cur_eval = ctx.eval(sum_assign(start, ctx), ctx);
        local cur_ws_fixed, cur_ws_from, cur_ws_sim = ctx.ws_fixed, ctx.ws_fixed_from, ctx.ws_sim;

        -- quick look at each food with your current gear; full search on the top 3
        for _, ch in ipairs(choices) do
            use_food(ch);
            ch.quick = ctx.eval(sum_assign(start, ctx), ctx).score;
        end
        table.sort(choices, function(p_, q_) return p_.quick > q_.quick; end);
        local n_try = math.min(#choices, (fp == 'compare' or fp == 'favs') and 5 or 3);

        use_food(choices[1]);
        rank_candidates(cands, ctx, seed);
        -- the worn items must stay candidates even if ranked low
        for _, slot in ipairs(SEARCH_SLOTS) do
            local s = seed[slot];
            if s ~= nil then
                local found = false;
                for _, cd in ipairs(cands[slot]) do if cd.key == s.key then found = true; break; end end
                if not found then table.insert(cands[slot], s); end
            end
        end

        local best, best_eval, best_food, evals = nil, nil, nil, 0;
        for i = 1, n_try do
            use_food(choices[i]);
            local b_, _, ev = optimize(ctx, cands, seed, math.floor(250000 / n_try));
            evals = evals + ev;
            M.yield(0.6 * i / n_try);
            local e_ = ctx.eval(sum_assign(b_, ctx), ctx);
            if best_eval == nil or e_.score > best_eval.score then
                best, best_eval, best_food = b_, e_, choices[i];
            end
        end
        use_food(best_food);
        ctx.cur_food_id, ctx.cur_ws_fixed, ctx.cur_ws_fixed_from, ctx.cur_ws_sim = cur_food_id, cur_ws_fixed, cur_ws_from, cur_ws_sim;
        ctx.cur_food = cur_food;
        ctx.foods_tried = #choices;

        -- Aftermath: is a second weaponskill to keep it up worth it, at which TP? Then
        -- search the TP set again with that cycle.
        ctx.am_plans = nil;
        if mode == 'tp' and ctx.am ~= nil then
            local want = M.params.aftermath;
            local function pick(plans)
                for _, p_ in ipairs(plans) do
                    if type(want) == 'number' then
                        if p_.plan.tp == want then return p_; end
                    elseif p_.gain > 1.0005 then
                        return p_;
                    end
                end
                return nil;
            end
            local plans = M.am_plans(ctx, best);
            local ch = pick(plans);
            if ch ~= nil then
                ctx.am_plan = ch.plan;
                local b2, _, ev2 = optimize(ctx, cands, best, 120000);
                evals = evals + ev2;
                plans = M.am_plans(ctx, b2);
                local ch2 = pick(plans);
                if ch2 == nil then plans = M.am_plans(ctx, best); ch2 = pick(plans); else best = b2; end
                ctx.am_plan = ch2 and ch2.plan or nil;
                best_eval = ctx.eval(sum_assign(best, ctx), ctx);
                -- your current gear: the same cycle, with the food you eat now
                use_food({ id = cur_food_id, stats = cur_food });
                cur_eval = ctx.eval(sum_assign(start, ctx), ctx);
                use_food(best_food);
            end
            ctx.am_plans = plans;
            local lv = ctx.am_plan and M.am_sets.levels[ctx.am_plan.tp] or nil;
            M.states.am.result = lv and lv.result or nil;
        end

        -- job abilities on cooldown: the simulation switches them on and off
        if ctx.ja_groups then
            use_food({ id = cur_food_id, stats = cur_food });
            M.attach_ja(cur_eval, sum_assign(start, ctx), ctx, ctx.eval);
            use_food(best_food);
            M.attach_ja(best_eval, sum_assign(best, ctx), ctx, ctx.eval);
        end

        local changes = {};
        for _, slot in ipairs(SEARCH_SLOTS) do
            local a, b = start[slot], best[slot];
            local same = (a == nil and b == nil) or (a ~= nil and b ~= nil and a.key == b.key);
            changes[#changes + 1] = {
                slot = slot, from = a, to = b, changed = not same,
            };
        end

        S.result = {
            mode = mode, ctx = ctx, env = env, current = cur_eval, best = best_eval, changes = changes, evals = evals,
            assign = best, cands = cands, excl_version = M.excl_version,
            gain = (cur_eval.dps > 0) and (best_eval.dps / cur_eval.dps - 1) * 100 or 0,
            time = os.clock(),
        };
        M.yield(0.65);
        S.result.sim = M.simulate(S.result);
        M.yield(0.75);
        -- how the best set holds up if the enemy is not what you set (level, evasion, defense)
        if not M._quick and M.params.robust ~= false then
            local okr, rb = pcall(M.robustness, ctx, cands, best, start);
            S.result.robust = okr and rb or { error = tostring(rb):gsub('^[^:]*:%d+: ', '') };
        end
        -- gear you don't have: single upgrades and the best-in-slot set
        if M.params.upgrades and env.db_items ~= nil and not M._quick then
            local oku, up = pcall(M.find_upgrades, ctx, cands, best, env);
            S.result.upgrades = oku and up or { error = tostring(up):gsub('^[^:]*:%d+: ', '') };
        end
        -- other weapons (yours always; the database's when upgrades are on)
        if M.params.weapons ~= false and not M._quick then
            local up = S.result.upgrades;
            if up ~= nil and up.error ~= nil then up = nil; end
            local okw, wr = pcall(M.find_weapons, ctx, env, cands, best, up);
            S.result.weapons = okw and wr or { error = tostring(wr):gsub('^[^:]*:%d+: ', '') };
        end
        -- the model's expected TP after WS for the current gear, for the in-game check
        if mode ~= 'ws' and cur_eval.ws_return ~= nil then
            local okw, W = pcall(require, 'dpwsret');
            if okw and type(W) == 'table' then W.model_avg = cur_eval.ws_return; end
        end
    end);
    if not ok then
        S.error = tostring(err):gsub('^[^:]*:%d+: ', '');
        S.result = nil;
    end
    return S.result;
end

---------------------------------------------------------------------------- Monte Carlo
-- Simulates the current and the best set swing by swing (same random numbers for
-- both, so the comparison is fair). TP tab: M.params.sim_minutes minutes of melee
-- with weaponskills; WS tab: M.params.sim_ws weaponskills.
M.params.sim_minutes = M.params.sim_minutes or M.SIM_DEFAULT.tp;
M.params.sim_ws = M.params.sim_ws or M.SIM_DEFAULT.ws;

-- Enemy uncertainty. The enemy is an estimate: what if it is 5 levels higher or
-- lower, or has high evasion / high defense? Each case gets its own best set (a
-- shorter search); every set is scored in every case. The "safe pick" is the set
-- whose worst case (relative to that case's own best) is the least bad. /check
-- bounds and fight calibration are kept: a case moves the numbers by the
-- difference of the plain estimates. In the TP set the weaponskill damage stays
-- what the WS set gives at your settings (it moves with the enemy the same for
-- every TP set).
M.params.robust = (M.params.robust ~= false);
local function clone_ctx(ctx) local o = {}; for k, v in pairs(ctx) do o[k] = v; end return o; end
function M.scenario_ctx(ctx, lv_delta, kind)
    local P = M.params;
    local base_lv = (ctx.enemy and ctx.enemy.lv) or ctx.level or 75;
    local base_kind = P.enemy_kind or 'normal';
    local lv = math.max(1, math.min(150, base_lv + (lv_delta or 0)));
    local r0 = M.enemy_estimate(base_lv, base_kind, { raw = true });
    local r1 = M.enemy_estimate(lv, kind or base_kind, { raw = true });
    local x = clone_ctx(ctx);
    x.eva = ctx.eva + (r1.eva - r0.eva);
    x.def = math.max(1, ctx.def * (r1.def / math.max(1, r0.def)));
    x.vit = (ctx.vit or 0) + (r1.vit - r0.vit);
    local dlv = math.min(0, (ctx.level or 75) - lv);
    x.lvl_acc = dlv * 4;
    x.ldf = math.max(dlv, -38) * 3 / 64;
    x.scen_lv = lv;
    return x;
end

function M.robustness(ctx, cands, best, start)
    local P = M.params;
    local bk = P.enemy_kind or 'normal';
    local eva_kind = (bk == 'def' or bk == 'both') and 'both' or 'eva';
    local def_kind = (bk == 'eva' or bk == 'both') and 'both' or 'def';
    local scen = {
        { n = 'as set', d = 0 },
        { n = '5 levels higher', d = 5 },
        { n = '5 levels lower', d = -5 },
    };
    if eva_kind ~= bk then scen[#scen + 1] = { n = 'high evasion', d = 0, k = eva_kind }; end
    if def_kind ~= bk then scen[#scen + 1] = { n = 'high defense', d = 0, k = def_kind }; end
    for _, sc in ipairs(scen) do sc.ctx = (sc.d == 0 and sc.k == nil) and ctx or M.scenario_ctx(ctx, sc.d, sc.k); end
    -- candidate sets: the best set, your current set, each case's own best
    local sets = { { n = 'best set', a = best }, { n = 'what you wear', a = start } };
    for i = 2, #scen do
        local a = optimize(scen[i].ctx, cands, best, 15000);
        sets[#sets + 1] = { n = 'best if ' .. scen[i].n, a = a, for_scen = i };
    end
    -- score matrix (dps)
    for _, st in ipairs(sets) do
        st.v = {};
        local sum = nil;
        for i, sc in ipairs(scen) do
            sum = sum_assign(st.a, sc.ctx);
            st.v[i] = sc.ctx.eval(sum, sc.ctx).dps;
        end
    end
    for i, sc in ipairs(scen) do
        sc.top = -math.huge;
        for _, st in ipairs(sets) do if st.v[i] > sc.top then sc.top = st.v[i]; end end
    end
    local safe, safe_w = nil, -math.huge;
    for j, st in ipairs(sets) do
        st.rel, st.worst = {}, math.huge;
        for i, sc in ipairs(scen) do
            st.rel[i] = sc.top > 0 and st.v[i] / sc.top or 1;
            if st.rel[i] < st.worst then st.worst = st.rel[i]; end
        end
        if j ~= 2 and st.worst > safe_w + 1e-6 then safe, safe_w = j, st.worst; end
    end
    -- same gear as the best set? then the best set is the safe pick
    local function same(a, b)
        for _, slot in ipairs(SEARCH_SLOTS) do
            local x, y = a[slot], b[slot];
            if (x and x.key) ~= (y and y.key) then return false; end
        end
        return true;
    end
    if safe ~= 1 and same(sets[safe].a, best) then safe = 1; end
    local diff = {};
    if safe ~= 1 then
        for _, slot in ipairs(SEARCH_SLOTS) do
            local x, y = best[slot], sets[safe].a[slot];
            if (x and x.key) ~= (y and y.key) then diff[#diff + 1] = { slot = slot, from = x, to = y }; end
        end
    end
    for _, sc in ipairs(scen) do sc.ctx = nil; end
    for _, st in ipairs(sets) do st.a = (st == sets[safe]) and st.a or nil; end
    return { scen = scen, sets = sets, safe = safe, diff = diff, safe_assign = sets[safe].a };
end

-- Both sets together. The TP set's weaponskill lands at more TP than the
-- threshold (the last round overshoots it: ~1050 when you WS at 1000), and the WS
-- set is best at the TP it is really used at. So: a quick pass (WS set, then TP set),
-- read the average TP at weaponskill from the TP set's simulation, then the full
-- pass with the WS set worked out at that TP. The TP set always uses the WS set's
-- damage and TP return. Returns the result for `mode`.
-- Each Aftermath level (TP 1000 / 2000 / 3000 for its WS) scored with the set `assign`:
-- { plan, gain (x DPS vs no Aftermath), k (damage WS per cycle), uptime, dps }, best first.
function M.am_plans(ctx, assign)
    local out = {};
    if ctx.am == nil or dpam == nil or M.am_sets == nil then return out; end
    local keep = ctx.am_plan;
    for _, T in ipairs({ 1000, 2000, 3000 }) do
        local lv = M.am_sets.levels[T];
        if lv ~= nil then
            local st, dur, txt = dpam.effect(ctx.am.id, T);
            local plan = { tp = T, st = st, dur = dur, txt = txt, dmg = lv.dmg, ret = lv.ret, ws = ctx.am.ws, kind = ctx.am.kind,
                can_early = (ctx.am.kind == 'relic') or T < 2000 };
            ctx.am_plan = plan;
            local e = evaluate_tp(sum_assign(assign, ctx), ctx);
            out[#out + 1] = { plan = plan, gain = e.am.gain, k = e.am.k, uptime = e.am.uptime, dps = e.dps };
        end
    end
    ctx.am_plan = keep;
    table.sort(out, function(a, b) return a.gain > b.gain; end);
    return out;
end

-- The Aftermath weaponskill's own WS set, at 1000 / 2000 / 3000 TP (quick WS searches
-- with that weaponskill; your WS choice and the WS tab are left as they were).
M.states.am = M.states.am or new_state();
function M.calc_am_sets(c)
    M.am_sets = nil;
    if dpam == nil or M.params.aftermath == 'off' then return nil; end
    local env = H.gather();
    local e0 = env and env.equipped and env.equipped[0] or nil;
    local a = e0 and dpam.for_weapon(e0.id) or nil;
    if a == nil or dpws == nil or dpws.LIST[a.ws] == nil then return nil; end
    local P = M.params;
    local save = { ws_name = P.ws_name, ws_tp = P.ws_tp, ws_tp_at = P.ws_tp_at, ws_granted = P.ws_granted };
    local save_ws, save_quick = M.states.ws, M._quick;
    local sets = { weapon = e0.id, ws = a.ws, kind = a.kind, id = a.id, levels = {} };
    local ok, err = pcall(function()
        for _, T in ipairs({ 1000, 2000, 3000 }) do
            P.ws_name, P.ws_tp, P.ws_tp_at, P.ws_granted = a.ws, T, nil, true;
            M._quick = true;
            M.states.ws = new_state();
            local r = M.calculate(c, 'ws');
            if r ~= nil and r.ctx.ws_name == a.ws then
                sets.levels[T] = { dmg = r.best.ws_dmg, ret = r.best.tp_ret or 0, result = r, tp = T };
            end
        end
    end);
    P.ws_name, P.ws_tp, P.ws_tp_at, P.ws_granted = save.ws_name, save.ws_tp, save.ws_tp_at, save.ws_granted;
    M.states.ws, M._quick = save_ws, save_quick;
    if not ok then error(err, 0); end
    M.am_sets = sets;
    return sets;
end

function M.calculate_all(c, mode)
    mode = (mode == 'ws') and 'ws' or 'tp';
    local P = M.params;
    if P.joint == false then P.ws_tp_at = nil; return M.calculate(c, mode); end
    P.ws_tp_at = nil;
    M._quick = true;
    local okq, errq = pcall(function()
        M.stage(0, 0.08, 'Quick WS set');
        M.calculate(c, 'ws');
        M.stage(0.08, 0.2, 'Quick TP set (to find the TP you weaponskill at)');
        local rt = M.calculate(c, 'tp');
        if rt ~= nil then
            local at = rt.sim and rt.sim.best and rt.sim.best.avg_ws_tp or nil;
            if at == nil or at <= 0 then at = (P.ws_tp or 1000) + (rt.best.tp_round or 0) * 0.5; end
            at = math.min(3000, math.floor(at / 10 + 0.5) * 10);
            if at - (P.ws_tp or 1000) >= 20 then P.ws_tp_at = at; end
        end
    end);
    M._quick = false;
    if not okq then error(errq, 0); end
    M.stage(0.2, 0.45, 'Best WS set');
    M.calculate(c, 'ws');
    M.stage(0.45, 0.55, 'Aftermath WS sets');
    local oka_, erra = pcall(M.calc_am_sets, c);
    if not oka_ then
        M.am_sets = nil; M.am_error = tostring(erra);
        if tostring(erra):find('Cancelled') then error(erra, 0); end
    else M.am_error = nil; end
    M.stage(0.55, 1, 'Best TP set');
    M.calculate(c, 'tp');
    M.joint_info = { ws_tp = P.ws_tp or 1000, ws_tp_at = P.ws_tp_at, t = os.time() };
    return M.states[mode].result;
end

-- Calibrate the named monster from your melee swings on it (dpenemy.record_swing),
-- with the numbers Calculate found for the gear you are wearing (TP result).
-- Returns cal (also kept in M.enemy_cal[name]) or nil, reason.
function M.calibrate_enemy(name)
    if dpenemy == nil then return nil, 'dpenemy.lua is missing'; end
    name = name or dpenemy.last_fight;
    if name == nil or dpenemy.fights[name] == nil then return nil, 'no melee swings recorded yet: fight something first'; end
    local r = M.states.tp.result;
    if r == nil or r.current == nil then return nil, 'press Calculate (TP set) first'; end
    local ctx, cur = r.ctx, r.current;
    local fstr_of = function(vit) return fstr_ctx(ctx, cur.str, vit); end
    local vit = ctx.vit or 0;
    local meta = {
        acc = cur.acc, lvl_acc = ctx.lvl_acc or 0,
        dmg_of_def = function(def)
            local ratio = clamp((cur.atk or 0) / math.max(1, def), 0.1, 10);
            local d = math.max(0, main_dmg(ctx) + fstr_of(vit));
            return d * pdif_mean(ratio, ctx.skill or 0, false, 0, ctx.ldf);
        end,
    };
    local cal = dpenemy.calibrate(name, meta);
    if cal == nil then return nil, 'not enough data'; end
    local fm = dpenemy.fight_meta[name];
    if fm and fm.key and H and H.gear_key then
        local okk, now = pcall(H.gear_key);
        if okk and now and now ~= fm.key then cal.warn = 'your gear / job changed since that fight: the numbers assume what you wear now'; end
    end
    cal.lv = (ctx.enemy and ctx.enemy.lv) or nil;
    cal.t = os.time();
    M.enemy_cal[name] = cal;
    M.params.enemy_name = name;
    return cal;
end

function M.simulate(r)
    if dpsim == nil or r == nil then return nil; end
    local ctx = r.ctx;
    local ok, out = pcall(function()
        local t0 = os.clock();
        local res = { mode = r.mode };
        if r.mode == 'ws' then
            local n = M.params.sim_ws;
            res.cur = dpsim.run_ws(r.current.sim, ctx.ws_tp_at or ctx.ws_tp, n, 7, dpws);
            res.best = dpsim.run_ws(r.best.sim, ctx.ws_tp_at or ctx.ws_tp, n, 7, dpws);
            res.n = n;
        else
            local n = M.params.sim_minutes;
            -- each set does its WS with the WS numbers the static model used for it
            res.cur = dpsim.run_tp(r.current.sim, ctx.cur_ws_sim, n, 7, dpws);
            res.best = dpsim.run_tp(r.best.sim, ctx.ws_sim, n, 7, dpws);
            res.n = n;
        end
        res.win = dpsim.win_rate(res.cur.samples, res.best.samples);
        res.cur.samples, res.best.samples = nil, nil;
        res.ms = (os.clock() - t0) * 1000;
        return res;
    end);
    if ok then return out; end
    return { error = tostring(out) };
end

-- Change how long the Best tab's simulation runs (kind 'tp': minutes, 'ws':
-- weaponskills), save it, and re-run the simulation on the results shown now.
function M.set_sim_length(kind, n)
    local lim = M.SIM_LIMITS[kind];
    n = math.floor(tonumber(n) or 0);
    if lim == nil or n <= 0 then return false; end
    n = clamp(n, lim[1], lim[2]);
    if kind == 'ws' then M.params.sim_ws = n; else M.params.sim_minutes = n; end
    M.save_food_prefs();
    local S = M.states[kind];
    local r = S and S.result;
    if r == nil or dpsim == nil then return true; end
    return M.start_job('Simulating', function() r.sim = M.simulate(r); end) or true;
end

---------------------------------------------------------------------------- TP build sweep
-- Time and landed swings to 1000 TP as one stat moves, the rest of the set held.
-- Swings only change at set values of a stat (tiers): the sweep finds them.
--   r = a TP result (M.states.tp.result); which = 'current' | 'best';
--   stat = 'stp' | 'haste' | 'magic' | 'dw'; from_ws = start from the TP the WS gives back.
-- Returns { x0, lo, hi, step, cap, pts = { { x, time, swings, rounds, tp_hit, seconds } }, tiers, now }.
M.SWEEP = {
    stp   = { label = 'Store TP',          lo = 0, hi = 100, step = 1 },
    haste = { label = 'Gear haste %',      lo = 0, hi = 30,  step = 1,    cap = 25 },
    magic = { label = 'Buff (magic) haste %', lo = 0, hi = 50, step = 0.25, cap = 43.75 },
    dw    = { label = 'Dual Wield',        lo = 0, hi = 80,  step = 1 },
};
function M.tp_sweep(r, which, stat, from_ws)
    if r == nil or r.ctx == nil or r.mode ~= 'tp' then return nil, 'Calculate the Best TP set first.'; end
    local S = M.SWEEP[stat];
    if S == nil then return nil, 'unknown stat'; end
    local ctx = r.ctx;
    if stat == 'dw' and not ctx.dual then return nil, 'You are not dual wielding: Dual Wield does nothing here.'; end
    local assign = r.assign;
    if which == 'current' then
        assign = {};
        for _, ch in ipairs(r.changes or {}) do assign[ch.slot] = ch.from; end
    end
    local base = sum_assign(assign, ctx);
    local bf = ctx.buff or {};
    local x = setmetatable({}, { __index = ctx });
    local g = {};
    for k, v in pairs(base) do g[k] = v; end
    local x0;
    if stat == 'stp' then x0 = (ctx.bare.store_tp or 0) + (base.store_tp or 0) + (bf.store_tp or 0);
    elseif stat == 'haste' then x0 = (base.haste or 0) + (bf.haste or 0);
    elseif stat == 'magic' then x0 = ctx.magic_haste or 0;
    else x0 = (ctx.trait_dw or 0) + (base.dual_wield or 0) + (bf.dual_wield or 0); end
    local function at(xv)
        if stat == 'stp' then g.store_tp = (base.store_tp or 0) + (xv - x0);
        elseif stat == 'haste' then g.haste = (base.haste or 0) + (xv - x0);
        elseif stat == 'magic' then x.magic_haste = xv;
        else g.dual_wield = (base.dual_wield or 0) + (xv - x0); end
        local e = evaluate(g, x);
        local need = from_ws and math.max(0, 1000 - (e.ws_return or 0)) or 1000;
        local rounds = need / math.max(1, e.tp_round);
        return { x = xv, time = rounds * e.seconds, rounds = rounds, tp_hit = e.tp_hit, seconds = e.seconds,
            swings = math.ceil(need / math.max(1, e.tp_hit) - 1e-9), required_dw = e.required_dw };
    end
    local hi = math.max(S.hi, math.ceil(x0 / 10) * 10 + 10);
    local pts = {};
    local xv = S.lo;
    while xv <= hi + 1e-9 do pts[#pts + 1] = at(xv); xv = xv + S.step; end
    local now = at(x0);
    -- tiers: runs of the same swing count
    local tiers = {};
    for _, p in ipairs(pts) do
        local t = tiers[#tiers];
        if t == nil or t.swings ~= p.swings then tiers[#tiers + 1] = { swings = p.swings, from = p.x, to = p.x };
        else t.to = p.x; end
    end
    -- where time stops improving (a cap): the first point within 0.1% of the fastest
    local tmin = math.huge;
    for _, p in ipairs(pts) do if p.time < tmin then tmin = p.time; end end
    local fastest = nil;
    for _, p in ipairs(pts) do if p.time <= tmin * 1.001 then fastest = p.x; break; end end
    return { stat = stat, label = S.label, x0 = x0, lo = S.lo, hi = hi, step = S.step, cap = S.cap,
        required_dw = stat == 'dw' and now.required_dw or nil, pts = pts, tiers = tiers, now = now, fastest = fastest };
end

---------------------------------------------------------------------------- best sets for a configuration
-- The Best tabs' search (WS set, then the TP set that uses it), run under one Simulate
-- configuration's conditions: its buffs, food, weaponskill + TP and enemy. The Best
-- tabs' own results and settings are left as they were. full = also the best-in-slot
-- search over all gear (slower); else your gear only.
--   cfg = { buffs, food ('cur' | 'none' | id), ws, ws_tp, lv, kind }
-- Returns { tp_mine, ws_mine, tp_all, ws_all (sets as M.result_set), tp_dps, ws_dmg, ws_name }.
function M.calc_config_sets(c, cfg, full)
    local P = M.params;
    local names = { 'plan_buffs', 'buffs', 'enemy_lv', 'enemy_kind', 'ws_name', 'ws_tp', 'ws_tp_at', 'food', 'aftermath' };
    local keep = {};
    for _, k in ipairs(names) do keep[k] = P[k]; end
    local save_tp, save_ws, save_quick, save_am = M.states.tp, M.states.ws, M._quick, M.am_sets;
    local ok, out = pcall(function()
        if cfg.buffs ~= nil then P.plan_buffs, P.buffs = true, cfg.buffs; end
        P.enemy_lv = cfg.lv;
        if cfg.kind ~= nil then P.enemy_kind = cfg.kind; end
        P.ws_name, P.ws_tp, P.ws_tp_at = cfg.ws, cfg.ws_tp or 1000, nil;
        P.food = (cfg.food == 'none') and 'none' or ((type(cfg.food) == 'number') and cfg.food or 'current');
        P.aftermath = 'off';
        M.am_sets = nil;
        M._quick = not full;
        M.states.tp, M.states.ws = new_state(), new_state();
        local rw = M.calculate(c, 'ws');
        if rw == nil then error('WS set: ' .. tostring(M.states.ws.error)); end
        local rt = M.calculate(c, 'tp');
        if rt == nil then error('TP set: ' .. tostring(M.states.tp.error)); end
        return {
            tp_mine = M.result_set('tp', 'mine'), ws_mine = M.result_set('ws', 'mine'),
            tp_all = full and M.result_set('tp', 'all') or nil, ws_all = full and M.result_set('ws', 'all') or nil,
            tp_dps = rt.best.dps, ws_dmg = rw.best.ws_dmg, ws_name = rt.ctx.ws_name,
        };
    end);
    for _, k in ipairs(names) do P[k] = keep[k]; end
    M.states.tp, M.states.ws, M._quick, M.am_sets = save_tp, save_ws, save_quick, save_am;
    if ok then return out; end
    return nil, tostring(out);
end

---------------------------------------------------------------------------- configurations
-- One configuration (the Simulate tab): its own buffs, food, weaponskill, TP set, WS
-- set and enemy level, simulated on its own. Nothing here touches the Best tabs.
--   cfg = { buffs = { key = true } or nil (= what is on you now), food = 'cur' | 'none' | id,
--           ws = name or nil (auto), ws_tp = 1000.., lv = enemy level or nil (yours),
--           kind = enemy kind ('normal' | 'def' | 'eva' | 'both') or nil (the Best tabs' choice),
--           tp_set / ws_set = { [slot] = { id, name, st, w } } (no main hand = the weapons you hold),
--           minutes, seed }
-- Returns { tp = evaluate(...), ws = evaluate_ws(...), sim = dpsim.run_tp(...), ws_name, note }.
local function cfg_assign(set)
    local assign = {};
    for _, sl in ipairs(SEARCH_SLOTS) do
        local e = set and set[sl] or nil;
        if e ~= nil and e.st ~= nil then assign[sl] = { st = e.st, id = e.id, key = -3000 - sl }; end
    end
    return assign;
end
-- the context for a set's weapons (yours when the set has no main hand)
local function cfg_weapons(x, env, set, assign)
    local m, sb = set and set[0] or nil, set and set[1] or nil;
    if m == nil then return x, nil; end
    local e0, e1 = env.equipped[0], env.equipped[1];
    if (m.id == (e0 and e0.id)) and ((sb and sb.id) == (e1 and e1.id)) then return x, nil; end
    local mw = m.w;
    if mw == nil then return nil, 'no weapon data for ' .. tostring(m.name); end
    local sw = sb and sb.w or nil;
    if mw.two_handed or mw.h2h then sw = nil; end
    return M.weapon_ctx(x, env, assign, mw, sw, m.st, sb and sb.st or nil), (m.name or '?');
end

function M.sim_config(c, cfg)
    local P = M.params;
    local keep = { plan_buffs = P.plan_buffs, buffs = P.buffs, enemy_lv = P.enemy_lv, ws_name = P.ws_name,
        ws_tp = P.ws_tp, ws_tp_at = P.ws_tp_at, enemy_kind = P.enemy_kind };
    local ok, out = pcall(function()
        if cfg.buffs ~= nil then P.plan_buffs, P.buffs = true, cfg.buffs; end
        P.enemy_lv = cfg.lv;
        if cfg.kind ~= nil then P.enemy_kind = cfg.kind; end
        P.ws_name = cfg.ws;
        P.ws_tp = cfg.ws_tp or 1000;
        P.ws_tp_at = nil;
        local env = H.gather();
        if env == nil or env.main == nil then error('Equip a main-hand weapon first.'); end
        M.apply_latents(env, 'tp');
        local ctx = M.build_context(env, c);
        -- food
        if cfg.food == 'none' then
            M.set_food(ctx, nil, nil);
        elseif type(cfg.food) == 'number' and dpfood ~= nil then
            local st = dpfood.stats(cfg.food, ctx.race);
            if st == nil then error('Unknown food.'); end
            M.set_food(ctx, cfg.food, st);
        end
        -- the WS set: damage of the weaponskill and the TP it gives back
        local wa = cfg_assign(cfg.ws_set);
        local x = clone(ctx);
        x.mode = 'ws';
        local x2, wnote = cfg_weapons(x, env, cfg.ws_set, wa);
        if x2 == nil then error('WS set: ' .. wnote); end
        x = x2;
        x.eval = evaluate_ws;
        if x.ws == nil then error(('No weaponskill: %s is not one your WS set\'s weapon can use.'):format(tostring(cfg.ws or 'auto'))); end
        local wsum = sum_assign(wa, x);
        local ews = evaluate_ws(wsum, x);
        if x.ja_groups then M.attach_ja(ews, wsum, x, evaluate_ws); end
        -- the TP set, doing that weaponskill in the WS set
        local ta = cfg_assign(cfg.tp_set);
        local y = clone(ctx);
        y.mode = 'tp';
        local y2, tnote = cfg_weapons(y, env, cfg.tp_set, ta);
        if y2 == nil then error('TP set: ' .. tnote); end
        y = y2;
        y.eval = evaluate;
        y.am_plan = nil;
        y.ws_fixed, y.ws_fixed_from, y.ws_sim = ews.ws_dmg, 'WS set', ews.sim;
        local tsum = sum_assign(ta, y);
        local etp = evaluate(tsum, y);
        if y.ja_groups then M.attach_ja(etp, tsum, y, evaluate); end
        local sim = nil;
        if dpsim ~= nil then
            sim = dpsim.run_tp(etp.sim, ews.sim, cfg.minutes or P.sim_minutes or M.SIM_DEFAULT.tp, cfg.seed or 7, dpws);
        end
        local note = nil;
        if cfg.ws ~= nil and x.ws_name ~= cfg.ws then
            note = ('%s is not available for this weapon / job: used %s.'):format(cfg.ws, tostring(x.ws_name));
        end
        local tw = cfg.tp_set and cfg.tp_set[0] or nil;
        local ww = cfg.ws_set and cfg.ws_set[0] or nil;
        if (tw and tw.id) ~= (ww and ww.id) and (tw or ww) then
            note = ((note and (note .. ' ')) or '') .. 'The TP and WS sets hold different weapons: changing weapons in game resets your TP.';
        end
        return { tp = etp, ws = ews, sim = sim, ws_name = x.ws_name, ws_tp = x.ws_tp, food_id = ctx.food_id,
            enemy_lv = P.enemy_lv or env.level, eva = y.eva, def = y.def, note = note };
    end);
    P.plan_buffs, P.buffs, P.enemy_lv, P.ws_name, P.ws_tp, P.ws_tp_at =
        keep.plan_buffs, keep.buffs, keep.enemy_lv, keep.ws_name, keep.ws_tp, keep.ws_tp_at;
    P.enemy_kind = keep.enemy_kind;
    if ok then return out; end
    return nil, tostring(out);
end

-- Several configurations, simulated with the same random numbers (a fair race);
-- each result also says how often it beat configuration 1 minute by minute.
function M.sim_configs(c, cfgs)
    local res = {};
    local first = nil;
    for i, cfg in ipairs(cfgs) do
        M.yield((i - 1) / math.max(1, #cfgs));
        local r, err = M.sim_config(c, cfg);
        res[i] = r or { error = err };
        if r and r.sim then
            if first == nil then first = r.sim.samples;
            else r.win_vs_first = dpsim.win_rate(first, r.sim.samples); end
        end
    end
    for _, r in ipairs(res) do if r.sim then r.sim.samples = nil; end end
    return res;
end

-- Advice only: this module never equips anything. You change gear yourself.

function M.setup(helpers) H = helpers; end

return M;
