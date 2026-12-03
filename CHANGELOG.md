# Shadowforged Raid Tools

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
