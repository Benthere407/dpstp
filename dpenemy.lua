--[[
dpenemy - the enemy as the calculator sees it.

1. Estimate: LandSandBoat's own monster stat code (src/map/utils/mobutils.cpp,
   data/grades.yaml). These are LSB formulas; CatsEyeXI runs on LSB but may have
   changed them, so the numbers are labelled "LSB estimate".
     stat (VIT, AGI) = family rank(lv) + main job grade(lv) + sub job grade(lv) / 2
     rank(lv)        = A 5+(lv-1)*0.50, B 4+.45, C 4+.40, D 3+.35, E 3+.30, F 2+.25, G 2+.20
     Defense         = base(lv, family defense rank) + 8 + VIT/2
     Evasion         = base(lv, best evasion skill rank of its jobs) + AGI/2
   Monster families come from VanaCore's game data (generated from the CatsEyeXI
   server's sql/mob_family_system.sql).

2. /check: when you /check a monster yourself, the server's reply carries its
   level and whether its Evasion / Defense is high, normal or low *compared with
   your own Accuracy / Attack at that moment* (LSB check.cpp):
     high evasion  EVA > ACC + 30     low evasion  EVA <= ACC - 10
     high defense  DEF > ATT          low defense  DEF * 1.25 <= ATT
   That gives bounds the estimate is clamped into. Read passively from the reply;
   the addon never sends /check.

3. Calibration from a fight: your melee rounds on one monster (hits / misses /
   damage, from the action packets the client already receives) give its Evasion
   from your hit rate, and an upper bound / estimate of its Defense from your
   average damage. See M.calibrate.
]]

local M = {};

---------------------------------------------------------------------------- game data
local function here_dir()
    return (debug.getinfo(1, 'S').source or ''):gsub('^@', ''):gsub('[^/\\]*$', '');
end
local function load_gd(name)
    local h = here_dir();
    for _, d in ipairs({ h .. '../../vanacore/libs/gamedata/', h .. '..\\..\\vanacore\\libs\\gamedata\\' }) do
        local f = loadfile(d .. name .. '.lua');
        if f then
            local ok, t = pcall(f);
            if ok and type(t) == 'table' then return t; end
        end
    end
    return nil;
end

M.FAMILIES = load_gd('monster_families') or {};
-- name list for the picker, sorted, de-duplicated by name (many families share one
-- name with identical ranks; keep the first id for each distinct rank profile).
do
    local list, seen = {}, {};
    for id, f in pairs(M.FAMILIES) do
        if type(f) == 'table' and f.server_name and f.server_name ~= '' then
            local s = f.stats or {};
            local key = f.server_name .. '|' .. tostring(f.defense) .. tostring(s.vit) .. tostring(s.agi);
            if not seen[key] then
                seen[key] = true;
                list[#list + 1] = { id = id, name = f.server_name, eco = f.ecosystem or '' };
            end
        end
    end
    table.sort(list, function(a, b) if a.name == b.name then return a.id < b.id; end return a.name < b.name; end);
    -- tell same-named entries apart
    for i, e in ipairs(list) do
        local dup = (list[i - 1] and list[i - 1].name == e.name) or (list[i + 1] and list[i + 1].name == e.name);
        e.label = dup and (e.name .. ' #' .. e.id) or e.name;
    end
    M.FAMILY_LIST = list;
end

-- LSB data/grades.yaml (jobs: vit / agi grade, A=1 .. G=7)
local G = { a = 1, b = 2, c = 3, d = 4, e = 5, f = 6, g = 7 };
M.JOB_GRADE = {
    [1]  = { vit = G.d, agi = G.c }, -- WAR
    [2]  = { vit = G.a, agi = G.f }, -- MNK
    [3]  = { vit = G.d, agi = G.e }, -- WHM
    [4]  = { vit = G.f, agi = G.c }, -- BLM
    [5]  = { vit = G.e, agi = G.e }, -- RDM
    [6]  = { vit = G.d, agi = G.b }, -- THF
    [7]  = { vit = G.a, agi = G.g }, -- PLD
    [8]  = { vit = G.c, agi = G.d }, -- DRK
    [9]  = { vit = G.d, agi = G.f }, -- BST
    [10] = { vit = G.d, agi = G.f }, -- BRD
    [11] = { vit = G.d, agi = G.a }, -- RNG
    [12] = { vit = G.c, agi = G.d }, -- SAM
    [13] = { vit = G.c, agi = G.b }, -- NIN
    [14] = { vit = G.c, agi = G.d }, -- DRG
    [15] = { vit = G.f, agi = G.d }, -- SMN
    [16] = { vit = G.e, agi = G.e }, -- BLU
    [17] = { vit = G.e, agi = G.b }, -- COR
    [18] = { vit = G.d, agi = G.c }, -- PUP
    [19] = { vit = G.e, agi = G.b }, -- DNC
    [20] = { vit = G.e, agi = G.d }, -- SCH
    [21] = { vit = G.d, agi = G.e }, -- GEO
    [22] = { vit = G.e, agi = G.b }, -- RUN
};
M.JOB_ABBR = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM',
    'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH', 'GEO', 'RUN' };

