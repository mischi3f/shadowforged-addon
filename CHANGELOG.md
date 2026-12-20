# Shadowforged Companion

## 1.7.17
- Smoother: no more short freeze a little after logging in (officers) or after guildmates' recipes came in. Building the crafters list, the guild history (GRM), the guild roster and the guild bank log for the uploader, and packing recipes to share, used to happen all at once, which an addon profiler showed as a single spike of about 0.2 seconds. That work now runs a few milliseconds per frame in the background and finishes a second or two later, with exactly the same results.
- Background work waits while you're in combat (and in battlegrounds and arenas, as before) and carries on afterwards.
- `/sfi crafts` and `/sfi grm` say "Building..." first and report when they're done.

## 1.7.16
- New **Sync log**: see when a guildmate's data reaches you. Press **Sync log** at the bottom left of the Companion window (or type `/sfi synclog`) for a list of whose recipes and professions arrived, when, and how: through the Companion (with "via" when someone passed on another person's recipes), through OneForAll (officers), or through Guildo. Each line says how many new recipes and in which professions. Only things that are new to you are listed, and the last 100 are kept.
- Guildo doesn't say who passed a copy on, so Guildo lines show whose data got newer (professions, recipes, main or profile) without a sender. The Companion checks Guildo's saved data once a minute, never in combat.
- Optional chat note: tick **Note it in my chat** in the Sync log window (or `/sfi syncchat`) for a short line in your own chat window when something arrives, at most once a minute and summed up when several arrive together. It's off by default, only you see it, and nothing is ever sent to guild chat.
- The log holds names, times, professions and recipe counts only: never locations, gear, bags or gold.

## 1.7.15
- Fixed: the X on the Companion window did nothing in combat. It now closes the window any time, in or out of combat. (Escape and the minimap button already worked.)

## 1.7.14
- Crafters: recipes shared by guild members who use the OneForAll - Forever addon now reach the crafter directory on shadowforged.gg too. OneForAll users already send each other the recipes they know; officers' Companions now listen for those lists (OneForAll doesn't need to be installed for that) and add them in, and if an officer has OneForAll installed, everything it has saved for the guild is used as well.
- A little after an officer logs in, the Companion says hello to OneForAll the same way OneForAll does when one of its users logs in, so OneForAll users who are online send their lists. Officers with OneForAll installed skip this, because OneForAll already does it.
- Only recipes are taken from OneForAll (it shares no skill levels). They're only ever added to a character's recipes, never replace a newer Guildo or Companion copy, and only for current guild members. Nothing else OneForAll shares, such as map positions, is read.
- `/sfi oneforall` shows how many characters and recipes came from OneForAll; `/sfi oneforall off` (or `on`) stops or starts using them.

## 1.7.13
- Recipe sharing now works like Guildo: every Companion keeps the recipes it hears and passes them on. If Player A shares with Player B, and only Player B is ever online with an officer, the officer still gets Player A's recipes. Before, only officers kept other people's recipes, so A's never reached them.
- Fixed: an officer's own characters (like an officer's alt) never announced their new recipes, so another officer online at the same time didn't fetch them until much later. Everyone announces their changes now.
- Fixed: opening a profession window and finding new recipes, without a skill-up, didn't mark the character as changed, so guildmates who already had an older copy never fetched the new recipes.
- Everything is sent once on the guild channel, so one send reaches everyone online. When someone logs in, the others offer what they hold, spread out so usually only one Companion offers each character. Paced so nobody is disconnected.
- All Companions need 1.7.13 to share with each other (1.7.9 to 1.7.12 used a different, officers-only exchange).
- Same data rules as before: only professions, skill levels and recipes; one entry per character; recipes only ever added; your own characters can't be overwritten; copies nobody updated in 120 days are dropped.

