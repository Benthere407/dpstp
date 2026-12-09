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
-- other fields = stats: acc atk attp str dex da ta qa crit store_tp, mh (magic haste %),
-- ja (job ability haste %), addhit (added damage on every landed melee hit), addround
-- (added damage on the first hit of a round), regain (TP every 3 s), two (ja haste only
-- with a two-handed weapon), note.
--   j + sub: a job ability of job j; sub = its stats when it comes from your support job
--     (your main job is not j). x: only the strongest of the same x counts (one Haste
--     effect, one En-spell, one Dia...). dur / recast (s): used on cooldown (M.uptime).
--   enemy: a debuff on the enemy (counts whether planning or not).
-- Numbers: LandSandBoat (LSB) formulas at level 75 unless marked CatsEyeXI (bg-wiki's
-- CatsEyeXI Systems/Jobs page). Songs / Geomancy at 450 combined skill (with an instrument).
M.LIST = {
    -- White / Red / Dark / Black magic
    { k = 'haste',     n = 'Haste',                g = 'Spells', s = 33,  v = 'mh',  mh = 14.65, x = 'haste', note = 'WHM / RDM: magic haste 14.65% (LSB)' },
    { k = 'embrava',   n = 'Embrava',              g = 'Spells', s = 228, v = 'mh',  mh = 11,  note = 'SCH (Tabula Rasa): magic haste = enhancing skill / 20 + 1 (LSB)' },
    { k = 'enspell',   n = 'En-spell (Enfire etc.)', g = 'Spells', s = 94, v = 'addhit', addhit = 17, x = 'enspell',
      note = 'RDM: added damage on every hit, about 17 at 75 (LSB: enhancing skill / 20 + 5). Not on weaponskills' },
    { k = 'enspell2',  n = 'En-spell II',          g = 'Spells', s = 277, v = 'addround', addround = 31, x = 'enspell',
      note = 'RDM: added damage on the first hit of each round, 17 growing to 34 (LSB)' },
    { k = 'enlight',   n = 'Enlight',              g = 'Spells', s = 274, v = 'addhit', addhit = 24, x = 'enspell',
      note = 'WHM (CatsEyeXI, 75): light damage per hit, starts at divine skill / 8 + 12 (46) and drops 1 per hit; about 24 on average' },
    { k = 'firestorm', n = 'Firestorm',            g = 'Spells', s = 178, v = 'str', str = 2, note = 'SCH: STR +2 (LSB)' },
    { k = 'thunderstorm', n = 'Thunderstorm',      g = 'Spells', s = 182, v = 'dex', dex = 2, note = 'SCH: DEX +2 (LSB)' },
    { k = 'absorbstr', n = 'Absorb-STR',           g = 'Spells', s = 80,  v = 'str', str = 18, note = 'DRK: STR +18 drained from the enemy (LSB)' },
    { k = 'absorbdex', n = 'Absorb-DEX',           g = 'Spells', s = 81,  v = 'dex', dex = 18, note = 'DRK: DEX +18 (LSB)' },
    { k = 'absorbacc', n = 'Absorb-ACC',           g = 'Spells', s = 90,  v = 'acc', acc = 18, x = 'accboost', note = 'DRK: Accuracy +18 (LSB)' },
    -- songs
    { k = 'vmarch',    n = 'Victory March',        g = 'Songs',  s = 214, v = 'mh',  mh = 6.25, note = 'Magic haste (LSB formula); more with instrument / skill gear' },
    { k = 'amarch',    n = 'Advancing March',      g = 'Songs',  s = 214, v = 'mh',  mh = 6.83, note = 'Magic haste (LSB formula); more with instrument / skill gear' },
    { k = 'minuet4',   n = 'Valor Minuet IV',      g = 'Songs',  s = 198, v = 'atk', atk = 76, note = 'Attack (LSB formula); varies with singing skill / instrument' },
    { k = 'minuet3',   n = 'Valor Minuet III',     g = 'Songs',  s = 198, v = 'atk', atk = 95, note = 'Attack (LSB formula); varies with singing skill / instrument' },
    { k = 'bmadrigal', n = 'Blade Madrigal',       g = 'Songs',  s = 199, v = 'acc', acc = 26, note = 'Accuracy (LSB formula); varies with skill / instrument' },
    { k = 'smadrigal', n = 'Sword Madrigal',       g = 'Songs',  s = 199, v = 'acc', acc = 25, note = 'Accuracy (LSB formula); varies with skill / instrument' },
    { k = 'setude',    n = 'Sinewy Etude',         g = 'Songs',  s = 215, v = 'str', str = 8,  note = 'STR (LSB)' },
    { k = 'detude',    n = 'Dextrous Etude',       g = 'Songs',  s = 215, v = 'dex', dex = 8,  note = 'DEX (LSB)' },
    { k = 'hetude',    n = 'Herculean Etude',      g = 'Songs',  s = 215, v = 'str', str = 9,  note = 'STR: starts at 14, -1 every 10 s; about 9 on average (LSB)' },
    { k = 'uetude',    n = 'Uncanny Etude',        g = 'Songs',  s = 215, v = 'dex', dex = 7,  note = 'DEX: starts at 12, -1 every 10 s; about 7 on average (LSB)' },
    -- Corsair rolls (lucky number)
    { k = 'chaos',     n = 'Chaos Roll',           g = 'Rolls',  s = 317, v = 'attp', attp = 25, note = 'Attack % (lucky 4 = 25%, 11 = 31%; +10 with a DRK in the party)' },
    { k = 'fighters',  n = "Fighter's Roll",       g = 'Rolls',  s = 310, v = 'da',  da = 12,  note = 'Double Attack % (lucky 5; +6 with a WAR in the party)' },
    { k = 'rogues',    n = "Rogue's Roll",         g = 'Rolls',  s = 315, v = 'crit', crit = 12, note = 'Critical hit rate % (lucky 5; +6 with a THF in the party)' },
    { k = 'hunters',   n = "Hunter's Roll",        g = 'Rolls',  s = 320, v = 'acc', acc = 40, note = 'Accuracy (lucky 4; +15 with a RNG in the party)' },
    { k = 'samurai',   n = 'Samurai Roll',         g = 'Rolls',  s = 321, v = 'store_tp', store_tp = 32, note = 'Store TP (lucky 2; +10 with a SAM in the party)' },
    -- job abilities (the j / sub numbers: from your main job / your support job)
    { k = 'berserk',   n = 'Berserk',              g = 'Job abilities', s = 56,  v = 'attp', attp = 31, j = 'WAR', sub = { attp = 25 }, dur = 180, recast = 300,
      note = 'WAR: Attack +31% as WAR75, +25% as /WAR (DEF -25%) (LSB)' },
    { k = 'aggressor', n = 'Aggressor',            g = 'Job abilities', s = 58,  v = 'acc', acc = 25, dur = 180, recast = 300, note = 'WAR: Accuracy +25 (Evasion -25)' },
    { k = 'warcry',    n = 'Warcry',               g = 'Job abilities', s = 68,  v = 'attp', attp = 8, j = 'WAR', sub = { attp = 5 }, x = 'warcry', dur = 30, recast = 300,
      note = 'WAR: party Attack +8% (+5% from /WAR) (LSB)' },
    { k = 'bloodrage', n = 'Blood Rage',           g = 'Job abilities', s = 460, v = 'crit', crit = 20, dur = 30, recast = 300, note = 'WAR (CatsEyeXI, 75): party crit rate +20%' },
    { k = 'mightystrikes', n = 'Mighty Strikes',   g = 'Job abilities', s = 44,  v = 'crit', crit = 100, dur = 45, recast = 3600, note = 'WAR 1-hour: every hit crits for 45 s' },
    { k = 'wcharge',   n = "Warrior's Charge",     g = 'Job abilities', s = 340, v = 'da',  da = 100, dur = 3, recast = 300, note = 'WAR merit: the next attack round double attacks' },
    { k = 'lastresort', n = 'Last Resort',         g = 'Job abilities', s = 64,  v = 'attp', attp = 25, dur = 180, recast = 300, note = 'DRK: Attack +25% (+2% per merit) (DEF -25%)' },
    { k = 'diaboliceye', n = 'Diabolic Eye',       g = 'Job abilities', s = 346, v = 'acc', acc = 40, dur = 180, recast = 300, note = 'DRK merit: Accuracy +20..40 (max HP -15%)' },
    { k = 'hasso',     n = 'Hasso',                g = 'Job abilities', s = 353, v = 'acc', acc = 10, str = 10, ja = 10, two = true, j = 'SAM', sub = { str = 5 },
      note = 'SAM: Accuracy +10, STR +10 (+5 from /SAM), 10% haste with a two-handed weapon (CatsEyeXI: 2-hour stance)' },
    { k = 'meditate',  n = 'Meditate',             g = 'Job abilities', s = 801, v = 'regain', regain = 200, j = 'SAM', sub = { regain = 120 }, dur = 15, recast = 180,
      note = 'SAM: 1000 TP over 15 s (600 from /SAM) (LSB)' },
    { k = 'focus',     n = 'Focus',                g = 'Job abilities', s = 59,  v = 'acc', acc = 76, crit = 15, j = 'MNK', sub = { acc = 38, crit = 7 }, dur = 75, recast = 120,
      note = 'MNK: Accuracy +76, crit +15% (/MNK: +38, +7%) (LSB; CatsEyeXI: lasts 75 s)' },
    { k = 'boost',     n = 'Boost',                g = 'Job abilities', s = 45,  v = 'attp', attp = 12.5, note = 'MNK: Attack +12.5% per use' },
    { k = 'impetus',   n = 'Impetus',              g = 'Job abilities', s = 461, v = 'atk', atk = 20, crit = 10, dur = 180, recast = 300,
      note = 'MNK (CatsEyeXI, 75): +2 attack and +1% crit per hit in a row, lost on a miss; about +20 / +10% (estimate)' },
    { k = 'innin',     n = 'Innin',                g = 'Job abilities', s = 421, v = 'crit', crit = 20, acc = 20,
      note = 'NIN main: crit and Accuracy +30 falling to +10 over 5 min, only from behind the enemy; about +20' },
    { k = 'acharge',   n = "Assassin's Charge",    g = 'Job abilities', s = 342, v = 'ta',  ta = 100, dur = 3, recast = 300, note = 'THF merit: the next attack round triple attacks' },
    { k = 'conspirator', n = 'Conspirator',        g = 'Job abilities', s = 462, v = 'acc', acc = 25, dur = 60, recast = 300,
      note = 'THF (CatsEyeXI, 75): party Accuracy +15..49 (with the enemy\'s hate list), not on its target' },
    { k = 'ssurge',    n = 'Spirit Surge',         g = 'Job abilities', s = 126, v = 'ja',  ja = 25, acc = 50, attp = 25, str = 16, dur = 60, recast = 3600,
      note = 'DRG 1-hour: JA haste 25%, Accuracy +50, Attack +25%, STR +16' },
    { k = 'swordplay', n = 'Swordplay',            g = 'Job abilities', s = 532, v = 'acc', acc = 46, dur = 120, recast = 300,
      note = 'RUN: Accuracy +3 every 3 s up to +60; about +46 over its 2 min' },
    -- Dancer
    { k = 'hsamba',    n = 'Haste Samba',          g = 'Dancer', s = 796, v = 'ja',  ja = 5,   note = 'Job ability haste for the party (+1% per merit)' },
    { k = 'saber',     n = 'Saber Dance',          g = 'Dancer', s = 410, v = 'da',  da = 22,  note = 'Double Attack: +50% falling to +20% (stops the DA trait); about +22% on average' },
    { k = 'bflourish', n = 'Building Flourish (3 moves)', g = 'Dancer', s = 375, v = 'attp', attp = 25, acc = 40, crit = 10, ws = true,
      note = 'Next weaponskill only: Accuracy +40, Attack +25%, crit +10%' },
    -- Blue magic (self; party with Diffusion)
    { k = 'refueling', n = 'Refueling',            g = 'Blue magic', s = 33, v = 'mh', mh = 10, x = 'haste', note = 'Magic haste 10% (does not stack with Haste)' },
    { k = 'awail',     n = 'Animating Wail',       g = 'Blue magic', s = 33, v = 'mh', mh = 15, x = 'haste', note = 'CatsEyeXI 75: magic haste 15% (does not stack with Haste)' },
    { k = 'warmup',    n = 'Warm-Up',              g = 'Blue magic', s = 90, v = 'acc', acc = 10, x = 'accboost', note = 'Accuracy +10 (Evasion +10)' },
    { k = 'troar',     n = 'Triumphant Roar',      g = 'Blue magic', s = 91, v = 'attp', attp = 15, x = 'atkboost', note = 'Attack +15%' },
    { k = 'plenilune', n = 'Plenilune Embrace',    g = 'Blue magic', s = 91, v = 'attp', attp = 8, x = 'atkboost', note = 'CatsEyeXI 75: Attack +1..15% with the moon (about +8)' },
    -- Summoner blood pacts (party)
    { k = 'chowl',     n = 'Crimson Howl (Ifrit)', g = 'Blood pacts', s = 68,  v = 'attp', attp = 8, x = 'warcry', note = 'Party Attack +8% (a Warcry)' },
    { k = 'hastega',   n = 'Hastega (Garuda)',     g = 'Blood pacts', s = 33,  v = 'mh', mh = 14.94, x = 'haste', note = 'Party magic haste 14.94%' },
    { k = 'egrowl',    n = 'Ecliptic Growl (Fenrir)', g = 'Blood pacts', v = 'str', str = 4, dex = 4, note = 'STR / DEX +1 (new moon) .. +7 (full moon)' },
    { k = 'ehowl',     n = 'Ecliptic Howl (Fenrir)', g = 'Blood pacts', v = 'acc', acc = 13, note = 'Accuracy +1 (new moon) .. +25 (full moon)' },
    { k = 'rthunder',  n = 'Rolling Thunder (Ramuh)', g = 'Blood pacts', s = 98, v = 'addhit', addhit = 19, x = 'enspell', note = 'Party Enthunder: about 19 damage per hit' },
    -- Geomancer (Indi- on you, Geo- from the luopan: same effect; 450 skill with a bell)
    { k = 'gfury',     n = 'Indi-/Geo-Fury',       g = 'Geomancy', s = 549, v = 'attp', attp = 19, note = 'Attack % (LSB: 19.65 at 450 skill; 12 without a bell)' },
    { k = 'gprecision', n = 'Indi-/Geo-Precision', g = 'Geomancy', s = 553, v = 'acc', acc = 25,  note = 'Accuracy (LSB: 25 at 450 skill; 13 without a bell)' },
    { k = 'gstr',      n = 'Indi-/Geo-STR',        g = 'Geomancy', s = 542, v = 'str', str = 13,  note = 'STR (LSB)' },
    { k = 'gdex',      n = 'Indi-/Geo-DEX',        g = 'Geomancy', s = 543, v = 'dex', dex = 13,  note = 'DEX (LSB)' },
    { k = 'ghaste',    n = 'Indi-/Geo-Haste',      g = 'Geomancy', s = 580, v = 'mh',  mh = 16.15, note = 'Magic haste (CatsEyeXI: level 74; LSB formula)' },
    -- on the enemy
    { k = 'dia',       n = 'Dia / Diaga',          g = 'Enemy debuffs', enemy = true, x = 'dia', v = 'defdown', defdown = 10, note = 'WHM / RDM: Defense -10%' },
    { k = 'dia2',      n = 'Dia II',               g = 'Enemy debuffs', enemy = true, x = 'dia', v = 'defdown', defdown = 15, note = 'WHM / RDM: Defense -15%' },
    { k = 'dia3',      n = 'Dia III',              g = 'Enemy debuffs', enemy = true, x = 'dia', v = 'defdown', defdown = 20, note = 'RDM: Defense -20%' },
    { k = 'distract',  n = 'Distract',             g = 'Enemy debuffs', enemy = true, x = 'evadown', v = 'evadown', evadown = 25, note = 'RDM: Evasion -25..35' },
    { k = 'feint',     n = 'Feint',                g = 'Enemy debuffs', enemy = true, x = 'evadown', v = 'evadown', evadown = 100, dur = 30, recast = 120,
      note = 'THF merit: Evasion -150 falling 10 every 3 s for 30 s (about -100), every 2 min' },
    { k = 'angon',     n = 'Angon',                g = 'Enemy debuffs', enemy = true, x = 'defdown', v = 'defdown', defdown = 20, dur = 90, recast = 180,
      note = 'DRG merit: Defense -20% for 30-90 s (CatsEyeXI: +15 s with a Fjoturangon), every 3 min' },
    { k = 'froar',     n = 'Frightful Roar',       g = 'Enemy debuffs', enemy = true, x = 'defdown', v = 'defdown', defdown = 10, note = 'BLU: Defense -10%' },
    { k = 'enervation', n = 'Enervation',          g = 'Enemy debuffs', enemy = true, x = 'defdown', v = 'defdown', defdown = 10, note = 'BLU: Defense -10%' },
    { k = 'seedspray', n = 'Seedspray',            g = 'Enemy debuffs', enemy = true, x = 'defdown', v = 'defdown', defdown = 8, note = 'BLU: Defense -8% (added effect)' },
    { k = 'cooze',     n = 'Corrosive Ooze',       g = 'Enemy debuffs', enemy = true, x = 'defdown', v = 'defdown', defdown = 5, note = 'BLU: Defense -5%' },
    { k = 'infrasonics', n = 'Infrasonics',        g = 'Enemy debuffs', enemy = true, x = 'evadown', v = 'evadown', evadown = 20, note = 'BLU: Evasion -20' },
    { k = 'lunarcry',  n = 'Lunar Cry (Fenrir)',   g = 'Enemy debuffs', enemy = true, x = 'evadown', v = 'evadown', evadown = 16, note = 'SMN: Evasion -1 (full moon) .. -31 (new moon)' },
    { k = 'quickstep', n = 'Quickstep (5 steps)',  g = 'Enemy debuffs', enemy = true, v = 'evadown', evadown = 24, note = 'DNC: Evasion -4 x (steps + 1)' },
    { k = 'boxstep',   n = 'Box Step (5 steps)',   g = 'Enemy debuffs', enemy = true, v = 'defdown', defdown = 13, note = 'DNC: Defense -(5 + 2 per extra step)%' },
    { k = 'featherstep', n = 'Feather Step (5 steps)', g = 'Enemy debuffs', enemy = true, v = 'crit', crit = 5, note = 'DNC (CatsEyeXI, 65): your crit rate +1% per step' },
    { k = 'gfrailty',  n = 'Indi-/Geo-Frailty',    g = 'Enemy debuffs', enemy = true, v = 'defdown', defdown = 8, note = 'GEO: Defense -8.75% (CatsEyeXI: level 74; LSB formula)' },
    { k = 'gtorpor',   n = 'Indi-/Geo-Torpor',     g = 'Enemy debuffs', enemy = true, v = 'evadown', evadown = 25, note = 'GEO: Evasion -25' },
};
M.GROUPS = { 'Spells', 'Songs', 'Rolls', 'Job abilities', 'Dancer', 'Blue magic', 'Blood pacts', 'Geomancy', 'Enemy debuffs' };
M.BY_KEY = {};
for _, e in ipairs(M.LIST) do M.BY_KEY[e.k] = e; end

