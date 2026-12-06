-- dpstp: CatsEyeXI weaponskill data.
--
-- Source: https://www.bg-wiki.com/ffxi/CatsEyeXI_Systems/Weaponskills (read 2026-12-05).
-- CatsEyeXI uses pre-Adoulin weaponskill properties, many customised.
--
-- Server-wide rules from that page:
--   * Only Resolution, Stardiver, Blade: Shun and Last Stand replicate fTP to every hit.
--     Every other multi-hit WS: the first hit uses the fTP, later hits use 1.0.
--   * A weapon that grants a weaponskill (relic, mythic, ...) adds +10% to that WS's damage.
--   * Aeonic WS: damage x0.80 at 1000 TP, rising to x1.00 at 2000+ TP (their fTP is flat).
--
-- Fields:  w = weapon type, c = class (P physical, M magical, H hybrid, B breath, N none),
--   s = stat modifiers (0.5 = 50%), f = fTP at 1000 / 2000 / 3000 TP (one number = flat),
--   h = hits, a = attack modifier, r = fTP replicates, ae = Aeonic curve,
--   crit / acc / atkp = TP-scaled bonus (crit % / accuracy / attack %), ign = ignored defense %,
--   j = 'JOB:level ...' (the lowest level a job can use it; "via weapon" rows included).
--
-- Empyrean weaponskills (Victory Smite ... Wildfire) are not on that page: their numbers are
-- LSB's pre-Adoulin values (scripts/actions/weaponskills), jobs / levels from the weapons.
local M = {};

M.SOURCE = 'https://www.bg-wiki.com/ffxi/CatsEyeXI_Systems/Weaponskills';
M.GRANTING_WEAPON_BONUS = 0.10;

