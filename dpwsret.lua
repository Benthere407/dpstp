-- dpstp: checks the TP you keep after a weaponskill against the model's rule.
--
-- The rule (LandSandBoat, read from a CatsEyeXI mimic server, so it needs this
-- in-game check): a weaponskill spends all your TP, then gives some back for its
-- landed hits, using the Store TP of the gear you weaponskill in:
--   first hit                       floor(base TP x (1 + STP%))   (a "full" hit)
--   off-hand / second fist (DW/H2H) one more full hit
--   every other landed hit          10 x (1 + STP%)
--   all missed                      0
-- On the server: floor(fullHits x base x (1+STP%)) + floor(otherHits x 10 x (1+STP%)).
--
-- Each captured return is matched against every (full hits, other hits) mix the
-- rule allows. A match means the rule explains what the server did, and tells you
-- how many hits landed; no match means the server does something else.
local M = {};

M.log = {};          -- newest last: { seen, full, other, pred, base, stp, two, t, ws }
M.n, M.fits = 0, 0;
M.armed = nil;       -- the WS gear's numbers, taken while you held 1000+ TP
M.model_avg = nil;   -- expected return from the Best TP tab (set by dpbest's caller)
local KEEP = 20;
local TOL = 1;       -- TP: allow a rounding difference of 1

-- Called every frame while you have 1000+ TP, so the numbers are the gear worn
-- just before the weaponskill (WS sets are swapped in before the WS goes off).
function M.arm(base, stp, two)
    if base == nil or base <= 0 then return; end
    M.armed = { base = base, stp = stp or 0, two = two and true or false };
end

local function value(full, other, base, stp)
    local m = 1 + stp / 100;
    return math.floor(full * base * m) + math.floor(other * 10 * m);
end
M.value = value;

-- Every return the rule allows: list of { full, other, tp }, smallest first.
function M.possible(base, stp, two)
    local out, seen = {}, {};
    local max_full = two and 2 or 1;
    -- most full hits first: when two mixes give the same TP, keep the likelier
    -- one (the first hit usually lands)
    for full = max_full, 0, -1 do
        for other = 0, 8 - full do
            local v = value(full, other, base, stp);
            if not seen[v] then
                seen[v] = true;
                out[#out + 1] = { full = full, other = other, tp = v };
            end
        end
    end
    table.sort(out, function(a, b) return a.tp < b.tp; end);
    return out;
end

-- Best match for a seen return: full, other, predicted (nil, nil, nearest if none).
function M.fit(seen, base, stp, two)
    local best, bd;
    for _, p in ipairs(M.possible(base, stp, two)) do
        local d = math.abs(p.tp - seen);
        -- prefer the mix with the most full hits on ties (the first hit usually lands)
        if bd == nil or d < bd or (d == bd and p.full > best.full) then best, bd = p, d; end
    end
    if best ~= nil and bd <= TOL then return best.full, best.other, best.tp; end
    return nil, nil, best and best.tp or nil;
end

-- Called once per captured return (dpstp.lua update_ws_return).
function M.record(seen, ws_name)
    local a = M.armed;
    M.armed = nil;
    if a == nil or seen == nil then return nil; end
    local full, other, pred = M.fit(seen, a.base, a.stp, a.two);
    local e = { seen = seen, full = full, other = other, pred = pred, base = a.base, stp = a.stp,
        two = a.two, t = os.time(), ws = ws_name };
    M.log[#M.log + 1] = e;
    while #M.log > KEEP do table.remove(M.log, 1); end
    M.n = M.n + 1;
    if full ~= nil then M.fits = M.fits + 1; end
    return e;
end

function M.reset()
    M.log, M.n, M.fits, M.armed = {}, 0, 0, nil;
end

function M.last() return M.log[#M.log]; end

function M.avg_seen()
    if #M.log == 0 then return nil; end
    local s = 0;
    for _, e in ipairs(M.log) do s = s + e.seen; end
    return s / #M.log;
end

-- One-line description of an entry.
function M.describe(e)
    if e == nil then return 'no weaponskill seen yet'; end
    if e.full == nil then
        return ('seen %d: the rule cannot make this (nearest %d) - server differs'):format(e.seen, e.pred or 0);
    end
    if e.full == 0 and e.other == 0 then return ('seen %d: every hit missed (rule: 0)'):format(e.seen); end
    local parts = {};
    if e.full == 2 then parts[#parts + 1] = '1st + off-hand hit';
    elseif e.full == 1 then parts[#parts + 1] = e.two and '1st or off-hand hit' or '1st hit'; end
    if e.other > 0 then parts[#parts + 1] = ('%d more hit%s'):format(e.other, e.other == 1 and '' or 's'); end
    if e.full == 0 then table.insert(parts, 1, '1st hit missed,'); end
    return ('seen %d = rule %d (%s landed)'):format(e.seen, e.pred, table.concat(parts, ' + '));
end

return M;