local FLAT = { 'acc', 'atk', 'str', 'dex', 'store_tp' };
local EXTRA = { 'attp', 'da', 'ta', 'qa', 'crit', 'critdmg', 'wsd', 'addhit', 'addround', 'regain' };
local ENEMY = { 'evadown', 'defdown' };

-- a job ability from your support job (j set, your main job is another): its sub numbers
local function from_sub(e, job)
    return e.j ~= nil and e.sub ~= nil and job ~= nil and job ~= e.j;
end

-- the main value of an entry (your number if you changed it). job = your main job ('WAR').
function M.value(e, vals, job)
    local v = vals and tonumber(vals[e.k]) or nil;
    if v == nil and from_sub(e, job) then v = e.sub[e.v]; end
    if v == nil then v = e[e.v] or 0; end
    return v;
end

-- Job abilities with a recast longer than they last (dur / recast in seconds, LSB):
-- used on cooldown, they are up dur / recast of the time. nil = can be kept up.
function M.uptime(e)
    if e == nil or e.dur == nil or e.recast == nil or e.recast <= 0 then return nil; end
    if e.dur >= e.recast then return nil; end
    return e.dur / e.recast;
end

-- what an entry adds: { stat = value } (the edited value replaces its main stat)
function M.effect(e, vals, job)
    local t = {};
    local sub = from_sub(e, job) and e.sub or nil;
    for _, list in ipairs({ FLAT, EXTRA, ENEMY }) do
        for _, k in ipairs(list) do
            local v = (sub and sub[k]) or e[k];
            if v then t[k] = v; end
        end
    end
    if e.mh then t.mh = e.mh; end
    if e.ja then t.ja = (sub and sub.ja) or e.ja; end
    t[e.v] = M.value(e, vals, job);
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
--   job: your main job ('WAR'): job abilities from your support job use their sub numbers.
function M.compute(params, counts, two_handed, job)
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
        local ef = M.effect(e, vals, job);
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
    -- the same effect from several sources (Haste / Hastega / Refueling, the Dias, the
    -- En-spells, Warcry / Crimson Howl ...): only the strongest counts
    local top, drop = {}, {};
    for k in pairs(use) do
        local e = M.BY_KEY[k];
        if e and e.x then
            local v = M.value(e, vals, job);
            local t = top[e.x];
            if t == nil or v > t.v or (v == t.v and k < t.k) then top[e.x] = { k = k, v = v }; end
        end
    end
    for k in pairs(use) do
        local e = M.BY_KEY[k];
        if e and e.x and top[e.x].k ~= k then drop[#drop + 1] = k; end
    end
    for _, k in ipairs(drop) do use[k] = nil; end
    r.used = use;
    -- Timed job abilities (M.uptime): counted at their uptime here; r.timed lists them
    -- (grouped by duration + recast: used together on cooldown) with their full
    -- effect, so the simulation can switch them on and off. params.ja_timing = false:
    -- count them as always up.
    local timing = params.ja_timing ~= false;
    local groups = {};
    r.timed = {};
    for k in pairs(use) do
        local e = M.BY_KEY[k];
        if e then
            local ef = M.effect(e, vals, job);
            local u = (timing and not e.ws) and M.uptime(e) or nil;
            local f = u or 1;
            local grp = nil;
            -- (enemy debuffs on a timer count at their uptime; the simulation keeps the average)
            if u ~= nil and not e.enemy then
                local gk = e.dur .. '/' .. e.recast;
                grp = groups[gk];
                if grp == nil then
                    grp = { dur = e.dur, recast = e.recast, u = u, keys = {}, names = {}, add = {}, add_ws = {}, ja = 0 };
                    groups[gk] = grp;
                    r.timed[#r.timed + 1] = grp;
                end
                grp.keys[#grp.keys + 1] = k;
                grp.names[#grp.names + 1] = e.n;
            end
            -- weaponskill-only buffs (Building Flourish) go into add_ws alone
            for _, list in ipairs({ FLAT, EXTRA }) do
                for _, s in ipairs(list) do
                    local v = ef[s] or 0;
                    if not e.ws then r.add[s] = r.add[s] + v * f; end
                    r.add_ws[s] = r.add_ws[s] + v * f;
                    if grp and v ~= 0 then
                        grp.add[s] = (grp.add[s] or 0) + v;
                        grp.add_ws[s] = (grp.add_ws[s] or 0) + v;
                    end
                end
            end
            r.evadown = r.evadown + (ef.evadown or 0) * f;
            r.defdown = r.defdown + (ef.defdown or 0) * f;
            r.mh = r.mh + (ef.mh or 0);
            if ef.ja and (not e.two or two_handed) then
                r.ja = r.ja + ef.ja * f;
                if grp then grp.ja = grp.ja + ef.ja; end
            end
        end
    end
    table.sort(r.timed, function(a, b)
        if a.u ~= b.u then return a.u > b.u; end
        if a.dur ~= b.dur then return a.dur > b.dur; end
        return a.recast < b.recast;
    end);
    for _, g in ipairs(r.timed) do table.sort(g.names); end
    r.defdown = math.min(r.defdown, 90);
    r.mh = math.min(r.mh, 43.75);
    r.ja = math.min(r.ja, 30);   -- CatsEyeXI cap (retail / LSB: 25%)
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
M.SELF_JA = {
    [1]  = { { 'berserk', 15 }, { 'aggressor', 45 } },                   -- WAR
    [2]  = { { 'boost', 5 }, { 'focus', 25 } },                          -- MNK
    [8]  = { { 'lastresort', 15 } },                                     -- DRK
    [12] = { { 'hasso', 25 }, { 'meditate', 30 } },                      -- SAM
    [19] = { { 'hsamba', 45 } },                                         -- DNC
    [22] = { { 'swordplay', 20 } },                                      -- RUN
};
-- only from your main job: job id -> { { key, level } }
M.SELF_MAIN_JA = { [13] = { { 'innin', 40 } } };   -- NIN
-- what a party member of a job usually gives a melee
M.PARTY_JOB = {
    [3] = { 'haste', 'dia2' }, [5] = { 'haste', 'dia2' }, [10] = { 'vmarch', 'minuet4' }, [17] = { 'chaos', 'samurai' },
    [21] = { 'gfury', 'gfrailty' }, [19] = { 'hsamba', 'boxstep' }, [1] = { 'warcry' }, [20] = { 'embrava' },
    [15] = { 'hastega' },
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
    for i, pair in ipairs({ { me.mj, me.ml }, { me.sj, me.sl } }) do
        for _, ja in ipairs(M.SELF_JA[pair[1] or 0] or {}) do
            if (pair[2] or 0) >= ja[2] then set[ja[1]] = true; end
        end
        if i == 1 then
            for _, ja in ipairs(M.SELF_MAIN_JA[pair[1] or 0] or {}) do
                if (pair[2] or 0) >= ja[2] then set[ja[1]] = true; end
            end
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
    if params.ja_timing == false then f:write('jatiming 0\n'); end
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
        elseif a == 'jatiming' then params.ja_timing = (b ~= '0');
        elseif a == 'preset' and M.PRESET_BY_KEY[b] then params.buff_preset = b;
        elseif a == 'buff' and M.BY_KEY[b] then params.buffs[b] = true;
        elseif a == 'val' and M.BY_KEY[b] and tonumber(c) then params.buff_vals[b] = tonumber(c); end
    end
    f:close();
end

return M;