-- each job's Evasion skill rank (CatsEyeXI sql/skill_ranks.sql via VanaCore; fallback copy)
M.EVA_SKILL_RANK = { [1] = 7, [2] = 3, [3] = 10, [4] = 10, [5] = 9, [6] = 1, [7] = 7, [8] = 7, [9] = 7, [10] = 9,
    [11] = 10, [12] = 3, [13] = 2, [14] = 4, [15] = 10, [16] = 8, [17] = 9, [18] = 4, [19] = 3, [20] = 10, [21] = 9, [22] = 3 };
do
    local sr = load_gd('skill_ranks');
    if sr and sr[29] and sr[29].jobs then
        for j, r in pairs(sr[29].jobs) do M.EVA_SKILL_RANK[j] = r; end
    end
end

---------------------------------------------------------------------------- formulas
local function floor(x) return math.floor(x + 1e-9); end

-- GetBaseToRank (integer maths as LSB)
function M.base_to_rank(rank, lv)
    local t = { { 5, 50 }, { 4, 45 }, { 4, 40 }, { 3, 35 }, { 3, 30 }, { 2, 25 }, { 2, 20 } };
    local r = t[rank];
    if r == nil then return 0; end
    return r[1] + floor(((lv - 1) * r[2]) / 100);
end

-- GetBaseDefEva
function M.def_eva_base(rank, lv)
    local hi = { { 153, 5.0 }, { 147, 4.9 }, { 142, 4.8 }, { 136, 4.7 }, { 126, 4.5 } };
    local lo = { { 6, 3.0 }, { 5, 2.9 }, { 5, 2.8 }, { 4, 2.7 }, { 4, 2.5 } };
    rank = math.max(1, math.min(5, rank or 3));
    if lv > 50 then return floor(hi[rank][1] + (lv - 50) * hi[rank][2]); end
    return floor(lo[rank][1] + (lv - 1) * lo[rank][2]);
end

-- JobSkillRankToBaseEvaRank
function M.eva_rank(mjob, sjob)
    local m = M.EVA_SKILL_RANK[mjob or 0];
    local s = M.EVA_SKILL_RANK[sjob or 0] or m;
    local r = math.min(m or 7, s or 7);
    if r <= 2 then return 1; elseif r <= 5 then return 2; elseif r <= 8 then return 3; elseif r == 9 then return 4; end
    return 5;
end

-- o = { lv, kind ('normal'|'def'|'eva'|'both'), family (id), mjob, sjob (ids) }
-- -> { eva, def, vit, agi, lv, kind, family, mjob, sjob, def_rank, eva_rank, source }
function M.estimate(o)
    o = o or {};
    local lv = math.max(1, math.min(150, floor(tonumber(o.lv) or 75)));
    local kind = o.kind or 'normal';
    local fam = o.family and M.FAMILIES[o.family] or nil;
    local fs = fam and fam.stats or {};
    local fvit, fagi = fs.vit or 3, fs.agi or 3;
    local def_r = fam and fam.defense or 3;
    local mj, sj = o.mjob, o.sjob;
    local vit, agi;
    if mj and M.JOB_GRADE[mj] then
        local sg = M.JOB_GRADE[sj or mj] or M.JOB_GRADE[mj];
        vit = M.base_to_rank(fvit, lv) + M.base_to_rank(M.JOB_GRADE[mj].vit, lv) + floor(M.base_to_rank(sg.vit, lv) / 2);
        agi = M.base_to_rank(fagi, lv) + M.base_to_rank(M.JOB_GRADE[mj].agi, lv) + floor(M.base_to_rank(sg.agi, lv) / 2);
    else
        -- job unknown: an average job (grade C main + half a C sub)
        vit = M.base_to_rank(fvit, lv) + M.base_to_rank(3, lv) + floor(M.base_to_rank(3, lv) / 2);
        agi = M.base_to_rank(fagi, lv) + M.base_to_rank(3, lv) + floor(M.base_to_rank(3, lv) / 2);
    end
    local eva_r = mj and M.eva_rank(mj, sj) or 3;
    if kind == 'def' or kind == 'both' then def_r = 1; end
    if kind == 'eva' or kind == 'both' then eva_r = 1; end
    local eva = M.def_eva_base(eva_r, lv) + floor(agi / 2);
    local def = M.def_eva_base(def_r, lv) + 8 + floor(vit / 2);
    return { eva = eva, def = def, vit = vit, agi = agi, lv = lv, kind = kind, family = o.family,
        family_name = fam and fam.server_name or nil, mjob = mj, sjob = sj, def_rank = def_r, eva_rank = eva_r,
        source = 'estimate' };
