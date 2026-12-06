-- Buffs for the Best calculations: spells, songs, Corsair rolls and job abilities
-- (yours or your party's). Values are typical level-75 numbers (LandSandBoat /
-- CatsEyeXI rules where known); each has one main value you can change on the
-- Equipment tab, since songs and rolls vary with the bard / corsair.
--
-- How it is used: your live numbers (checkparam ACC / ATK, Store TP) already include
-- the buffs on you now. The calculation takes those out again (by these values) and
-- puts the chosen set back in: the planned list when "Plan buffs" is on, else what
-- is on you now. Buffs the live numbers never showed (Double Attack, crit, attack %)
-- are counted either way.
local M = {};

-- k key, n name, g group, s status (buff) id, v = the stat the editable value sets,
-- other fields = stats: acc atk attp str dex da ta crit store_tp, mh (magic haste %),
-- ja (job ability haste %), two (ja haste only with a two-handed weapon), note.
M.LIST = {
    -- spells
    { k = 'haste',     n = 'Haste',                g = 'Spells', s = 33,  v = 'mh',  mh = 15,  note = 'Magic haste 150/1024' },
    { k = 'embrava',   n = 'Embrava',              g = 'Spells', s = 228, v = 'mh',  mh = 25,  note = 'SCH: magic haste (varies with skill)' },
    -- songs
    { k = 'vmarch',    n = 'Victory March',        g = 'Songs',  s = 214, v = 'mh',  mh = 9.4, note = 'Magic haste; more with instrument / skill' },
    { k = 'amarch',    n = 'Advancing March',      g = 'Songs',  s = 214, v = 'mh',  mh = 6.3, note = 'Magic haste; more with instrument / skill' },
    { k = 'minuet4',   n = 'Valor Minuet IV',      g = 'Songs',  s = 198, v = 'atk', atk = 48, note = 'Attack; varies with singing skill / instrument' },
    { k = 'minuet3',   n = 'Valor Minuet III',     g = 'Songs',  s = 198, v = 'atk', atk = 32, note = 'Attack; varies with singing skill / instrument' },
    { k = 'bmadrigal', n = 'Blade Madrigal',       g = 'Songs',  s = 199, v = 'acc', acc = 30, note = 'Accuracy; varies with skill / instrument' },
    { k = 'smadrigal', n = 'Sword Madrigal',       g = 'Songs',  s = 199, v = 'acc', acc = 20, note = 'Accuracy; varies with skill / instrument' },
    { k = 'hetude',    n = 'Herculean Etude',      g = 'Songs',  s = 215, v = 'str', str = 12, note = 'STR' },
    { k = 'uetude',    n = 'Uncanny Etude',        g = 'Songs',  s = 215, v = 'dex', dex = 12, note = 'DEX' },
    -- Corsair rolls (lucky number)
    { k = 'chaos',     n = 'Chaos Roll',           g = 'Rolls',  s = 317, v = 'attp', attp = 25, note = 'Attack % (lucky 4 = 25%, 11 = 31%)' },
    { k = 'fighters',  n = "Fighter's Roll",       g = 'Rolls',  s = 310, v = 'da',  da = 12,  note = 'Double Attack % (lucky 5)' },
    { k = 'rogues',    n = "Rogue's Roll",         g = 'Rolls',  s = 315, v = 'crit', crit = 10, note = 'Critical hit rate % (lucky 5)' },
    { k = 'hunters',   n = "Hunter's Roll",        g = 'Rolls',  s = 320, v = 'acc', acc = 40, note = 'Accuracy (lucky 4)' },
    { k = 'samurai',   n = 'Samurai Roll',         g = 'Rolls',  s = 321, v = 'store_tp', store_tp = 32, note = 'Store TP (lucky 2)' },
    -- job abilities
    { k = 'berserk',   n = 'Berserk',              g = 'Job abilities', s = 56,  v = 'attp', attp = 25, note = 'WAR: Attack +25% (DEF -25%)' },
    { k = 'aggressor', n = 'Aggressor',            g = 'Job abilities', s = 58,  v = 'acc', acc = 25, note = 'WAR: Accuracy +25 (Evasion -25)' },
    { k = 'warcry',    n = 'Warcry',               g = 'Job abilities', s = 68,  v = 'attp', attp = 12.5, note = 'WAR: party Attack +% (approx.)' },
    { k = 'lastresort', n = 'Last Resort',         g = 'Job abilities', s = 64,  v = 'attp', attp = 25, note = 'DRK: Attack +25% (DEF -25%)' },
    { k = 'hasso',     n = 'Hasso',                g = 'Job abilities', s = 353, v = 'acc', acc = 10, ja = 10, two = true, note = 'SAM: Accuracy +10, 10% haste with a two-handed weapon' },
    { k = 'focus',     n = 'Focus',                g = 'Job abilities', s = 59,  v = 'acc', acc = 20, note = 'MNK: Accuracy' },
    { k = 'boost',     n = 'Boost',                g = 'Job abilities', s = 45,  v = 'attp', attp = 12.5, note = 'MNK: Attack +12.5% per use' },
    { k = 'ssurge',    n = 'Spirit Surge',         g = 'Job abilities', s = 126, v = 'ja',  ja = 25,  note = 'DRG: job ability haste' },
    -- Dancer
    { k = 'hsamba',    n = 'Haste Samba',          g = 'Dancer', s = 370, v = 'ja',  ja = 5,   note = 'Job ability haste for the party' },
    { k = 'saber',     n = 'Saber Dance',          g = 'Dancer', s = 410, v = 'da',  da = 25,  note = 'Double Attack % (wears down over time)' },
    { k = 'bflourish', n = 'Building Flourish (3 moves)', g = 'Dancer', s = 375, v = 'attp', attp = 25, acc = 40, crit = 10, ws = true,
      note = 'Next weaponskill only: Accuracy +40, Attack +25%, crit +10%' },
    { k = 'quickstep', n = 'Quickstep (5 steps)',  g = 'Dancer', enemy = true, v = 'evadown', evadown = 25, note = 'On the enemy: Evasion down (about 5 per step)' },
    { k = 'boxstep',   n = 'Box Step (5 steps)',   g = 'Dancer', enemy = true, v = 'defdown', defdown = 10, note = 'On the enemy: Defense down % (about 2% per step)' },
    -- Geomancer (Indi- on you, Geo- from the luopan: same effect)
    { k = 'gfury',     n = 'Indi-/Geo-Fury',       g = 'Geomancy', s = 549, v = 'attp', attp = 25, note = 'Attack %; grows with geomancy skill / gear' },
    { k = 'gprecision', n = 'Indi-/Geo-Precision', g = 'Geomancy', s = 553, v = 'acc', acc = 35,  note = 'Accuracy; grows with geomancy skill / gear' },
    { k = 'gstr',      n = 'Indi-/Geo-STR',        g = 'Geomancy', s = 542, v = 'str', str = 12,  note = 'STR' },
    { k = 'gdex',      n = 'Indi-/Geo-DEX',        g = 'Geomancy', s = 543, v = 'dex', dex = 12,  note = 'DEX' },
    { k = 'ghaste',    n = 'Indi-/Geo-Haste',      g = 'Geomancy', s = 580, v = 'mh',  mh = 29.9, note = 'Magic haste' },
    { k = 'gfrailty',  n = 'Indi-/Geo-Frailty',    g = 'Geomancy', enemy = true, v = 'defdown', defdown = 15, note = 'On the enemy: Defense down %' },
    { k = 'gtorpor',   n = 'Indi-/Geo-Torpor',     g = 'Geomancy', enemy = true, v = 'evadown', evadown = 25, note = 'On the enemy: Evasion down' },
};
M.GROUPS = { 'Spells', 'Songs', 'Rolls', 'Job abilities', 'Dancer', 'Geomancy' };
M.BY_KEY = {};
for _, e in ipairs(M.LIST) do M.BY_KEY[e.k] = e; end