M.LIST = {
    -- Hand-to-Hand
    ['Combo']            = { w = 'Hand-to-Hand', c = 'P', s = { str = .20, dex = .20 }, f = { 1.0, 1.5, 2.0 }, h = 3, j = 'MNK:1 PUP:1 WAR:2 THF:2 NIN:2 DNC:2' },
    ['Shoulder Tackle']  = { w = 'Hand-to-Hand', c = 'P', s = { vit = .30 }, f = 1.0, h = 1, j = 'MNK:13 PUP:14 WAR:15 DNC:15 THF:16 NIN:16' },
    ['One Inch Punch']   = { w = 'Hand-to-Hand', c = 'P', s = { vit = .40 }, f = 1.0, h = 1, ign = { 0, 30, 50 }, j = 'MNK:24 PUP:26 WAR:28 DNC:28 THF:30 NIN:30' },
    ['Backhand Blow']    = { w = 'Hand-to-Hand', c = 'P', s = { str = .30, dex = .30 }, f = 1.0, h = 1, crit = { 40, 60, 80 }, j = 'MNK:33 PUP:35 WAR:37 DNC:37 THF:40 NIN:40' },
    ['Raging Fists']     = { w = 'Hand-to-Hand', c = 'P', s = { str = .20, dex = .20 }, f = { 1.0, 1.5, 2.0 }, h = 5, j = 'MNK:41 PUP:44 WAR:46 DNC:46 THF:50 NIN:50' },
    ['Spinning Attack']  = { w = 'Hand-to-Hand', c = 'P', s = { str = .35 }, f = 1.0, h = 2, j = 'MNK:49 PUP:51 WAR:53 DNC:53 THF:56 NIN:56' },
    ['Howling Fist']     = { w = 'Hand-to-Hand', c = 'P', s = { vit = .50, str = .20 }, f = { 2.5, 2.75, 3.0 }, h = 2, a = 1.5, j = 'MNK:60 PUP:62' },
    ['Dragon Kick']      = { w = 'Hand-to-Hand', c = 'P', s = { str = .50, vit = .50 }, f = { 2.0, 2.5, 3.5 }, h = 2, j = 'MNK:65 PUP:68 WAR:72 RDM:72 THF:72 DRK:72 BST:72 NIN:72 DNC:72' },
    ['Asuran Fists']     = { w = 'Hand-to-Hand', c = 'P', s = { str = .50, vit = .50 }, f = 1.0, h = 8, acc = { 0, 30, 60 }, j = 'MNK:71 PUP:74' },
    ['Tornado Kick']     = { w = 'Hand-to-Hand', c = 'P', s = { str = .60, vit = .60 }, f = { 2.25, 2.75, 3.5 }, h = 3, j = '' },
    ['Shijin Spiral']    = { w = 'Hand-to-Hand', c = 'P', s = { dex = .95 }, f = 6.5, h = 5, a = 1.25, ae = true, j = 'MNK:75 PUP:75' },
    ['Final Heaven']     = { w = 'Hand-to-Hand', c = 'P', s = { vit = .80 }, f = 5.75, h = 1, a = 1.75, j = 'MNK:75' },
    ['Victory Smite']    = { w = 'Hand-to-Hand', c = 'P', s = { str = .60 }, f = 2.25, h = 4, crit = { 10, 25, 45 }, j = 'MNK:85 PUP:85' },   -- empyrean (LSB, not on the CatsEyeXI page)
    ["Ascetic's Fury"]   = { w = 'Hand-to-Hand', c = 'P', s = { str = .75, vit = .75 }, f = 4.0, h = 2, crit = { 10, 20, 40 }, j = 'MNK:75' },
    ['Stringing Pummel'] = { w = 'Hand-to-Hand', c = 'P', s = { str = .75, vit = .75 }, f = 2.0, h = 6, crit = { 15, 30, 45 }, j = 'PUP:75' },

    -- Dagger
    ['Wasp Sting']    = { w = 'Dagger', c = 'P', s = { dex = .30 }, f = 1.0, h = 1, a = 1.5, j = 'THF:1 DNC:1 WAR:3 RDM:3 PLD:3 DRK:3 BST:3 BRD:3 RNG:3 NIN:3 COR:3 PUP:3 GEO:3 BLM:4 SAM:4 DRG:4 SMN:4' },
    ['Viper Bite']    = { w = 'Dagger', c = 'P', s = { dex = .60 }, f = { 1.25, 1.5, 1.75 }, h = 1, a = 1.5, j = 'THF:13 WAR:14 RDM:14 PLD:14 DRK:14 BST:14 BRD:14 RNG:14 NIN:14 COR:14 PUP:14 DNC:14 GEO:14 BLM:15 SAM:16 DRG:16 SMN:16' },
    ['Shadowstitch']  = { w = 'Dagger', c = 'P', s = { chr = .30 }, f = 1.0, h = 1, j = 'THF:23 WAR:24 RDM:24 BRD:24 RNG:24 COR:24 DNC:24 PLD:25 DRK:25 BST:25 NIN:25 PUP:25 GEO:25 BLM:26 SAM:28 DRG:28 SMN:28' },
    ['Gust Slash']    = { w = 'Dagger', c = 'M', s = { dex = .20, int = .20 }, f = { 1.0, 2.0, 2.5 }, h = 1, j = 'THF:33 WAR:34 RDM:34 BRD:34 RNG:34 COR:34 DNC:34 PLD:35 DRK:35 BST:35 NIN:35 PUP:35 GEO:35 BLM:37 SCH:37 SAM:40 DRG:40 SMN:40' },
    ['Cyclone']       = { w = 'Dagger', c = 'M', s = { dex = .30, int = .25 }, f = { 1.0, 2.375, 2.875 }, h = 1, j = 'THF:41 WAR:43 RDM:43 BRD:43 RNG:43 COR:43 DNC:43 PLD:44 DRK:44 BST:44 NIN:44 PUP:44 GEO:44 BLM:46 SCH:46 SAM:50 DRG:50 SMN:50' },
    ['Energy Steal']  = { w = 'Dagger', c = 'N', s = { mnd = 1.0 }, f = 0, h = 1, j = 'THF:49 WAR:51 RDM:51 BRD:51 RNG:51 COR:51 DNC:51 PLD:52 DRK:52 BST:52 NIN:52 PUP:52 GEO:52 BLM:53 SAM:56 DRG:56 SMN:56' },
    ['Energy Drain']  = { w = 'Dagger', c = 'N', s = { mnd = 1.0 }, f = 0, h = 1, j = 'THF:55 WAR:56 RDM:56 BRD:56 RNG:56 COR:56 DNC:56 PLD:57 DRK:57 BST:57 NIN:57 PUP:57 GEO:57 BLM:59 SCH:59 SAM:63 DRG:63 SMN:63' },
    ['Dancing Edge']  = { w = 'Dagger', c = 'P', s = { dex = .30, chr = .40 }, f = 1.1875, h = 5, acc = { 0, 30, 60 }, j = 'THF:60 DNC:62' },
    ['Shark Bite']    = { w = 'Dagger', c = 'P', s = { dex = .60, agi = .60 }, f = { 2.0, 2.5, 3.0 }, h = 2, j = 'THF:66 DNC:68 BLM:72 SMN:72 SCH:72 GEO:72' },
    ['Evisceration']  = { w = 'Dagger', c = 'P', s = { dex = .50 }, f = 2.0, h = 5, crit = { 10, 30, 50 }, j = 'THF:67 COR:70 DNC:70 RDM:71 WAR:73 BRD:73 RNG:73 BST:75 NIN:75' },
    ['Aeolian Edge']  = { w = 'Dagger', c = 'M', s = { dex = .40, int = .40 }, f = { 2.75, 3.5, 4.0 }, h = 1, j = '' },
    ['Exenterator']   = { w = 'Dagger', c = 'P', s = { agi = .95 }, f = 5.5, h = 4, a = 1.66, ae = true, j = 'WAR:75 RDM:75 THF:75 BST:75 BRD:75 RNG:75 NIN:75 COR:75 DNC:75' },
    ['Mercy Stroke']  = { w = 'Dagger', c = 'P', s = { str = .80 }, f = 3.0, h = 1, a = 1.5, j = 'RDM:75 THF:75 BRD:75' },
    ["Rudra's Storm"] = { w = 'Dagger', c = 'P', s = { dex = .60 }, f = { 3.25, 4.25, 5.25 }, h = 1, j = 'THF:85 BRD:85 DNC:85' },   -- empyrean (LSB, not on the CatsEyeXI page)
    ['Mandalic Stab'] = { w = 'Dagger', c = 'P', s = { dex = .75 }, f = { 2.0, 2.13, 2.5 }, h = 1, a = 1.66, j = 'THF:75' },
    ['Mordant Rime']  = { w = 'Dagger', c = 'P', s = { chr = .95, dex = .95 }, f = 5.0, h = 2, j = 'BRD:75' },
    ['Pyrrhic Kleos'] = { w = 'Dagger', c = 'P', s = { str = .80, dex = .80 }, f = 3.5, h = 4, j = 'DNC:75' },

    -- Sword
    ['Fast Blade']       = { w = 'Sword', c = 'P', s = { str = .20, dex = .20 }, f = { 1.0, 1.5, 2.0 }, h = 2, j = 'PLD:1 BLU:1 WAR:3 RDM:3 DRK:3 BRD:3 SAM:3 NIN:3 DRG:3 COR:3 RUN:3 THF:4 BST:4 RNG:4 DNC:4' },
    ['Burning Blade']    = { w = 'Sword', c = 'M', s = { str = .20, int = .20 }, f = { 1.0, 2.0, 2.5 }, h = 1, j = 'PLD:9 BLU:9 RUN:9 WAR:10 RDM:10 DRK:10 BRD:10 SAM:10 NIN:10 DRG:10 COR:10 THF:11 RNG:11 DNC:11 BST:12' },
    ['Red Lotus Blade']  = { w = 'Sword', c = 'M', s = { str = .30, int = .20 }, f = { 1.0, 2.38, 3.0 }, h = 1, j = 'PLD:16 BLU:16 RUN:16 WAR:17 RDM:17 DRK:17 COR:17 SAM:18 NIN:18 DRG:18 BRD:18 THF:19 RNG:19 DNC:19 BST:20' },
    ['Flat Blade']       = { w = 'Sword', c = 'P', s = { str = .30 }, f = 1.0, h = 1, j = 'PLD:24 BLU:24 RUN:24 WAR:26 RDM:26 DRK:26 BRD:26 SAM:26 NIN:26 DRG:26 COR:26 THF:28 RNG:28 DNC:28 BST:30' },
    ['Shining Blade']    = { w = 'Sword', c = 'M', s = { str = .20, mnd = .20 }, f = { 1.0, 2.0, 2.5 }, h = 1, j = 'PLD:33 BLU:33 RUN:33 WAR:34 RDM:34 DRK:34 COR:34 BRD:35 SAM:35 NIN:35 DRG:35 THF:37 RNG:37 DNC:37 BST:40' },
    ['Seraph Blade']     = { w = 'Sword', c = 'M', s = { str = .30, mnd = .30 }, f = { 1.0, 2.5, 3.0 }, h = 1, j = 'PLD:41 BLU:41 RUN:41 WAR:43 RDM:43 DRK:43 COR:43 BRD:44 SAM:44 NIN:44 DRG:44 THF:46 RNG:46 DNC:46 BST:50' },
    ['Circle Blade']     = { w = 'Sword', c = 'P', s = { str = 1.0 }, f = 1.0, h = 1, j = 'PLD:49 BLU:49 RUN:49 WAR:51 RDM:51 DRK:51 COR:51 BRD:52 SAM:52 NIN:52 DRG:52 THF:53 RNG:53 DNC:53 BST:56' },
    ['Spirits Within']   = { w = 'Sword', c = 'B', s = {}, f = 0, h = 1, j = 'PLD:55 BLU:55 RUN:55 WAR:56 RDM:56 DRK:56 COR:56 BRD:57 SAM:57 NIN:57 DRG:57 THF:59 RNG:59 DNC:59 BST:63' },
    ['Vorpal Blade']     = { w = 'Sword', c = 'P', s = { str = .30 }, f = 1.0, h = 4, crit = { 10, 30, 50 }, j = 'PLD:60 BLU:60 RUN:60 WAR:62 RDM:62 DRK:62 COR:62 SAM:64 BRD:65 NIN:65 DRG:65 THF:70 RNG:70 DNC:70 BST:75' },
    ['Swift Blade']      = { w = 'Sword', c = 'P', s = { str = .30, mnd = .30 }, f = 1.5, h = 3, acc = { 30, 60, 90 }, j = 'PLD:65 RUN:66 WAR:72 RDM:72 BRD:72 DRG:72 COR:72 DNC:72' },
    ['Savage Blade']     = { w = 'Sword', c = 'P', s = { str = .80, mnd = .80 }, f = { 4.0, 4.25, 4.5 }, h = 2, j = 'PLD:68 BLU:68 RUN:70 WAR:73 RDM:73 DRK:75 COR:75' },
    ['Sanguine Blade']   = { w = 'Sword', c = 'M', s = { mnd = .50, str = .30 }, f = 2.75, h = 1, j = '' },
    ['Requiescat']       = { w = 'Sword', c = 'P', s = { mnd = .85 }, f = 6.0, h = 5, a = 1.75, ae = true, j = 'WAR:75 RDM:75 PLD:75 DRK:75 SAM:75 BRD:75 BLU:75 COR:75 RUN:75' },
    ['Knights of Round'] = { w = 'Sword', c = 'P', s = { str = .65, mnd = .65 }, f = 3.0, h = 1, j = 'RDM:75 PLD:75' },
    ['Chant du Cygne']   = { w = 'Sword', c = 'P', s = { dex = .60 }, f = 2.25, h = 3, crit = { 15, 25, 40 }, j = 'RDM:85 PLD:85 BLU:85' },   -- empyrean (LSB, not on the CatsEyeXI page)
    ['Death Blossom']    = { w = 'Sword', c = 'P', s = { mnd = .85, str = .50 }, f = 4.0, h = 3, j = 'RDM:75' },
    ['Atonement']        = { w = 'Sword', c = 'B', s = {}, f = 0, h = 2, j = 'PLD:75' },
    ['Expiacion']        = { w = 'Sword', c = 'P', s = { str = .95, int = .95, dex = .20 }, f = { 5.5, 5.75, 6.0 }, h = 2, j = 'BLU:75' },
    ['Uriel Blade']      = { w = 'Sword', c = 'M', s = { str = .32, mnd = .32 }, f = { 4.5, 6.0, 7.5 }, h = 1, j = 'WAR:73 RDM:73 PLD:73 DRK:73 BLU:73 COR:73 RUN:73' },
    ['Glory Slash']      = { w = 'Sword', c = 'P', s = { str = .30 }, f = { 3.0, 3.5, 4.0 }, h = 1, j = 'WAR:73 RDM:73 THF:73 PLD:73 DRK:73 BST:73 BRD:73 RNG:73 SAM:73 NIN:73 DRG:73 BLU:73 COR:73 DNC:73 RUN:73' },

    -- Great Sword
    ['Hard Slash']      = { w = 'Great Sword', c = 'P', s = { str = .30 }, f = { 1.5, 1.75, 2.0 }, h = 1, j = 'WAR:1 PLD:1 DRK:1 RUN:1' },
    ['Power Slash']     = { w = 'Great Sword', c = 'P', s = { str = .20, vit = .20 }, f = 1.0, h = 1, crit = { 20, 40, 60 }, j = 'DRK:9 RUN:9 WAR:10 PLD:10' },
    ['Frostbite']       = { w = 'Great Sword', c = 'M', s = { str = .40, int = .40 }, f = { 2.0, 2.5, 3.0 }, h = 1, a = 1.8, j = 'DRK:23 RUN:23 WAR:24 PLD:24' },
    ['Freezebite']      = { w = 'Great Sword', c = 'M', s = { str = .50, int = .50 }, f = { 2.0, 2.5, 3.0 }, h = 1, a = 1.8, j = 'DRK:33 RUN:33 WAR:34 PLD:34' },
    ['Shockwave']       = { w = 'Great Sword', c = 'P', s = { str = .30, mnd = .30 }, f = 1.0, h = 1, j = 'DRK:49 RUN:49 WAR:51 PLD:51' },
    ['Crescent Moon']   = { w = 'Great Sword', c = 'P', s = { str = .35 }, f = { 1.0, 1.75, 2.5 }, h = 1, j = 'DRK:55 RUN:55 WAR:56 PLD:56' },
    ['Sickle Moon']     = { w = 'Great Sword', c = 'P', s = { str = .20, agi = .20 }, f = { 1.5, 2.0, 2.75 }, h = 2, j = 'DRK:60 RUN:60 PLD:62' },
    ['Spinning Slash']  = { w = 'Great Sword', c = 'P', s = { str = .30, int = .30 }, f = { 2.5, 3.0, 3.5 }, h = 1, a = 1.5, j = 'RUN:65 DRK:66 PLD:69 WAR:72' },
    ['Ground Strike']   = { w = 'Great Sword', c = 'P', s = { str = .80, int = .80 }, f = { 1.5, 3.0, 5.0 }, h = 1, a = 1.75, j = 'RUN:70 DRK:72 WAR:74 PLD:75' },
    ['Herculean Slash'] = { w = 'Great Sword', c = 'M', s = { vit = .95 }, f = 3.5, h = 1, j = '' },
    ['Resolution']      = { w = 'Great Sword', c = 'P', s = { str = .75 }, f = 2.0, h = 5, a = 0.85, r = true, ae = true, j = 'WAR:75 PLD:75 DRK:75 RUN:75' },
    ['Scourge']         = { w = 'Great Sword', c = 'P', s = { str = .50, vit = .50 }, f = 3.5, h = 1, a = 1.75, j = 'WAR:75 PLD:75 DRK:75' },
    ['Torcleaver']      = { w = 'Great Sword', c = 'P', s = { vit = .60 }, f = { 4.75, 5.75, 6.5 }, h = 1, j = 'PLD:85 DRK:85' },   -- empyrean (LSB, not on the CatsEyeXI page)
    ['Dimidiation']     = { w = 'Great Sword', c = 'P', s = { dex = .95 }, f = { 5.30, 5.45, 5.60 }, h = 2, a = 1.5, j = 'RUN:75' },

    -- Axe
    ['Raging Axe']    = { w = 'Axe', c = 'P', s = { str = .30 }, f = { 1.0, 1.5, 2.0 }, h = 2, j = 'WAR:1 DRK:1 BST:1 RNG:1 RUN:1' },
    ['Smash Axe']     = { w = 'Axe', c = 'P', s = { str = 1.0 }, f = 1.0, h = 1, j = 'WAR:13 BST:13 DRK:14 RNG:14 RUN:14' },
    ['Gale Axe']      = { w = 'Axe', c = 'P', s = { str = .30 }, f = 1.0, h = 1, j = 'WAR:23 BST:23 DRK:24 RNG:24 RUN:24' },
    ['Avalanche Axe'] = { w = 'Axe', c = 'P', s = { str = .30 }, f = { 1.5, 2.0, 2.5 }, h = 1, j = 'WAR:33 BST:33 DRK:34 RNG:34 RUN:34' },
    ['Spinning Axe']  = { w = 'Axe', c = 'P', s = { str = .35 }, f = { 2.0, 2.5, 3.0 }, h = 1, j = 'WAR:49 BST:49 DRK:51 RNG:51 RUN:51' },
    ['Rampage']       = { w = 'Axe', c = 'P', s = { str = .30 }, f = 0.5, h = 5, crit = { 10, 30, 50 }, j = 'WAR:55 BST:55 DRK:56 RNG:56 RUN:56' },
    ['Calamity']      = { w = 'Axe', c = 'P', s = { str = .50, vit = .50 }, f = { 1.0, 1.5, 4.0 }, h = 1, j = 'WAR:60 BST:60' },
    ['Mistral Axe']   = { w = 'Axe', c = 'P', s = { str = .50 }, f = { 2.5, 3.0, 3.5 }, h = 1, j = 'WAR:66 BST:66 DRK:72 RUN:72' },
    ['Decimation']    = { w = 'Axe', c = 'P', s = { str = .50 }, f = 2.25, h = 3, acc = { 30, 60, 90 }, j = 'WAR:70 BST:70 DRK:75 RNG:75 RUN:75' },
    ['Bora Axe']      = { w = 'Axe', c = 'P', s = { dex = 1.0 }, f = 1.0, h = 1, j = '' },
    ['Ruinator']      = { w = 'Axe', c = 'P', s = { str = .75 }, f = 5.0, h = 4, a = 2.1, acc = { 30, 60, 90 }, ae = true, j = 'WAR:75 DRK:75 BST:75 RNG:75 RUN:75' },
    ['Onslaught']     = { w = 'Axe', c = 'P', s = { dex = .90 }, f = 5.75, h = 1, a = 1.75, j = 'BST:75' },
    ['Cloudsplitter'] = { w = 'Axe', c = 'M', s = { str = .40, mnd = .40 }, f = { 3.75, 5.0, 6.0 }, h = 1, j = 'WAR:85 BST:85' },   -- empyrean (LSB, not on the CatsEyeXI page)
    ['Primal Rend']   = { w = 'Axe', c = 'M', s = { chr = .70, dex = .70 }, f = { 4.75, 4.85, 4.95 }, h = 1, j = 'BST:75' },

    -- Great Axe
    ['Shield Break']     = { w = 'Great Axe', c = 'P', s = { str = .20, vit = .20 }, f = 1.0, h = 1, j = 'WAR:1 DRK:3 RUN:3' },
    ['Iron Tempest']     = { w = 'Great Axe', c = 'P', s = { str = .30 }, f = 1.0, h = 1, atkp = { 0, 100, 250 }, j = 'WAR:13 DRK:14 RUN:14' },
    ['Sturmwind']        = { w = 'Great Axe', c = 'P', s = { str = .30 }, f = 1.0, h = 2, atkp = { 0, 100, 250 }, j = 'WAR:23 DRK:24 RUN:24' },
    ['Armor Break']      = { w = 'Great Axe', c = 'P', s = { str = .20, vit = .20 }, f = 1.0, h = 1, j = 'WAR:33 DRK:34 RUN:34' },
    ['Keen Edge']        = { w = 'Great Axe', c = 'P', s = { str = .35 }, f = 1.0, h = 1, j = 'WAR:49 DRK:51 RUN:51' },
    ['Weapon Break']     = { w = 'Great Axe', c = 'P', s = { str = .32, vit = .32 }, f = 1.0, h = 1, j = 'WAR:55 DRK:56 RUN:56' },
    ['Raging Rush']      = { w = 'Great Axe', c = 'P', s = { str = .50 }, f = 1.0, h = 3, crit = { 10, 30, 50 }, j = 'WAR:60' },
    ['Full Break']       = { w = 'Great Axe', c = 'P', s = { str = .50, vit = .50 }, f = 1.0, h = 1, j = 'WAR:65' },
    ['Steel Cyclone']    = { w = 'Great Axe', c = 'P', s = { str = .60, vit = .60 }, f = { 1.5, 1.75, 3.0 }, h = 1, a = 1.66, j = 'WAR:68 RUN:73 DRK:75' },
    ['Fell Cleave']      = { w = 'Great Axe', c = 'P', s = { str = .60 }, f = 2.5, h = 1, j = '' },
    ['Upheaval']         = { w = 'Great Axe', c = 'P', s = { vit = .75, str = .75 }, f = 4.7, h = 4, ae = true, j = 'WAR:75 DRK:75 RUN:75' },
    ['Metatron Torment'] = { w = 'Great Axe', c = 'P', s = { str = .80 }, f = 3.75, h = 1, a = 1.75, j = 'WAR:75' },
    ["Ukko's Fury"]     = { w = 'Great Axe', c = 'P', s = { str = .60 }, f = 2.0, h = 2, crit = { 20, 35, 55 }, j = 'WAR:85' },   -- empyrean (LSB, not on the CatsEyeXI page)
    ["King's Justice"]   = { w = 'Great Axe', c = 'P', s = { str = .70 }, f = { 2.50, 3.75, 5.00 }, h = 3, j = 'WAR:75' },

    -- Scythe
    ['Slice']            = { w = 'Scythe', c = 'P', s = { str = .30 }, f = { 1.5, 1.75, 2.0 }, h = 1, j = 'DRK:1 WAR:3 BST:3 BLM:4' },
    ['Dark Harvest']     = { w = 'Scythe', c = 'M', s = { str = .20, int = .20 }, f = { 1.0, 2.0, 2.5 }, h = 1, j = 'DRK:9 WAR:10 BST:10 BLM:12' },
    ['Shadow of Death']  = { w = 'Scythe', c = 'M', s = { str = .60, int = .60 }, f = { 2.50, 2.75, 3.00 }, h = 1, a = 1.5, j = 'DRK:23 WAR:24 BST:24 BLM:28' },
    ['Nightmare Scythe'] = { w = 'Scythe', c = 'P', s = { str = .30, mnd = .30 }, f = 1.0, h = 1, j = 'DRK:33 WAR:34 BST:34 BLM:40' },
    ['Spinning Scythe']  = { w = 'Scythe', c = 'P', s = { str = .30 }, f = 1.0, h = 1, j = 'DRK:41 WAR:43 BST:43 BLM:50' },
    ['Vorpal Scythe']    = { w = 'Scythe', c = 'P', s = { str = .35 }, f = 1.0, h = 1, j = 'DRK:49 WAR:51 BST:51 BLM:56' },
    ['Guillotine']       = { w = 'Scythe', c = 'P', s = { mnd = .25, str = .25 }, f = 0.875, h = 4, j = 'DRK:60' },
    ['Cross Reaper']     = { w = 'Scythe', c = 'P', s = { str = .50, mnd = .50 }, f = { 2.0, 4.0, 7.0 }, h = 2, j = 'DRK:65 WAR:72 BLM:72 BST:72' },
    ['Spiral Hell']      = { w = 'Scythe', c = 'P', s = { str = .65, int = .65 }, f = { 1.375, 2.75, 4.75 }, h = 1, j = 'DRK:68 WAR:72 BST:75' },
    ['Infernal Scythe']  = { w = 'Scythe', c = 'M', s = { int = .70, str = .30 }, f = 3.5, h = 1, j = '' },
    ['Entropy']          = { w = 'Scythe', c = 'P', s = { int = .95, str = .25 }, f = 5.5, h = 4, ae = true, j = 'WAR:75 BLM:75 DRK:75 BST:75' },
    ['Catastrophe']      = { w = 'Scythe', c = 'P', s = { str = .60, int = .60 }, f = 2.75, h = 1, a = 1.5, j = 'DRK:75' },
    ['Quietus']          = { w = 'Scythe', c = 'P', s = { str = .40, mnd = .40 }, f = 3.0, h = 1, ign = { 12.5, 37.5, 50 }, j = 'DRK:85' },   -- empyrean (LSB, not on the CatsEyeXI page)
    ['Insurgency']       = { w = 'Scythe', c = 'P', s = { str = .30, int = .30 }, f = { 3.0, 4.5, 6.0 }, h = 4, a = 1.25, j = 'DRK:75' },

    -- Polearm
    ['Double Thrust']   = { w = 'Polearm', c = 'P', s = { str = .30 }, f = { 1.0, 1.5, 2.0 }, h = 2, j = 'DRG:1 WAR:3 SAM:3 PLD:4' },
    ['Thunder Thrust']  = { w = 'Polearm', c = 'M', s = { str = .20, int = .20 }, f = { 1.5, 2.0, 2.5 }, h = 1, j = 'DRG:9 WAR:10 SAM:10 PLD:12' },
    ['Raiden Thrust']   = { w = 'Polearm', c = 'M', s = { str = .30, int = .30 }, f = { 1.0, 2.0, 3.0 }, h = 1, j = 'DRG:23 WAR:24 SAM:24 PLD:28' },
    ['Leg Sweep']       = { w = 'Polearm', c = 'P', s = { str = .30 }, f = 1.0, h = 1, j = 'DRG:33 WAR:34 SAM:34 PLD:40' },
    ['Penta Thrust']    = { w = 'Polearm', c = 'P', s = { str = .20, dex = .20 }, f = 1.0, h = 5, a = 0.875, acc = { 0, 30, 60 }, j = 'DRG:49 WAR:51 SAM:51 PLD:56' },
    ['Vorpal Thrust']   = { w = 'Polearm', c = 'P', s = { str = .20, agi = .20 }, f = 1.0, h = 1, crit = { 30, 60, 90 }, j = 'DRG:55 WAR:56 SAM:56 PLD:63' },
    ['Skewer']          = { w = 'Polearm', c = 'P', s = { str = .35 }, f = 1.0, h = 3, crit = { 10, 30, 50 }, j = 'DRG:60' },
    ['Wheeling Thrust'] = { w = 'Polearm', c = 'P', s = { str = .50 }, f = 1.75, h = 1, j = 'DRG:65 WAR:72 PLD:72 SAM:72' },
    ['Impulse Drive']   = { w = 'Polearm', c = 'P', s = { str = .75 }, f = { 2.50, 2.75, 3.00 }, h = 2, j = 'DRG:65 WAR:75 SAM:75' },
    ['Sonic Thrust']    = { w = 'Polearm', c = 'P', s = { str = .30, dex = .30 }, f = { 3.0, 3.25, 3.5 }, h = 1, j = '' },
    ['Stardiver']       = { w = 'Polearm', c = 'P', s = { str = .75 }, f = 1.92, h = 4, r = true, ae = true, j = 'WAR:75 SAM:75 DRG:75' },
    ['Geirskogul']      = { w = 'Polearm', c = 'P', s = { dex = .80, agi = .40 }, f = 3.0, h = 1, a = 1.5, j = 'DRG:75' },
    ["Camlann's Torment"] = { w = 'Polearm', c = 'P', s = { vit = .60 }, f = 3.0, h = 1, ign = { 12.5, 37.5, 50 }, j = 'DRG:85' },   -- empyrean (LSB, not on the CatsEyeXI page)
    ['Drakesbane']      = { w = 'Polearm', c = 'P', s = { str = .60 }, f = 1.5, h = 4, a = 1.125, crit = { 10, 30, 50 }, j = 'DRG:75' },

    -- Katana
    ['Blade: Rin']   = { w = 'Katana', c = 'P', s = { str = .20, dex = .20 }, f = 1.0, h = 1, crit = { 30, 60, 90 }, j = 'NIN:1' },
    ['Blade: Retsu'] = { w = 'Katana', c = 'P', s = { dex = .20, str = .20 }, f = 1.0, h = 2, j = 'NIN:9' },
    ['Blade: Teki']  = { w = 'Katana', c = 'H', s = { str = .20, int = .20 }, f = { 0.50, 0.75, 1.00 }, h = 1, j = 'NIN:23' },
    ['Blade: To']    = { w = 'Katana', c = 'H', s = { str = .30, int = .30 }, f = { 0.50, 0.75, 1.00 }, h = 1, j = 'NIN:33' },
    ['Blade: Chi']   = { w = 'Katana', c = 'H', s = { str = .20, int = .20 }, f = { 0.50, 0.75, 1.00 }, h = 2, j = 'NIN:49' },
    ['Blade: Ei']    = { w = 'Katana', c = 'M', s = { str = .30, int = .30 }, f = { 1.0, 1.5, 2.0 }, h = 1, j = 'NIN:55' },
    ['Blade: Jin']   = { w = 'Katana', c = 'P', s = { str = .50, dex = .50 }, f = 1.0, h = 3, crit = { 10, 30, 50 }, j = 'NIN:60' },
    ['Blade: Ten']   = { w = 'Katana', c = 'P', s = { str = .50, dex = .50 }, f = { 3.00, 3.25, 3.75 }, h = 1, j = 'NIN:66' },
    ['Blade: Ku']    = { w = 'Katana', c = 'P', s = { str = .50, dex = .50 }, f = { 1.75, 2.0, 2.25 }, h = 5, acc = { 30, 60, 90 }, j = 'NIN:72' },
    ['Blade: Yu']    = { w = 'Katana', c = 'M', s = { dex = .60, int = .60 }, f = 3.0, h = 1, j = '' },
    ['Blade: Shun']  = { w = 'Katana', c = 'P', s = { dex = .85 }, f = 2.0, h = 5, r = true, ae = true, atkp = { 25, 75, 100 }, j = 'NIN:75' },
    ['Blade: Hi']     = { w = 'Katana', c = 'P', s = { agi = .60 }, f = 4.0, h = 1, crit = { 15, 20, 25 }, j = 'NIN:85' },   -- empyrean (LSB, not on the CatsEyeXI page)
    ['Blade: Metsu'] = { w = 'Katana', c = 'P', s = { dex = .85 }, f = 5.75, h = 1, a = 1.5, j = 'NIN:75' },
    ['Blade: Kamu']  = { w = 'Katana', c = 'P', s = { str = .80, int = .80 }, f = 4.5, h = 1, a = 1.3, j = 'NIN:75' },

    -- Great Katana
    ['Tachi: Enpi']     = { w = 'Great Katana', c = 'P', s = { str = .30 }, f = { 1.0, 1.5, 2.0 }, h = 2, j = 'SAM:1 NIN:3' },
    ['Tachi: Hobaku']   = { w = 'Great Katana', c = 'P', s = { str = .30 }, f = 1.0, h = 1, j = 'SAM:9 NIN:10' },
    ['Tachi: Goten']    = { w = 'Great Katana', c = 'H', s = { str = .30 }, f = 1.0, h = 1, j = 'SAM:23 NIN:25' },
    ['Tachi: Kagero']   = { w = 'Great Katana', c = 'H', s = { str = .50 }, f = 1.0, h = 1, j = 'SAM:33 NIN:35' },
    ['Tachi: Jinpu']    = { w = 'Great Katana', c = 'H', s = { str = .40 }, f = 1.0, h = 2, j = 'SAM:49 NIN:52' },
    ['Tachi: Koki']     = { w = 'Great Katana', c = 'H', s = { str = .50, mnd = .30 }, f = { 0.50, 0.75, 1.00 }, h = 1, j = 'SAM:55 NIN:57' },
    ['Tachi: Yukikaze'] = { w = 'Great Katana', c = 'P', s = { str = .75 }, f = { 1.5625, 1.88, 2.5 }, h = 1, a = 1.33, j = 'SAM:60' },
    ['Tachi: Gekko']    = { w = 'Great Katana', c = 'P', s = { str = .95 }, f = { 1.5625, 1.88, 2.5 }, h = 1, a = 2.0, j = 'SAM:65' },
    ['Tachi: Kasha']    = { w = 'Great Katana', c = 'P', s = { str = .85 }, f = { 1.5625, 1.88, 2.5 }, h = 1, a = 1.33, j = 'SAM:71' },
    ['Tachi: Ageha']    = { w = 'Great Katana', c = 'P', s = { chr = .95, str = .30 }, f = 2.8, h = 1, j = '' },
    ['Tachi: Shoha']    = { w = 'Great Katana', c = 'P', s = { str = .75 }, f = 5.1, h = 2, a = 1.75, ae = true, j = 'SAM:75' },
    ['Tachi: Kaiten']   = { w = 'Great Katana', c = 'P', s = { str = .80 }, f = 4.75, h = 1, a = 1.75, j = 'SAM:75' },
    ['Tachi: Fudo']     = { w = 'Great Katana', c = 'P', s = { str = .60 }, f = { 3.5, 4.25, 5.5 }, h = 1, j = 'SAM:85' },   -- empyrean (LSB, not on the CatsEyeXI page)
    ['Tachi: Rana']     = { w = 'Great Katana', c = 'P', s = { str = .90 }, f = 5.25, h = 3, acc = { 0, 30, 60 }, j = 'SAM:75' },

    -- Staff
    ['Heavy Swing']      = { w = 'Staff', c = 'P', s = { str = .30 }, f = { 1.00, 1.25, 2.25 }, h = 1, j = 'WAR:1 MNK:1 WHM:1 BLM:1 PLD:1 BRD:1 DRG:1 SMN:1 SCH:1 GEO:1' },
    ['Rock Crusher']     = { w = 'Staff', c = 'M', s = { str = .20, int = .20 }, f = { 1.0, 2.0, 2.5 }, h = 1, j = 'PLD:13 WAR:14 MNK:14 WHM:14 BLM:14 BRD:14 DRG:14 SMN:14 SCH:14 GEO:14' },
    ['Earth Crusher']    = { w = 'Staff', c = 'M', s = { str = .30, int = .30 }, f = { 1.0, 2.3125, 3.625 }, h = 1, j = 'PLD:23 WAR:24 MNK:24 BLM:24 DRG:24 SMN:24 WHM:25 BRD:25 SCH:25 GEO:25' },
    ['Starburst']        = { w = 'Staff', c = 'M', s = {}, f = { 1.0, 2.0, 2.5 }, h = 1, j = 'PLD:33 WAR:34 MNK:34 BLM:34 DRG:34 SMN:34 WHM:35 BRD:35 SCH:35 GEO:35' },
    ['Sunburst']         = { w = 'Staff', c = 'M', s = { str = .40, mnd = .40 }, f = { 1.0, 2.5, 4.0 }, h = 1, j = 'PLD:49 WAR:51 MNK:51 BLM:51 DRG:51 SMN:51 WHM:52 BRD:52 SCH:52 GEO:52' },
    ['Shell Crusher']    = { w = 'Staff', c = 'P', s = { str = .35 }, f = 1.0, h = 1, j = 'PLD:55 WAR:56 MNK:56 BLM:56 DRG:56 SMN:56 WHM:57 BRD:57 SCH:57 GEO:57' },
    ['Full Swing']       = { w = 'Staff', c = 'P', s = { str = .50 }, f = { 1.0, 3.0, 5.0 }, h = 1, j = 'PLD:60 WAR:62 MNK:62 BLM:62 DRG:62 SMN:62 WHM:64 BRD:64 SCH:64 GEO:64' },
    ['Spirit Taker']     = { w = 'Staff', c = 'P', s = { int = .50, mnd = .50 }, f = { 1.0, 1.5, 2.0 }, h = 1, j = 'PLD:63 WAR:66 MNK:66 SMN:66 BLM:68 DRG:68 WHM:70 BRD:70 SCH:70 GEO:70' },
    ['Retribution']      = { w = 'Staff', c = 'P', s = { mnd = .90, str = .90 }, f = { 2.0, 2.5, 3.0 }, h = 1, a = 1.5, j = 'PLD:67 WAR:71 MNK:71 SMN:71 BLM:73 DRG:73 WHM:75 BRD:75 SCH:75 GEO:75' },
    ['Cataclysm']        = { w = 'Staff', c = 'M', s = { str = .30, mnd = .30 }, f = 3.0, h = 1, j = '' },
    ['Shattersoul']      = { w = 'Staff', c = 'P', s = { int = .95 }, f = 5.5, h = 3, a = 2.0, ae = true, j = 'WAR:75 MNK:75 WHM:75 BLM:75 PLD:75 BRD:75 DRG:75 SMN:75 SCH:75 GEO:75' },
    ['Gate of Tartarus'] = { w = 'Staff', c = 'P', s = { chr = .90 }, f = 3.0, h = 1, a = 1.75, j = 'BLM:75 SMN:75' },
    ['Myrkr']            = { w = 'Staff', c = 'N', s = {}, f = 0, h = 1, j = 'BLM:85 SMN:85 SCH:85' },   -- restores MP, no damage
    ['Garland of Bliss'] = { w = 'Staff', c = 'M', s = { mnd = .85, str = .30 }, f = 2.25, h = 1, j = 'SMN:75' },
    ['Omniscience']      = { w = 'Staff', c = 'M', s = { mnd = .85 }, f = 2.25, h = 1, j = 'SCH:75' },
    ['Vidohunir']        = { w = 'Staff', c = 'M', s = { int = .85 }, f = 1.75, h = 1, j = 'BLM:75' },

    -- Club
    ['Shining Strike'] = { w = 'Club', c = 'M', s = { str = .20, mnd = .20 }, f = { 1.0, 1.75, 2.5 }, h = 1, j = 'PLD:1 WAR:3 MNK:3 WHM:3 BLM:3 DRK:3 SMN:3 BLU:3 SCH:3 RUN:3 GEO:3 RDM:4 THF:4 BST:4 BRD:4 SAM:4 NIN:4 DRG:4 PUP:4' },
    ['Seraph Strike']  = { w = 'Club', c = 'M', s = { str = .30, mnd = .30 }, f = { 1.0, 2.0, 3.0 }, h = 1, j = 'PLD:13 WAR:14 MNK:14 WHM:14 BLM:14 DRK:14 SMN:14 BLU:14 SCH:14 GEO:14 RUN:14 RDM:15 BST:15 BRD:15 PUP:15 THF:16 RNG:16 SAM:16 NIN:16 DRG:16' },
    ['Brainshaker']    = { w = 'Club', c = 'P', s = { str = .30 }, f = 1.0, h = 1, j = 'PLD:23 WAR:24 WHM:24 BLU:24 GEO:24 MNK:25 BLM:25 DRK:25 SMN:25 SCH:25 RUN:25 RDM:26 BST:26 BRD:26 PUP:26 THF:28 SAM:28 NIN:28 DRG:28' },
    ['Starlight']      = { w = 'Club', c = 'N', s = {}, f = 0, h = 1, j = 'PLD:33 WAR:34 WHM:34 BLU:34 GEO:34 MNK:35 BLM:35 DRK:35 SMN:35 SCH:35 RUN:35 RDM:37 BST:37 BRD:37 PUP:37 THF:40 SAM:40 NIN:40 DRG:40' },
    ['Moonlight']      = { w = 'Club', c = 'N', s = {}, f = 0, h = 1, j = 'PLD:41 WAR:43 WHM:43 BLU:43 GEO:43 MNK:44 BLM:44 DRK:44 SMN:44 SCH:44 RUN:44 RDM:46 BST:46 BRD:46 PUP:46 THF:50 RNG:50 SAM:50 NIN:50 DRG:50' },
    ['Skullbreaker']   = { w = 'Club', c = 'P', s = { str = .30 }, f = 1.0, h = 1, j = 'PLD:49 WAR:51 WHM:51 BLU:51 GEO:51 MNK:52 BLM:52 DRK:52 SMN:52 SCH:52 RUN:52 RDM:53 BST:53 BRD:53 PUP:53 THF:56 SAM:56 NIN:56 DRG:56' },
    ['True Strike']    = { w = 'Club', c = 'P', s = { str = 1.0 }, f = 1.0, h = 1, a = 2.0, acc = { -50, -50, -50 }, j = 'PLD:55 WAR:56 WHM:56 BLU:56 GEO:56 MNK:57 BLM:57 DRK:57 SMN:57 SCH:57 RUN:57 RDM:59 BST:59 BRD:59 PUP:59 THF:63 SAM:63 NIN:63 DRG:63' },
    ['Judgment']       = { w = 'Club', c = 'P', s = { str = .32, mnd = .32 }, f = { 2.0, 2.5, 4.0 }, h = 1, j = 'PLD:60 WAR:62 WHM:62 BLU:62 GEO:62 MNK:64 BLM:64 SMN:64 SCH:64 RUN:64 DRK:65 RDM:70 BST:70 BRD:70 PUP:70 THF:75 RNG:75 SAM:75 NIN:75 DRG:75' },
    ['Hexa Strike']    = { w = 'Club', c = 'P', s = { str = .20, mnd = .20 }, f = 1.0, h = 6, crit = { 10, 30, 50 }, j = 'WHM:67 GEO:67 WAR:72 PLD:72' },
    ['Black Halo']     = { w = 'Club', c = 'P', s = { mnd = .75, str = .75 }, f = { 3.25, 3.30, 3.35 }, h = 2, a = 1.5, j = 'PLD:67 WHM:70 GEO:70 WAR:73 BLU:73 MNK:75 BLM:75 SMN:75' },
    ['Flash Nova']     = { w = 'Club', c = 'M', s = { str = .50, mnd = .50 }, f = 3.0, h = 1, j = '' },
    ['Realmrazer']     = { w = 'Club', c = 'P', s = { mnd = .85 }, f = 6.0, h = 7, a = 1.5, acc = { 0, 30, 60 }, ae = true, j = 'WAR:75 MNK:75 WHM:75 BLM:75 PLD:75 SMN:75 BLU:75 SCH:75 GEO:75' },
    ['Randgrith']      = { w = 'Club', c = 'P', s = { str = .85, mnd = .85 }, f = 5.5, h = 1, a = 1.25, j = 'WHM:75' },
    ['Mystic Boon']    = { w = 'Club', c = 'P', s = { mnd = .95, str = .95 }, f = { 5.5, 5.6, 5.7 }, h = 1, j = 'WHM:75' },
    ['Exudation']      = { w = 'Club', c = 'P', s = { int = .95, mnd = .95 }, f = { 5.5, 5.6, 5.7 }, h = 1, j = 'GEO:75' },
    ['Dagan']           = { w = 'Club', c = 'N', s = {}, f = 0, h = 1, j = 'WHM:85' },   -- restores HP / MP, no damage

    -- Archery (ranged)
    ['Flaming Arrow']   = { w = 'Archery', c = 'H', s = { agi = .25, str = .20 }, f = { 1.25, 1.50, 1.75 }, h = 1, j = 'THF:1 RNG:1 SAM:1 WAR:2 RDM:2 NIN:2' },
    ['Piercing Arrow']  = { w = 'Archery', c = 'P', s = { agi = .25, str = .16 }, f = 1.0, h = 1, j = 'RNG:13 THF:14 SAM:14 WAR:15 RDM:15 NIN:16' },
    ['Dulling Arrow']   = { w = 'Archery', c = 'P', s = { agi = .25, str = .16 }, f = 1.0, h = 1, crit = { 10, 30, 50 }, j = 'RNG:26 THF:28 SAM:28 WAR:30 RDM:30 NIN:32' },
    ['Sidewinder']      = { w = 'Archery', c = 'P', s = { agi = .25, str = .16 }, f = 5.0, h = 1, j = 'RNG:55 THF:57 SAM:57 WAR:59 RDM:59 NIN:63' },
    ['Blast Arrow']     = { w = 'Archery', c = 'P', s = { agi = .35, str = .20 }, f = 2.0, h = 1, j = 'RNG:60' },
    ['Arching Arrow']   = { w = 'Archery', c = 'P', s = { agi = .50, str = .20 }, f = 3.5, h = 1, crit = { 10, 30, 50 }, j = 'RNG:66 WAR:72 RDM:72 THF:72 PLD:72 DRK:72 BST:72 SAM:72 NIN:72' },
    ['Empyreal Arrow']  = { w = 'Archery', c = 'P', s = { agi = .60, str = .60 }, f = { 3.10, 3.15, 3.20 }, h = 1, a = 2.0, j = 'RNG:72' },
    ['Refulgent Arrow'] = { w = 'Archery', c = 'P', s = { str = .95 }, f = { 3.0, 4.25, 5.0 }, h = 2, j = '' },
    ['Apex Arrow']      = { w = 'Archery', c = 'P', s = { agi = .95 }, f = 5.65, h = 1, ae = true, j = 'RNG:75 SAM:75' },
    ['Namas Arrow']     = { w = 'Archery', c = 'P', s = { str = .50, agi = .50 }, f = 2.75, h = 1, a = 1.5, j = 'RNG:75 SAM:75' },
    ["Jishnu's Radiance"] = { w = 'Archery', c = 'P', s = { dex = .60 }, f = 1.75, h = 3, r = true, crit = { 15, 20, 25 }, j = 'RNG:85' },   -- LSB: fTP on every hit

    -- Marksmanship (ranged)
    ['Hot Shot']      = { w = 'Marksmanship', c = 'H', s = { agi = .25, str = .20 }, f = { 1.25, 1.50, 1.75 }, h = 1, j = 'THF:1 RNG:1 NIN:1 COR:1 WAR:2 DRK:2' },
    ['Split Shot']    = { w = 'Marksmanship', c = 'P', s = { agi = .30 }, f = 1.0, h = 1, j = 'RNG:13 THF:14 NIN:14 COR:14 WAR:15 DRK:16' },
    ['Sniper Shot']   = { w = 'Marksmanship', c = 'P', s = { agi = .30 }, f = 1.0, h = 1, j = 'RNG:26 COR:27 THF:28 NIN:28 WAR:30 DRK:32' },
    ['Slug Shot']     = { w = 'Marksmanship', c = 'P', s = { agi = .30 }, f = 5.0, h = 1, j = 'RNG:55 COR:56 THF:57 NIN:57 WAR:59 DRK:63' },
    ['Blast Shot']    = { w = 'Marksmanship', c = 'P', s = { agi = .55 }, f = 2.0, h = 1, j = 'RNG:60' },
    ['Heavy Shot']    = { w = 'Marksmanship', c = 'P', s = { agi = .70 }, f = 3.5, h = 1, crit = { 10, 30, 50 }, j = 'RNG:66 WAR:72 THF:72 DRK:72' },
    ['Detonator']     = { w = 'Marksmanship', c = 'P', s = { agi = .60 }, f = { 1.5, 2.0, 2.5 }, h = 1, a = 2.0, j = 'RNG:72 COR:75' },
    ['Numbing Shot']  = { w = 'Marksmanship', c = 'P', s = { agi = .80 }, f = 3.0, h = 1, j = '' },
    ['Last Stand']    = { w = 'Marksmanship', c = 'P', s = { agi = .87 }, f = { 3.25, 3.50, 4.00 }, h = 2, r = true, ae = true, j = 'THF:75 RNG:75 COR:75' },
    ['Coronach']      = { w = 'Marksmanship', c = 'P', s = { dex = .50, agi = .50 }, f = 3.0, h = 1, a = 1.5, j = 'RNG:75' },
    ['Wildfire']      = { w = 'Marksmanship', c = 'M', s = { agi = .60 }, f = 5.5, h = 1, j = 'RNG:85 COR:85' },   -- empyrean (LSB, not on the CatsEyeXI page)
    ['Trueflight']    = { w = 'Marksmanship', c = 'M', s = { agi = .95 }, f = { 5.50, 6.75, 8.00 }, h = 1, j = 'RNG:75' },
    ['Leaden Salute'] = { w = 'Marksmanship', c = 'M', s = { agi = .95 }, f = { 4.5, 4.8, 5.1 }, h = 1, j = 'COR:75' },
};