end

---------------------------------------------------------------------------- /check
-- msg ids (LSB MsgBasic): 170..178 = CheckDefault(174) -3/-1/+1/+3, 249 = impossible to gauge
M.CHECK_BASE = 174;
function M.is_check_msg(msg) return (msg >= 170 and msg <= 178) or msg == 249; end

-- decode the message into evasion / defense verdicts: 'high' | 'normal' | 'low'
function M.decode_check(msg)
    if msg == 249 then return nil, nil; end
    local d = msg - M.CHECK_BASE;
    local e = 0;
    if d >= 2 then e = 3; elseif d <= -2 then e = -3; end
    local f = d - e;
    local eva = (e < 0) and 'high' or ((e > 0) and 'low' or 'normal');
    local def = (f < 0) and 'high' or ((f > 0) and 'low' or 'normal');
    return eva, def;
end

-- bounds from a verdict and your ACC / ATT when you checked
function M.check_bounds(eva_v, def_v, acc, att)
    local b = {};
    if acc then
        if eva_v == 'high' then b.eva_lo = acc + 31;
        elseif eva_v == 'low' then b.eva_hi = acc - 10;
        elseif eva_v == 'normal' then b.eva_lo, b.eva_hi = acc - 9, acc + 30; end
    end
    if att then
        local q = floor(att / 1.25);
        if def_v == 'high' then b.def_lo = att + 1;
        elseif def_v == 'low' then b.def_hi = q;
        elseif def_v == 'normal' then b.def_lo, b.def_hi = q + 1, att; end
    end
    return b;
end

-- every monster you checked this session (and saved ones), by name
M.checked = {};
M.last_name = nil;

local function merge_bounds(old, b)
    old = old or {};
    local function mx(a, c) if a == nil then return c; elseif c == nil then return a; end return math.max(a, c); end
    local function mn(a, c) if a == nil then return c; elseif c == nil then return a; end return math.min(a, c); end
    old.eva_lo, old.eva_hi = mx(old.eva_lo, b.eva_lo), mn(old.eva_hi, b.eva_hi);
    old.def_lo, old.def_hi = mx(old.def_lo, b.def_lo), mn(old.def_hi, b.def_hi);
    -- conflicting checks (different gear / buffs / a different monster of the same
    -- name): keep the newest only
    if (old.eva_lo and old.eva_hi and old.eva_lo > old.eva_hi) or (old.def_lo and old.def_hi and old.def_lo > old.def_hi) then
        old.eva_lo, old.eva_hi, old.def_lo, old.def_hi = b.eva_lo, b.eva_hi, b.def_lo, b.def_hi;
    end
    return old;
end

-- name, level, message id, your ACC / ATT then (acc may be an estimate: acc_est = true)
function M.on_check(name, lv, msg, acc, att, acc_est)
    if name == nil or name == '' then return nil; end
    local rec = M.checked[name] or { name = name };
    if msg == 249 then
        rec.nm = true;
    else
        local ev, dv = M.decode_check(msg);
        rec.lv = lv;
        rec.eva_v, rec.def_v = ev, dv;
        rec.acc, rec.att, rec.acc_est = acc, att, acc_est;
        rec.b = merge_bounds(rec.b, M.check_bounds(ev, dv, acc, att));
        rec.n = (rec.n or 0) + 1;
    end
    rec.t = os.time();
    M.checked[name] = rec;
    M.last_name = name;
    return rec;