local FLAT = { 'acc', 'atk', 'str', 'dex', 'store_tp' };
local EXTRA = { 'attp', 'da', 'ta', 'crit' };
local ENEMY = { 'evadown', 'defdown' };

-- the main value of an entry (your number if you changed it)
function M.value(e, vals)
    local v = vals and tonumber(vals[e.k]) or nil;
    if v == nil then v = e[e.v] or 0; end
    return v;
end

-- what an entry adds: { stat = value } (the edited value replaces its main stat)
function M.effect(e, vals)
    local t = {};
    for _, k in ipairs(FLAT) do if e[k] then t[k] = e[k]; end end
    for _, k in ipairs(EXTRA) do if e[k] then t[k] = e[k]; end end
    for _, k in ipairs(ENEMY) do if e[k] then t[k] = e[k]; end end
    if e.mh then t.mh = e.mh; end
    if e.ja then t.ja = e.ja; end
    t[e.v] = M.value(e, vals);
    return t;
end

-- Catalog entries on you now, from status counts { [id] = n }. When a status can be
-- several entries (two Minuets, March), the stronger ones are assumed first.
function M.active(counts)
    local out = {};
    local by_status = {};
    for _, e in ipairs(M.LIST) do
        if e.s then
            by_status[e.s] = by_status[e.s] or {};
            table.insert(by_status[e.s], e);
        end
    end
    for s, list in pairs(by_status) do
        local n = counts and counts[s] or 0;
        if n > 0 then
            table.sort(list, function(a, b) return (a[a.v] or 0) > (b[b.v] or 0); end);
            for i = 1, math.min(n, #list) do out[list[i].k] = true; end
        end
    end
    return out;
end

-- The numbers the calculation needs.
--   params: plan_buffs (bool), buffs ({ key = true }), buff_vals ({ key = n })
--   counts: status counts on you now; two_handed: main weapon is two-handed.
-- Returns {
--   live_flat = { acc, atk, str, dex, store_tp } and live_attp: what the active
--     buffs already put into your live numbers (to take back out),
--   add = { acc, atk, attp, str, dex, da, ta, crit, store_tp }: what the chosen set adds,
--   mh, ja: haste from the chosen set (plan only), plan = bool,
--   active = { key = true }, chosen = { key = true } }
function M.compute(params, counts, two_handed)
    params = params or {};
    local vals = params.buff_vals or {};
    local active = M.active(counts);
    local plan = params.plan_buffs == true;
    local chosen = plan and (params.buffs or {}) or active;
    local r = { live_flat = {}, live_attp = 0, add = {}, add_ws = {}, evadown = 0, defdown = 0, mh = 0, ja = 0,
        plan = plan, active = active, chosen = chosen };
    for _, k in ipairs(FLAT) do r.live_flat[k] = 0; r.add[k] = 0; r.add_ws[k] = 0; end
    for _, k in ipairs(EXTRA) do r.add[k] = 0; r.add_ws[k] = 0; end
    for k in pairs(active) do
        local e = M.BY_KEY[k];
        local ef = M.effect(e, vals);
        for _, s in ipairs(FLAT) do r.live_flat[s] = r.live_flat[s] + (ef[s] or 0); end
        r.live_attp = r.live_attp + (ef.attp or 0);
    end
    -- what the calculation counts: the chosen set (on you), plus enemy debuffs you
    -- ticked (those can't be seen on you, so they count whether planning or not)
    local use = {};
    for k, on in pairs(chosen) do if on then use[k] = true; end end
    for k, on in pairs(params.buffs or {}) do
        local e = M.BY_KEY[k];
        if on and e and e.enemy then use[k] = true; end
    end
    for k in pairs(use) do
        local e = M.BY_KEY[k];
        if e then
            local ef = M.effect(e, vals);
            -- weaponskill-only buffs (Building Flourish) go into add_ws alone
            for _, s in ipairs(FLAT) do
                if not e.ws then r.add[s] = r.add[s] + (ef[s] or 0); end
                r.add_ws[s] = r.add_ws[s] + (ef[s] or 0);
            end
            for _, s in ipairs(EXTRA) do
                if not e.ws then r.add[s] = r.add[s] + (ef[s] or 0); end
                r.add_ws[s] = r.add_ws[s] + (ef[s] or 0);
            end
            r.evadown = r.evadown + (ef.evadown or 0);
            r.defdown = r.defdown + (ef.defdown or 0);
            r.mh = r.mh + (ef.mh or 0);
            if ef.ja and (not e.two or two_handed) then r.ja = r.ja + ef.ja; end
        end
    end
    r.defdown = math.min(r.defdown, 90);
    r.mh = math.min(r.mh, 43.75);
    r.ja = math.min(r.ja, 25);
    return r;
end

-- Presets: typical buff sets so you don't have to tick them one by one. They tick
-- boxes, nothing more: every value stays editable and you can untick anything.
-- Your own job abilities that are up most of the time come along (WAR Berserk,
-- DRK Last Resort, SAM Hasso; also as a support job at the level that has them).
M.PRESETS = {
    { k = 'solo',     n = 'Solo',          d = 'No party buffs: just your own job abilities.', buffs = {} },
    { k = 'small',    n = 'Small party',   d = 'Haste and one bard (Victory March + Valor Minuet IV).',
      buffs = { 'haste', 'vmarch', 'minuet4' } },
    { k = 'full',     n = 'Full party',    d = 'Haste, a bard (Victory March + Valor Minuet IV) and a corsair (Chaos + Samurai).',
      buffs = { 'haste', 'vmarch', 'minuet4', 'chaos', 'samurai' } },
    { k = 'alliance', n = 'Alliance / endgame', d = 'Haste, two marches + two minuets, Chaos + Fighter\'s Roll, Indi-Fury, Geo-Frailty, Box Step.',
      buffs = { 'haste', 'vmarch', 'amarch', 'minuet4', 'minuet3', 'chaos', 'fighters', 'gfury', 'gfrailty', 'boxstep' } },
    { k = 'party',    n = 'From my party', d = 'What the jobs in your party now usually give a melee (WHM / RDM Haste, BRD songs, COR rolls, GEO, DNC, SCH, WAR).' },
};
M.PRESET_BY_KEY = {};
for _, p in ipairs(M.PRESETS) do M.PRESET_BY_KEY[p.k] = p; end

-- your own job abilities: job id -> { { key, level it comes at } }
M.SELF_JA = { [1] = { { 'berserk', 15 } }, [8] = { { 'lastresort', 15 } }, [12] = { { 'hasso', 25 } } };
-- what a party member of a job usually gives a melee
M.PARTY_JOB = {
    [3] = { 'haste' }, [5] = { 'haste' }, [10] = { 'vmarch', 'minuet4' }, [17] = { 'chaos', 'samurai' },
    [21] = { 'gfury', 'gfrailty' }, [19] = { 'hsamba' }, [1] = { 'warcry' }, [20] = { 'embrava' },
};

-- the ticked set for a preset. me = { mj, ml, sj, sl }, party_jobs = { [job id] = true } (others)
function M.preset_buffs(key, me, party_jobs)
    local p = M.PRESET_BY_KEY[key];
    local set = {};
    if p == nil then return set; end
    for _, k in ipairs(p.buffs or {}) do set[k] = true; end
    if key == 'party' then
        for j in pairs(party_jobs or {}) do
            for _, k in ipairs(M.PARTY_JOB[j] or {}) do set[k] = true; end
        end
    end
    me = me or {};
    for _, pair in ipairs({ { me.mj, me.ml }, { me.sj, me.sl } }) do
        for _, ja in ipairs(M.SELF_JA[pair[1] or 0] or {}) do
            if (pair[2] or 0) >= ja[2] then set[ja[1]] = true; end
        end
    end
    -- a Haste from your party replaces nothing of yours; Embrava and Haste stack (capped later)
    return set;
end

-- one-line summary of a set of keys
function M.names(set)
    local t = {};
    for _, e in ipairs(M.LIST) do if set and set[e.k] then t[#t + 1] = e.n; end end
    return t;
end

-- enemy debuffs you ticked (they count whether planning or not)
function M.enemy_names(params)
    local t = {};
    for _, e in ipairs(M.LIST) do if e.enemy and params and params.buffs and params.buffs[e.k] then t[#t + 1] = e.n; end end
    return t;
end

-- saved choices (per character): "plan 1", "buff key", "val key n"
function M.save(path, params)
    local f = io.open(path, 'w');
    if f == nil then return; end
    f:write(('plan %d\n'):format(params.plan_buffs and 1 or 0));
    if params.buff_preset then f:write(('preset %s\n'):format(params.buff_preset)); end
    for k, on in pairs(params.buffs or {}) do if on then f:write(('buff %s\n'):format(k)); end end
    for k, v in pairs(params.buff_vals or {}) do f:write(('val %s %s\n'):format(k, tostring(v))); end
    f:close();
end

function M.load(path, params)
    params.buffs, params.buff_vals = params.buffs or {}, params.buff_vals or {};
    local f = io.open(path, 'r');
    if f == nil then return; end
    for line in f:lines() do
        local a, b, c = line:match('^(%S+)%s+(%S+)%s*(%S*)');
        if a == 'plan' then params.plan_buffs = (b == '1');
        elseif a == 'preset' and M.PRESET_BY_KEY[b] then params.buff_preset = b;
        elseif a == 'buff' and M.BY_KEY[b] then params.buffs[b] = true;
        elseif a == 'val' and M.BY_KEY[b] and tonumber(c) then params.buff_vals[b] = tonumber(c); end
    end
    f:close();
end

return M;
