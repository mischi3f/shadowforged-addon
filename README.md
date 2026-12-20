# Shadowforged Companion (WoW addon)

The Shadowforged guild's in-game companion to Shadowbot: one-paste raid invites, automatic attendance and loot
tracking, guild bank logs, and crafter and roster sync with Discord. Made for WoW Forever (interface 16001).

Formerly "Shadowforged Raid Tools". Only the name changed: the folder is still `Interface/AddOns/Shadowforged`,
your settings and logs carry over, and CurseForge keeps updating it.

This addon is created by Claude.

## For everyone
Open it from the Shadowforged crest on the minimap, from Titan Panel, or with `/sfi`.

- **Raid invites.** In Discord, open the event's ⚙️ and press **SF Invite List**, copy the code, paste it into the
  addon and press **Invite all**. It turns the group into a raid as soon as someone joins and shows who joined,
  declined or couldn't be found. **Arrange groups** puts everyone in the raid group planned on shadowforged.gg.
- **Automatic attendance.** Tracking starts by itself when you lead or assist a raid and stops when the raid ends
  (or press **End raid**). Boss kills are logged with who was there for each one. When the raid ends, **Save and
  upload** sends it, or the Shadowforged uploader sends it when you log out. No uploader? Press **Export attendance**,
  copy the code and press **📥 Upload attendance** in Discord.
- **Loot.** While attendance is tracked, every epic is logged with who won it and from which boss, including Gargul
  awards and soft reserves. Shadowbot shows it under the raid in Discord and on shadowforged.gg/loot.
- **Your recipes in the crafter directory (no Guildo needed).** Open each of your profession
  windows once (and again after learning new recipes). The Companion records your professions and recipes and quietly
  shares them with every Companion in the guild, which pass them on (like Guildo) until an officer has them, so you
  show up on shadowforged.gg/crafters even if you're never online at the same time as an officer. Only professions, skill
  levels and recipes are shared. `/sfi recipes` shows what's recorded; `/sfi recipesync` turns sharing off or on.
- **Sync log.** The **Sync log** button (bottom left of the window, or `/sfi synclog`) lists whose recipes and
  professions reached you from guildmates, when, and through which addon: the Companion, OneForAll or Guildo. Tick
  "Note it in my chat" (or `/sfi syncchat`) for a short line in your own chat window when something arrives, at most
  once a minute. It's off by default and never goes to guild chat.

## For officers
- **Guild roster sync.** Shortly after an officer logs in, the addon reads the guild's members and ranks, and the
  uploader sends them to Shadowbot, which keeps Discord roles (Officers, Veteran, Members, Initiate) in step with guild
  ranks. **Export guild roster** sends it right away; `/sfi rosterauto` turns the automatic export off or on.
- **Guild bank log.** Opening the guild vault reads its item and gold logs and what's in each tab. The full history
  is on the Guild bank page on shadowforged.gg.
- **Crafters.** Shortly after you log in, the addon saves the professions, recipes and mains Guildo knows, plus the
  recipes guild members' Companions have shared with you and the recipes OneForAll - Forever users share in the guild
  (`/sfi oneforall`), so Shadowbot can answer "who can make Flask of the Titans?" in Discord and on shadowforged.gg/crafters.
- **Guild history (needs Guild Roster Manager).** Shortly after you log in, the addon saves GRM's join dates, rank history, alt groups and
  guild event log, shown on the officers' roster page.

The Shadowforged uploader (Windows, installed from the website's Guild bank page) sends all of this after a /reload
or logout. Nothing private is ever read or sent: no bags, no personal gold, no locations, no notes.

## Slash commands
`/sfi` opens the window. Also: `invite`, `groups`, `autogroups`, `start`, `end`, `autotrack`, `endprompt`,
`export`, `save`, `saveprompt`, `clear`, `roster`, `rosterauto`, `crafts`, `recipes`, `recipesync`, `synclog`, `syncchat`, `oneforall`, `grm`, `loot`, `lootblues`, `bankauto`, `bankcheck`,
`minimap`.

## Install
CurseForge app (search isn't available while the project is unlisted, so use the project link), WowUp (add from
GitHub: this repository), `/wowaddon` in Discord, or unzip a release into `Interface/AddOns/`.

## Releasing
Update `CHANGELOG.md` and the `## Version:` line in `Shadowforged.toc`, then push a matching tag such as `v1.7.4`. The GitHub Action runs the BigWigs packager, which uploads
the zip (with `release.json` for WowUp) to GitHub Releases and to CurseForge. It needs the `CURSEFORGE_TOKEN` repository
secret and the CurseForge project id in `X-Curse-Project-ID` in `Shadowforged.toc`.

Embedded libraries: LibStub, CallbackHandler-1.0, LibDataBroker-1.1, LibDBIcon-1.0, LibDeflate (their own licences).
`Deflate.lua` is a lightly altered copy of LibDeflate 1.0.2 (zlib License) that can pause between frames, so big exports
don't freeze the game; the changes are listed at the top of the file.