end

local function clampb(v, lo, hi)
    if lo and v < lo then v = lo; end
    if hi and v > hi then v = hi; end
    return v;
end

-- est (from M.estimate) + what is known about this monster -> final numbers.
-- rec = M.checked[name]; cal = calibration result (M.calibrate)
function M.refine(est, rec, cal)
    local out = {};
    for k, v in pairs(est) do out[k] = v; end
    out.notes = {};
    if cal and cal.eva and cal.n_main and cal.n_main >= 30 then
        out.eva = floor(cal.eva + 0.5);
        out.eva_from = 'fight';
        out.notes[#out.notes + 1] = ('EVA %d +/- %d from %d swings'):format(out.eva, floor((cal.eva_se or 0) + 0.5), cal.n_main);
    end
    if cal and cal.def and cal.n_dmg and cal.n_dmg >= 20 then
        out.def = floor(cal.def + 0.5);
        out.def_from = 'fight';
        out.notes[#out.notes + 1] = ('DEF %d from %d hits%s'):format(out.def, cal.n_dmg, cal.def_note or '');
    end
    local b = rec and rec.b or nil;
    if b then
        if out.eva_from == nil then
            local e = clampb(out.eva, b.eva_lo, b.eva_hi);
            if e ~= out.eva then out.eva = e; out.eva_from = 'check'; end
        end
        if out.def_from == nil then
            local d = clampb(out.def, b.def_lo, b.def_hi);
            if d ~= out.def then out.def = d; out.def_from = 'check'; end
        end
    end
    return out;
end

---------------------------------------------------------------------------- fights
-- Melee swings you make, per monster name. The action packet (0x028, category 1)
-- gives, per swing: hit / miss / crit, damage, which hand (animation 0 main, 1 off,
-- 2/3 kick for MNK / H2H).
-- Message ids (LSB data/enums/msg_basic.yaml): 1 hit, 67 critical hit, 15 / 63 miss.
-- Everything else is skipped: shadows (31), parry (70), anticipate (30), dodge (32),
-- shield block (69), counters - those are separate rolls, not your Accuracy vs its
-- Evasion, and would bias the calibration.
M.HIT_MSG  = { [1] = 'hit', [67] = 'crit', [15] = 'miss', [63] = 'miss' };
M.fights = {};       -- name -> { swings_main, hits_main, crits_main, swings_off, hits_off, dmg = {sum, n, sumsq}, ... }
M.fight_meta = {};   -- name -> { acc, att, dmg_base, ... } snapshot when the fight started
M.MAX_FIGHTS = 40;

function M.fight_reset(name)
    if name then M.fights[name] = nil; M.fight_meta[name] = nil; else M.fights, M.fight_meta = {}, {}; end
end

-- one swing: name, hand ('main'|'off'), result ('hit'|'crit'|'miss'), damage, snapshot
-- snap = { acc, acc_off, att, set_key } of your current setup (for the calibration)
function M.record_swing(name, hand, res, dmg, snap)
    if name == nil then return; end
    local f = M.fights[name];
    if f == nil then
        local n = 0;
        for _ in pairs(M.fights) do n = n + 1; end
        if n >= M.MAX_FIGHTS then M.fights, M.fight_meta = {}, {}; end
        f = { main = { n = 0, hit = 0, crit = 0, dmg = 0, dmg_n = 0, dmg_sq = 0 },
              off  = { n = 0, hit = 0, crit = 0, dmg = 0, dmg_n = 0, dmg_sq = 0 } };
        M.fights[name] = f;
        M.fight_meta[name] = snap;
    end
    -- a different setup (gear / buffs / weapon) mid-fight: start over, the old data
    -- belongs to other numbers
    local meta = M.fight_meta[name];
    if snap and meta and snap.key and meta.key and snap.key ~= meta.key then
        M.fight_reset(name);
        return M.record_swing(name, hand, res, dmg, snap);
    end
    local h = f[hand] or f.main;
    h.n = h.n + 1;
    if res == 'hit' or res == 'crit' then
        h.hit = h.hit + 1;
        if res == 'crit' then h.crit = h.crit + 1;
        elseif dmg and dmg > 0 then
            h.dmg, h.dmg_n, h.dmg_sq = h.dmg + dmg, h.dmg_n + 1, h.dmg_sq + dmg * dmg;
        end
    end
    f.t = os.time();
    M.last_fight = name;
end

-- Calibrate from a fight.
--   f    = M.fights[name]
--   meta = snapshot { acc (main ACC incl. level penalty already subtracted? no: raw),
--          lvl_acc (the -4/level penalty, <= 0), base_dmg (D + fSTR part not needed),
--          pdif_of_def = function(def) -> mean non-crit damage for that DEF }
-- Evasion: hit = 0.75 + (acc + lvl_acc - eva) / 200, clamped 20..95 %
--          -> eva = acc + lvl_acc - (hit - 0.75) * 200; at the caps only a bound.
-- Defense: the damage model (dpsim.pdif_mean with this DEF) solved for the
--          observed average non-crit main-hand damage (bisection).
function M.calibrate(name, meta)
    local f = name and M.fights[name] or nil;
    meta = meta or (name and M.fight_meta[name]) or nil;
    if f == nil or meta == nil then return nil; end
    local out = { name = name, n_main = f.main.n, n_off = f.off.n };
    local m = f.main;
    if m.n > 0 and meta.acc then
        local p = m.hit / m.n;
        out.hit = p;
        local a = meta.acc + (meta.lvl_acc or 0);
        local pc = math.max(0.2, math.min(0.95, p));
        out.eva = a - (pc - 0.75) * 200;
        out.eva_se = math.sqrt(math.max(p * (1 - p), 0.0025) / m.n) * 200;
        if p >= 0.94 then out.eva_note = 'at the 95% cap: EVA is at most this'; out.eva_cap = 'max';
        elseif p <= 0.21 then out.eva_note = 'at the 20% floor: EVA is at least this'; out.eva_cap = 'min'; end
    end
    if m.dmg_n > 0 then
        out.dmg_avg = m.dmg / m.dmg_n;
        out.n_dmg = m.dmg_n;
        if meta.dmg_of_def then
            -- dmg_of_def is decreasing in DEF; bisection between 1 and 3000
            local lo, hi = 1, 3000;
            local dlo, dhi = meta.dmg_of_def(lo), meta.dmg_of_def(hi);
            local want = out.dmg_avg;
            if want >= dlo then out.def = lo; out.def_note = ' (damage at the pDIF cap: DEF is at most this)';
            elseif want <= dhi then out.def = hi;
            else
                for _ = 1, 40 do
                    local mid = (lo + hi) / 2;
                    if meta.dmg_of_def(mid) > want then lo = mid; else hi = mid; end
                end
                out.def = (lo + hi) / 2;
                -- at the cap the damage no longer depends on DEF: an upper bound only
                local cap_d = meta.dmg_of_def(math.max(1, out.def - 25));
                if math.abs(cap_d - want) < 0.005 * want then out.def_note = ' (near the pDIF cap: DEF is at most this)'; end
            end
        end
    end
    return out;
end

---------------------------------------------------------------------------- saving
local function ser(v)
    if type(v) == 'number' then return tostring(v); end
    if type(v) == 'boolean' then return v and 'true' or 'false'; end
    if type(v) == 'string' then return ('%q'):format(v); end
    if type(v) == 'table' then
        local p = {};
        for k, x in pairs(v) do
            if type(x) ~= 'function' then
                local key = type(k) == 'number' and ('[' .. k .. ']') or ('[' .. ('%q'):format(k) .. ']');
                p[#p + 1] = key .. '=' .. ser(x);
            end
        end
        return '{' .. table.concat(p, ',') .. '}';
    end
    return 'nil';
end

-- saved: /check records and per-monster settings (family / job you picked)
M.mob_settings = {};   -- name -> { family, mjob, sjob }

function M.save(path)
    local f = io.open(path, 'w');
    if f == nil then return false; end
    f:write('return ' .. ser({ checked = M.checked, mobs = M.mob_settings }) .. '\n');
    f:close();
    return true;
end

function M.load(path)
    local fn = loadfile(path);
    if fn == nil then return false; end
    local ok, t = pcall(fn);
    if not ok or type(t) ~= 'table' then return false; end
    M.checked = type(t.checked) == 'table' and t.checked or {};
    M.mob_settings = type(t.mobs) == 'table' and t.mobs or {};
    return true;
end

return M;