## 1.7.12
- Battlegrounds and arenas: the Companion now goes quiet as soon as you zone in. A battleground puts you in a raid, and if you happened to be its leader or an assistant the addon treated it like a guild raid: it started tracking attendance (with a chat line), logged the battleground as a raid for the uploader, could move people between raid groups, and popped up "Raid over, save and upload?" (which reloads your UI) when you left. Now, inside a battleground or arena there's no attendance, loot log, invites, group moves, popups, chat lines, recipe sharing, roster export or other background work. The window still opens if you click it.
- It picks up again by itself when you leave. If you were tracking a guild raid and slipped into a battleground, the raid's attendance pauses and continues when you're back; time spent in the battleground isn't counted for anyone. If the raid ended while you were away, it's saved without a popup.
- Invite all, Arrange groups and Start tracking say they can't be used in a battleground or arena instead of doing it.

## 1.7.11
- Crafters (officers): when recipes have changed, taking a flight path rebuilds the crafters list right away instead of waiting the usual 2 quiet minutes, since a short pause doesn't matter mid-flight. The uploader still sends it after your next /reload or logout.

## 1.7.10
- Crafters: after updating the addon, the crafters list for the website is always rebuilt. Before, if Guildo had nothing new since the last build, the addon kept the list an older version had built, so fixes (like 1.7.7's missing professions) never reached shadowforged.gg.
- Your own recipes are now recorded from your profession windows even when Guildo is installed, and added to what Guildo has. Guildo was losing whole professions for some characters (Engineering, Cooking and First Aid on Toros Barov). Open each profession window once to fill them in.

## 1.7.9
- Recipes without Guildo: if Guildo isn't installed, the Companion records your own professions and recipes (with reagents) when you open a profession window. Open each profession once, and again after learning new recipes. If Guildo is installed, Guildo keeps doing it and the Companion leaves it alone.
- Recipe sharing: Companions in the guild pass these recipes to officers' Companions, the way Guildo syncs, so they reach the crafter directory through the officers' uploader even if only one officer uploads. Officers also pass what they hold to each other, so data reaches an officer who wasn't online at the time. Messages are paced so nobody gets disconnected for chat spam.
- Clean data, learning from Guildo: one entry per character (no realm or "-" suffixes, ever), recipes are only ever added (a window with collapsed sections or a filter can't wipe the rest), each profession keeps its own time so a newer copy of one profession never hides another, dates come from the server clock and future dates are pulled back, everything received is checked (names, professions, ids, sizes), nobody can overwrite your own characters, and copies nobody has updated in 120 days are dropped. Viewing someone else's profession link is never recorded as yours.
- Only professions, skill levels and recipes are recorded or shared. Never bags, bank, gold, gear or location.
- `/sfi recipes` shows what's recorded (and, for officers, how many guildmates' characters they hold); `/sfi recipesync` turns sharing off or on.

## 1.7.8
- Guild roster (officers): no more pressing **Export guild roster**. About 45 seconds after an officer logs in (out of combat), the addon reads the whole guild by itself, quietly, and the Shadowforged uploader sends it after your next /reload or when you log out. Discord roles then follow guild ranks without anyone remembering the button.
- If the guild hasn't changed since the last export (same members, ranks, levels and notes), the old one is kept, so Shadowbot isn't sent the same roster again. A read where the server hadn't sent every member yet never replaces a full one.
- The button stays, for sending it right away. The window shows when the roster was last read, with "(auto)" when the automatic export is on. `/sfi rosterauto` turns it off or on.

## 1.7.7
- Crafters: a character's recipes no longer go missing when Guildo has a newer copy that only holds one profession. Recipes are now combined per profession (newest copy of each), so Engineering, Cooking and First Aid show next to Mining. Professions the character has dropped are left out.

## 1.7.6
- Titan Panel: the one-time "crest only, on the right" setup now happens as you log out, and the addon no longer calls Titan's own layout functions. Changing Titan's settings during play could get Titan's next move of the action bars blamed on Shadowforged ("tried to call the protected function 'MainActionBar:SetPointBase()'").

## 1.7.5
- Fixed "AddOn 'Shadowforged' tried to call the protected function 'SpellStopCasting()'" when pressing Escape. The addon rewrote one of the game's own tables (the popup list) while loading, which "tainted" it, so the game blamed Shadowforged and blocked protected actions that read it (the Escape menu, popups, logging out). It now only adds its own popups to that table.
- Logging out is quick again. Guildo crafters and GRM guild history used to be packed up while the game was closing, and for a big guild that could take many seconds (it squeezed the same data several times over). They're now built once, 45 seconds after you log in (out of combat), with faster compression and each code packed about once. What Guildo and GRM learn during a session goes up after your next login, or right away with /sfi crafts and /sfi grm.
- Safety net: if anything in the addon ever fails while it runs (an event or its once-a-frame timer), the error is reported once and then kept quiet for a minute, instead of repeating every frame. A fault in Shadowforged Companion can no longer cause "There are too many errors in your UI". BugSack and /console scriptErrors 1 still show the first report.

## 1.7.4
- Guildo crafters now include each recipe's reagents (and the names of reagents the game has cached), so the crafters page can list reagents for WoW Forever's own recipes too.
- Guild bank: items are sent with their quality, so the Guild bank page on shadowforged.gg shows them in their real colours (grey, white, green, blue, purple, orange).
- The window's version label and the addon list now show the real version even when the addon is copied straight from GitHub instead of installed from a release (it used to say "vdev").
- The Shadowforged website moved to **shadowforged.gg** (the old event.shadowforged.gg address still works and forwards there). Links and tips in the addon now show the new address.

## 1.7.3
- New name: **Shadowforged Companion** (was Shadowforged Raid Tools), since it now does much more than raids. Only the name changed: the folder is still `Shadowforged`, your settings, logs and minimap position carry over, and the CurseForge app keeps updating it.
- The addon list, window title and minimap tooltip show the new name.

## 1.7.2
- GRM guild history (officers): if Guild Roster Manager is installed, logging out saves its join dates, rank history, alt groups and guild event log (joins, leaves, kicks, promotions and demotions, with who did them), and the Shadowforged uploader sends them. Shadowbot shows them on the officers' roster page on event.shadowforged.gg, and uses GRM's alt groups when it matches characters to Discord members.
- Only names, ranks, classes, dates, alt groups and who did what are read. GRM's notes, zones, last-online times, birthdays, professions and everything else are never read or sent.
- `/sfi grm` builds it right away and says how many members it found.

## 1.7.1
- Attendance is automatic. Tracking starts by itself when you're raid leader or assistant in a raid (no SF Invite List needed), and stops by itself when the raid disbands or you leave it. **End raid** stops it early.
- No more code box when the raid ends. A popup offers **Save and upload** (reloads your UI), or the Shadowforged uploader sends it when you log out. Shadowbot matches the raid to the event that started nearest it.
- Boss kills are logged, with who was there for each one.
- **Export attendance** still gives the code, for anyone without the uploader.
- **Clear** no longer needs Shift: a normal click asks "Are you sure?" first.
- The window shows the addon's version in small text at the bottom right.
- `/sfi autotrack` turns the automatic start off or on; `/sfi endprompt` turns the end-of-raid popup off or on; `/sfi end` ends the raid.

## 1.7.0
- Guildo crafters (officers): if the Guildo addon is installed, logging out saves the professions, known recipes and mains Guildo has for everyone in the guild, and the Shadowforged uploader sends them. Shadowbot's crafter directory can then answer "who can make Flask of the Titans?" in Discord (🔎 Find a recipe) and on event.shadowforged.gg/crafters.
- Only main, class, level, professions and recipes are read. Gear, bags, gold, the bank ledger, buffs and locations in Guildo are never read or sent.
- Fixes Guildo's duplicated names: Guildo adds another "-" to a name each time it syncs, so the same character can appear dozens of times with different mains. The newest copy now wins, for the guild roster export too, and realm suffixes are dropped.
- `/sfi crafts` builds it right away and says how many characters it found.

## 1.6.2
- Guild bank: no buttons. The log is read automatically when an officer opens the guild vault, and the Shadowforged uploader sends it. Removed Scan guild bank, Copy code and `/sfi bank`.

## 1.6.1
- Guild bank: entries the game only dates in days ("3 days ago") no longer show up twice when the vault is read again later.

## 1.6.0
- Guild bank log for officers: when an officer opens the guild vault, the addon reads every tab's item log, the gold log, what's in each tab and the gold balance. The game only shows the last 25 entries per tab, so each visit adds the new ones to what was kept.
- The uploader sends it after a /reload, and Shadowbot shows it on the new **Guild bank** page on event.shadowforged.gg (officers only): who deposited or withdrew what, gold in and out, per-player totals and what's in the vault now.
- `/sfi bankauto` (turn the automatic read off or on), `/sfi bankcheck` (checks the game has the guild bank functions).
- Includes the 1.5.1 fix (Codec.lua and LibDeflate are in the release).

## 1.5.1
- Fix: Export guild roster, Export attendance and pasted SF Invite Lists did nothing (hidden error "attempt to call a nil value"). Releases 1.3.0 to 1.5.0 were missing the code-packing files (Codec.lua and LibDeflate). They're included again.

## 1.5.0
- Gargul soft reserves: if you use Gargul with a softres.it list, the loot log now includes who soft-reserved what. Shadowbot shows which reserves were won, next to the loot, in Discord and on event.shadowforged.gg.
- Gargul awards: items Gargul awarded are marked SR or off spec, and an item the master looter picked up and traded goes to the player Gargul awarded it to.
- Nothing changes if you don't use Gargul.

## 1.4.0
- Loot log: while attendance is tracked, every epic (or better) item someone in the raid receives is logged with the boss it dropped from. Tick **Blues too** (or `/sfi lootblues`) to log rare items as well.
- The loot log is saved with the raid log, so the Shadowforged uploader sends it to Shadowbot after a /reload. Shadowbot posts it under the raid in Discord and shows loot history next to attendance on event.shadowforged.gg.
- **Loot log** button in the window (or `/sfi loot`) lists the raid's items in chat and shows the code to copy, for pasting on the website or in Discord.

## 1.3.0
- Guild roster for officers: **Export guild roster** (new section 4 in the window, or `/sfi roster`) reads every guild member, offline ones too, with rank, level, class, notes and days offline, so Shadowbot can keep Discord roles in step with guild ranks. If the Guildo addon is installed, the main each player set there comes along, so alts count for their main.
- The roster is saved for the Shadowforged uploader (sent after /reload), or press **Copy code** and paste it on event.shadowforged.gg/roster or in Discord. Long codes are shown in parts that each fit a Discord text box.

## 1.2.0
- Renamed to "SF Invite List".
- Short codes: invite lists and attendance exports are now compact "!SF:" strings (compressed with LibDeflate). Line breaks or spaces from copying are ignored. Older Shadowbot codes still import.
- Raid groups: the list carries each player's group from the group planner on event.shadowforged.gg. "Arrange groups" moves everyone into their planned group (needs raid leader or assistant, waits for combat to end), and a checkbox does it automatically as people join. `/sfi groups`, `/sfi autogroups`.

## 1.1.1
- WoW Forever names: invite codes and attendance handle first and last names ("Toros Barov"), and match a raid member shown with only a first name.

## 1.1.0
- Raid log: each tracked raid is saved with snapshots every 5 minutes and its attendance code, so the Shadowforged uploader (Windows) can send it to Shadowbot by itself.
- Optional "Save now?" prompt after each boss kill (checkbox in the window or /sfi saveprompt) so a crash loses less. /sfi save saves any time.

## 1.0.1
- Titan Panel: shows just the crest, on the right side, by default.
- Clearer paste box with a gold border and "Click here, then press Ctrl+V".
- "Start tracking" is now "Track only", with a tooltip explaining attendance tracking.
- Leaving the raid (or the raid disbanding) while tracking stops tracking and pops up the attendance code to copy.

## 1.0.0
- Paste a Shadowbot invite code, invite everyone, auto-convert to a raid, re-invite missing.
- Attendance tracking and export code for Shadowbot.
- Minimap button and LibDataBroker launcher (Titan Panel etc.) with the guild icon. `/sfi` command.
