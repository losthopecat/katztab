# KatzTab

Better tab targeting for the WoW 1.12.1 client, made for OctoWoW. It makes Tab act more like it does in the Blizzard Classic client.

## Why

The original 1.12 Tab only looks in a narrow cone in front of your character, not at what is on your screen. It also walks through a list it saved on the first press. That is why Tab can skip a mob right in front of you, do nothing, or jump to something far above or below you.

KatzTab picks the target fresh on every press:

- Enemies near you and near the middle of your screen come first.
- Marked enemies go first, in an order you choose (skull, then X by default), then everyone else.
- Every enemy on your screen gets a turn before any repeats. Enemies in front of you but too far away for a nameplate come after those with one.
- Enemies behind walls, out of range, or too far above or below you are skipped.
- Shift-Tab goes back.

## What you need

| Client mod | Needed? | What it adds |
|---|---|---|
| SuperWoW | Yes | Without it, Tab works the original way |
| UnitXP_SP3 | Recommended | Real distances, line of sight, a basic height check, and finding idle mobs with nameplates off |
| ClassicAPI | Optional | Real distances, line of sight and an exact height limit |

With SuperWoW alone, distances are only rough steps (about 10 and 28 yards), and there is no line of sight or height check.

## Install

1. Close the game.
2. If you have the old `ClassicTab` folder in `Interface/AddOns`, delete it. The two addons do the same job.
3. Unzip so that you have `Interface/AddOns/KatzTab/KatzTab.toc`.
4. Start the game and turn on enemy nameplates (V). KatzTab uses them to see what is on your screen.

Tab and Shift-Tab keep their normal key bindings. If either was bound to something else, use **Fix Tab key** in the settings window.

## Settings

Type `/ktab` to open the settings window. Changes apply right away.

| Setting | Default | What it does |
|---|---|---|
| Range | 40 yards | How far away an enemy can be |
| Height limit | 10 yards | Skips enemies this far above or below you. Exact with ClassicAPI only. With just UnitXP_SP3 it is always 6 yards |
| Start the cycle over after | 3 sec | After this long without a press, Tab starts from the best target again |
| Marked enemies first | On | Marked enemies in your order, then everyone else |
| Mark icons | Skull, X | The order. Click a mark to add it at the end, click it again to take it out. Marks without a number count as unmarked |
| Only cycle the closest 3 enemies | Off | At most 3 enemies, nearest first. Marked enemies take the first places if "Marked enemies first" is on |
| In a fight, only enemies in combat | Off | While you fight, Tab prefers enemies in combat. It can still pick others if your target is not in combat, or if you have no target and nobody in combat can be picked |
| Need line of sight | On | Skips enemies behind walls |
| Explain each press in chat | Off | Lists every enemy and why it was used or skipped |

## Commands

| Command | What it does |
|---|---|
| `/ktab` | Open or close the settings window |
| `/ktab status` | Print the settings and which client mods were found |
| `/ktab range 40` | Set the range, 5 to 60 |
| `/ktab height 10` | Set the height limit, 0 to 60 (0 is off) |
| `/ktab reset 3` | Set the seconds before the cycle starts over, 1 to 30 |
| `/ktab marks` | Marked enemies first, on or off |
| `/ktab order skull x square` | Set the mark order. Without names it prints the current one |
| `/ktab closest` | Closest 3 only, on or off |
| `/ktab lock` | Only enemies in combat during a fight, on or off |
| `/ktab los` | Line of sight, on or off |
| `/ktab bind` | Put Tab and Shift-Tab on the normal targeting keys |
| `/ktab debug` | Explain each press in chat, on or off |
| `/ktab on`, `/ktab off` | Turn KatzTab on, or go back to the original Tab |

`/katztab` works too.

## If something is wrong

- **Tab does nothing:** type `/ktab status` and check that SuperWoW says "yes" and that Tab runs `TARGETNEARESTENEMY`.
- **Tab skips a mob:** type `/ktab debug` and press Tab. Chat shows the reason for each enemy.
- **Mobs you have not pulled are missed during a fight:** turn on enemy nameplates.
- **Tab picks too many mobs you have not pulled:** turn on "In a fight, only enemies in combat".

## Known limits

- With UnitXP_SP3 but not ClassicAPI, KatzTab can tell that an enemy is 6 or more yards off your level, but not how far. Outdoors, or if that enemy is in combat, it can still be picked when there is nothing else to target.
- Blizzard has not published its exact targeting formula, so this is close to Classic, not identical.

AI assistance was used to create this.