-- Ashita item resource .Skill -> weapon type used above.
M.SKILL_TO_WEAPON = {
    [1] = 'Hand-to-Hand', [2] = 'Dagger', [3] = 'Sword', [4] = 'Great Sword', [5] = 'Axe', [6] = 'Great Axe',
    [7] = 'Scythe', [8] = 'Polearm', [9] = 'Katana', [10] = 'Great Katana', [11] = 'Club', [12] = 'Staff',
    [25] = 'Archery', [26] = 'Marksmanship',
};

-- Job id -> abbreviation (for the j strings).
M.JOB_ABBR = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG',
               'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH', 'GEO', 'RUN' };

local function lerp3(v, tp)
    if type(v) ~= 'table' then return v; end
    tp = math.max(1000, math.min(3000, tp or 1000));
    if tp <= 2000 then return v[1] + (v[2] - v[1]) * (tp - 1000) / 1000; end
    return v[2] + (v[3] - v[2]) * (tp - 2000) / 1000;
end
M.lerp3 = lerp3;

-- fTP at a TP value (linear between the 1000 / 2000 / 3000 points).
function M.ftp_at(ws, tp) return lerp3(ws.f, tp); end

-- The level a job can use a WS at, or nil.
function M.job_level(ws, job)
    if job == nil or ws.j == nil then return nil; end
    local lv = ws.j:match('%f[%a]' .. job .. ':(%d+)');
    return lv and tonumber(lv) or nil;
end

-- Physical/hybrid weaponskills a job (abbreviation) can use with a weapon type, sorted.
-- Entries with no job list on the wiki are kept (they are rare/custom).
function M.for_weapon(weapon_type, job, level, include_magical)
    local out = {};
    for name, w in pairs(M.LIST) do
        if w.w == weapon_type and (include_magical or w.c == 'P' or w.c == 'H') then
            local lv = M.job_level(w, job);
            if job == nil or w.j == '' or (lv ~= nil and lv <= (level or 99)) then out[#out + 1] = name; end
        end
    end
    table.sort(out);
    return out;
end

return M;
