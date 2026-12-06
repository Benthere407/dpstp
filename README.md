# dpstp

A DPS / TP calculator for melee jobs on CatsEyeXI, for Ashita v4 / VanaCore.

It works out which of your gear makes the best TP set and weaponskill set, how fast you build TP, and how much damage per second a setup does against a given enemy. **It is advice only: it never equips anything and never sends equip packets.** You change gear yourself.

## Install
Unzip into `addons/` (Ashita) or `addons/ashita/` (VanaCore) so you have `addons/.../dpstp/dpstp.lua`, then:
```
/addon load dpstp
```
Update: replace the files and run `/addon reload dpstp`. Your saved sets and settings (`dpstp_*.txt` in the addon folder) are kept.

## Tabs
- **Equipment**: your gear by slot, with the stats that matter for TP and damage. Saved TP / WS / test sets.
- **Best TP Set**: the best TP set from your bags (or every CatsEyeXI item, for best-in-slot), for your job, buffs, food, weaponskill and enemy.
- **Best WS Set**: the same for your weaponskill.
- **Upgrades**: gear you don't own that would raise your DPS most.
- **Simulate**: up to 5 configurations side by side (buffs, food, weaponskill + TP, TP set, WS set, enemy), simulated with the same random rolls. Content presets (trash, EXP, mid-game NM, endgame boss), and a per-column "Best for this setup" / "BiS for this setup" search that finds the sets for those conditions.
- **Prestige**: CatsEyeXI prestige tiers per job.
- **DPS log**: a local log of your real fights.

## What it models
- Dual Wield, Haste (gear, magic, job abilities, March), Store TP, Martial Arts, delay caps.
- Hit rate from accuracy vs enemy evasion, damage from attack vs defense, critical hits, fTP and WS stat modifiers.
- Double / Triple / Quad Attack for every hand (main, off hand, both fists).
- Weapons that occasionally attack several times (Kraken Club and others).
- Relic, mythic and empyrean Aftermath, with a separate Aftermath weaponskill set and how much TP to store for it.
- Empyrean weaponskills.

Many formulas come from LandSandBoat (LSB), the server code CatsEyeXI is built on. They are labelled as LSB in the addon: they are not confirmed CatsEyeXI numbers.

## Server data
Nothing is sent to the server on its own. `/checkparam`-style queries only happen when you press the button for them (or type `/dpstp acc`).

## Commands
```
/dpstp                   toggle the window (show | hide)
/dpstp equip | prestigetab | dpslog   open a tab
/dpstp best              best TP set (advice only)
/dpstp bestws            best weaponskill set (advice only)
/dpstp best ws <name>|auto
/dpstp best tp <1000-3000>
/dpstp food [name|none]
/dpstp acc               refresh ACC / ATT from /checkparam
/dpstp reset             everything back to auto
```
`/dpstp help` lists every command.

## Addon policy
Information only, per the CatsEyeXI addon policy: it reads your gear and status and shows numbers. It does not act for you.
