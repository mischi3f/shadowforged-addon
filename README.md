# Shadowforged Raid Tools (WoW addon)

Raid invites and attendance for the Shadowforged guild, paired with Shadowbot on Discord.
This is a WoW addon for Shadowforged officers and raid leaders.

This addon is created by Claude

1. In Discord, open the event's ⚙️ and press **WoW invite code**. Copy the code.
2. In game, click the Shadowforged minimap button (or Titan Panel, or `/sfi`), paste the code and press **Invite all**.
   It turns the group into a raid as soon as someone joins and shows who joined, declined or couldn't be found.
3. After the raid press **Export attendance**, copy the code and press **Upload attendance** in Discord.

Install with WowUp (add from GitHub: this repository) or CurseForge, or unzip a release into `Interface/AddOns/`.

## Releasing
Update `CHANGELOG.md`, then push a tag such as `v1.0.1`. The GitHub Action runs the BigWigs packager, which uploads
the zip (with `release.json` for WowUp) to GitHub Releases and to CurseForge. It needs the `CF_API_KEY` repository
secret and the CurseForge project id in `X-Curse-Project-ID` in `Shadowforged.toc`.

Embedded libraries: LibStub, CallbackHandler-1.0, LibDataBroker-1.1, LibDBIcon-1.0 (their own licences).
