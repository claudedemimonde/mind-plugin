---
name: botctl
description: Use when the user says "/botctl", or wants to set up, add, check, rotate, sync or recover a bot identity (GitHub App, API key, token, bot account such as a Roblox test account, CodeRabbit), a bot key is expiring or failing, or a platform flagged or locked a bot account. Walks the person through every step only they can take, in /steps format, and does the rest with the botctl CLI.
---

# /botctl: every bot set up once, kept healthy, recovered fast

Bots fail in three ways: the secret is lost, the secret expires, or the platform flags the account. This skill stops all three. It drives `botctl` (in this plugin's `scripts/` folder, next to `mind-checkin`; design: project-mind DESIGN.md "Bot identities").

**Every answer that asks the person to do something follows the /steps skill format** (`~/.claude/skills/steps/SKILL.md` when present): check first, do every step you can, then numbered steps with Where / Do / You should see / If not, full paths, deep links, the total time, and "Tell me **done**" at the end. Never ask for a secret in the chat. A secret goes from the website to the clipboard to `botctl` (`pbpaste`), or is typed into the 1Password app.

## Rules that never bend

- **Use a bot identity, not a bot account, wherever one exists.** GitHub: a GitHub App (1-hour tokens) instead of a machine user or a personal token. CodeRabbit: its GitHub App (kind `install`, no secret). Roblox: Open Cloud API keys (see the Roblox Open Cloud key bullet in section 3 for who owns them). A real account only where a person-login is needed (Studio sign-in on a test PC), one account per machine.
- **Item before account.** The 1Password item exists (`botctl new`) before anyone opens a sign-up page.
- **Two-step login with an authenticator code (TOTP) stored in the 1Password item, not a passkey on a device.** A passkey is fine only when it is saved INTO the account's existing 1Password item (section 3, new account); 1Password must be the only passkey provider (setup steps S4, S5).
- **The Mind holds the bot list (BI15).** Read and edit it with the MCP tools `list_bots`, `get_bot`, `upsert_bot`, `retire_bot`; `botctl import` prints a local registry to send one bot at a time with `upsert_bot`. `botctl` reads a cached copy and only reports check results and state.
- **1Password holds every secret and nothing else holds one.** The bot list holds only `op://` references. Never paste a secret in chat, a file, a Mind note or a command line.
- **Accounts go in the accounts vault**, which the daily check cannot read. Keys go in the keys vault.

## 0. Check the state first

Run `botctl doctor --json` and `botctl list`. Each failing doctor check maps to a setup step below. When all pass, go to the part of this skill the person asked for (or "4. Daily health" when they just said /botctl).

## 1. Setup (once per Mac)

| Doctor check | Who | Step |
|---|---|---|
| jq / gh missing | you | `brew install jq gh` |
| op missing | you | `brew install --cask 1password-cli` |
| op not signed in | person | S1 |
| keys vault or accounts vault missing | you, after S1 | `op vault create Bots` and `op vault create Bots-Accounts` (names from `BOTCTL_VAULT` / `BOTCTL_ACCOUNT_VAULT` if set) |
| daily-check token missing | person | S2, S3 |
| registry empty | you | "2. Inventory" |
| (not checked by doctor) | person | S4 passkey provider, S5 Chrome |
| daily job not installed | you | `botctl install-daily` (after S3) |

Person steps (fill in every value before showing them):

- **S1. Turn on the 1Password command line.** Where: the 1Password app on the Mac → "Settings" → "Developer". Do: tick "Integrate with 1Password CLI". Then in the terminal: `op whoami`. You should see: a Touch ID prompt, then the account's email and URL.
- **S2. Make the read-only service account** (it lets the daily check read keys without Touch ID). It needs the account's owner or admin. Do, in the terminal, one line at a time (the token never goes on a command line, where other processes could see it):
  `op service-account create botctl-daily-check --vault Bots:read_items --expires-in 90d --raw | pbcopy`
  `security add-generic-password -U -a "$USER" -s botctl-op-sa -w` (it asks for the password twice: paste with Command-V each time)
  `pbcopy < /dev/null` (clears the clipboard)
  You should see: no output and exit 0 from each line. If not: "you are not allowed" means an admin must run it, or the account plan does not include service accounts; then skip S2/S3 and the daily check runs only while 1Password is unlocked.
- **S3. Check it:** `botctl doctor`. You should see: `ok` on the daily-check token line. Put a Mind to-do 80 days out to renew it (`--expires-in 90d`).
- **S4. 1Password as the only passkey keeper (macOS).** Where: "System Settings" → "General" → "AutoFill & Passwords". Do: turn on "1Password"; turn off "Passwords" (Apple) for passkeys. Why: passkeys saved to the Apple or Google keeper are the ones that get lost.
- **S5. Chrome.** Where: `chrome://password-manager/settings`. Do: turn off "Offer to save passwords and passkeys". 1Password's extension saves them instead.

## 2. Inventory (bring existing bots into the list)

Do it yourself, then ask the person only to confirm:
1. List secret names (values cannot be read) across their repos and orgs: `gh secret list -R OWNER/REPO`, `gh secret list --org ORG`; and the Mind's environment names if there is a deploy env file.
2. Guess each one's bot, platform and kind; show the guesses as one table and ask the person to correct it in one reply.
3. For each confirmed bot: `botctl add ID --platform P --kind K --purpose "..." --used-by gh:OWNER/REPO:NAME --rotate guided --rotate-url URL [--probe NAME --probe-arg k=v] [--expires YYYY-MM-DD] [--old-dies]`.
4. If the secret is not yet in 1Password, that is a person step: "In the 1Password app, vault Bots, New Item → API Credential, title ID, paste the key into credential." If nobody has the key, rotate it (section 5) instead of hunting for it.
5. Legacy personal tokens and machine users: add them, then plan the move to a GitHub App (section 3).

## 3. New bot

- **GitHub App** (replaces a machine user or token): person steps at `https://github.com/organizations/ORG/settings/apps/new` (or `https://github.com/settings/apps/new` for a personal account): name, no webhook, only the permissions the job needs, "Only on this account". Then "Generate a private key"; the .pem downloads. Into 1Password: New Item → API Credential in vault Bots, title ID, the whole PEM (from `-----BEGIN` to `-----END ... KEY-----`) pasted into "credential" (botctl reads `op://Bots/ID/credential`; a Document item has no such field). Delete the downloaded .pem. Install the App on the repos it needs. You: `botctl add ID --platform github --kind github-app-key --purpose "..." --rotate-url https://github.com/organizations/ORG/settings/apps/SLUG --probe github-app --probe-arg app_id=N --used-by ...` (a key kind rotates "guided" by default, which needs `--rotate-url`); in workflows use `actions/create-github-app-token`.
- **CodeRabbit**: check it is installed (`gh api /orgs/ORG/installations --jq '.installations[].app_slug'` shows `coderabbitai`). If not, person step: install from the GitHub Marketplace page for CodeRabbit on the org. You: `botctl add coderabbit --platform coderabbit --kind install`.
- **Roblox Open Cloud key**: person step in Creator Hub, signed in as the automation account: "Creator Hub" → "Open Cloud" (the account's own keys; the group's experiences are chosen in the key) → "Open Cloud" → "API Keys" → "Create API Key", the fewest scopes, the experiences it needs, IP list if fixed, an expiry. Copy the key, then you run `botctl add ID --platform roblox --kind api-key --purpose "..." --rotate-url https://create.roblox.com/dashboard/credentials --probe roblox-opencloud --probe-arg universe_id=N --used-by ...` and have them paste the key into the 1Password item's "credential" field. Owner decision (2026-12-02): Roblox automation uses user API keys on ONE automation account that holds a narrow group role (Roblox marks group-owned keys "not recommended"). So the key belongs to that account: if it loses its group role or is flagged, the key stops working. To rotate such a key, create the new key next to the old one, run `botctl sync`, and delete the old key only after running CI ends ("Regenerate" kills the old key at once).
- **A real account** (only when no key can do the job): `botctl new PLATFORM ID --purpose "..." --email-base ALIAS@DOMAIN [--login NAME] --machine M` creates the item with a generated password. Without `--login` the username is the plus-address email; with `--login NAME` (the platform's login name) the username is NAME and the email goes in a separate "email" field. The item's website is set for known platforms (roblox `https://www.roblox.com/`, github `https://github.com/`), so 1Password offers "update existing item" when a passkey is saved. Person steps: sign up with exactly those values, verify the email, turn on two-step with an authenticator app and save the code into the item's "one-time password" field in the 1Password app, save the recovery codes into "recovery codes". Then `botctl finish ID`.
  - **Passkey-only accounts** (some platforms, Roblox among them, create accounts whose only sign-in is a passkey): save the passkey INTO the existing item (choose "update existing item" in the 1Password prompt). The 1Password CLI cannot see passkey fields, so run `botctl finish ID --passkey-only`: it asks the person to confirm the item holds the passkey and the email is verified, then marks the account active. A passkey-only account needs a verified email for recovery.
  - **Private or incognito windows turn the 1Password extension off.** The browser then offers Google Password Manager, Apple Passwords, a Chrome profile or a phone for the passkey: always Cancel those (or allow the 1Password extension in incognito first).
  - Roblox: before making several accounts, have the person confirm Roblox's current rules on extra accounts. Make them a few days apart, from the machine that will use them, each with its own email alias. Never copy one account's sign-in between PCs: that is the classic flag trigger.

## 4. Daily health

`botctl check` (the launchd job runs `check --notify` at 09:00). Read the result codes:

| Code | Do |
|---|---|
| `expires_soon`, `expired` | section 5 |
| `probe_failed` | rerun `botctl check`; still failing → the key was revoked or changed: section 5 |
| `probe_timeout`, `op_unavailable` (level unknown) | network or 1Password locked; rerun later, not a bot problem |
| `item_missing` | the 1Password item was renamed or deleted: find it in the 1Password app (search the ID) or rotate |
| `pending_setup` | finish section 3 for that account, then `botctl finish ID` |
| `flagged` | section 6 |

## 5. Rotate a key

`botctl rotate ID`. It opens the page where a new key is made. Person steps: make the new key there and copy it (do not paste it anywhere). Then press Enter in the terminal. botctl reads the clipboard, checks the key's shape, tests it BEFORE changing anything, keeps the old one in the item's "previous" field, updates 1Password and every place in `used_by`, and clears the clipboard. If a target fails: `botctl rotate ID --resume`. Last person step: revoke the old key on the same page. First read what botctl printed above that line: if it says the Mind server still has the old key, `deploy/gce/gce-deploy --tag current` must run before the revoke; if it says "Not checked", look for the bot id in the Mind checkout's `deploy/gce/gce.env.tpl` first. If the bot is marked `old_dies_on_rotate`, warn first: there is no roll-back once the new key is made.
Because `!` commands cannot take keyboard input, the person runs `botctl rotate` in their own terminal window, not through `!`.

## 6. A flagged or locked account

`botctl recover ID --note "what happened"` prints the facts, the appeal page and a draft appeal, and marks the bot flagged. Person steps: open the appeal page, paste the draft (edit it first), send it. While it waits: move that machine's work to another machine or a spare account in the list. When the platform restores it: `botctl recover ID --resolved`. Then fix the cause (usually many sign-ins in a burst, one account on several machines, or a new account used too soon).

## 7. Sync

`botctl sync ID` or `botctl sync --all` pushes each secret from 1Password to its GitHub secrets. Run it after any change in 1Password made by hand. Prefer reading secrets in CI with `1password/load-secrets-action` and one service-account token, so GitHub holds only that one secret.

## Done means

`botctl doctor` all ok, `botctl check` exit 0, the daily job installed, and every bot in `botctl list` has an owner and a purpose. Report what changed in one short list.
