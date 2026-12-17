---
name: setup
description: Set up this computer for the Mind (sign in, check-ins and messages, and optionally the launcher). Use when the person says "set up the Mind", "connect this Mac to the Mind", or runs /mind-plugin:setup.
---

# Set up the Mind on this computer

Use this when the person asks to set up the Mind, or says yes to the session-start offer. One command does the work, in two parts, and the person
presses Allow in the browser between them. Run nothing else (no `login`, no `install`, no connect line) and never press or approve Allow yourself.

1. Find the folder. Run `echo "${MIND_CHECKIN_DIR:-$HOME/.config/mind}"` and call the answer DIR. Every command below is `DIR/bin/mind-checkin` written out as an
   absolute path (never the plugin folder, never `~`, never the bare name `mind-checkin`: a terminal that was already open may not find it).
   If `DIR/bin/mind-checkin` does not exist yet, the plugin's hook has not run: tell the person to start a new Claude Code session in this repo and say "set up the Mind" again.
2. Find the Mind's address and call it ADDR. The person may have typed it after the command: `/mind-plugin:setup https://mind.example` (the argument is: $ARGUMENTS). Otherwise this repo names it in
   `env.MIND_REPO_URL` (run `echo "$MIND_REPO_URL"`), or in `env.MIND_URL` when it still commits that one (run `echo "$MIND_URL"`). A person's own `MIND_URL` that names another Mind they are signed in to does not make that Mind the one to set up: set up the Mind the person asked for by name. Check ADDR yourself before you use it: it must be a plain origin, `https://host` or `https://host:port` (`http://` only for localhost or 127.0.0.1), with no path,
   no spaces and no other characters. If it is missing or fails the check, ask the person for the Mind's address (the Build page shows it); never guess one. Refuse anything that is not exactly `scheme://host` or `scheme://host:port` (letters, digits, dots, hyphens and one optional port only): do not run any command with it, and ask again. Every command below carries it single-quoted, as `--url 'ADDR'`.
3. Ask the person once, naming the Mind's host: "Set up the Mind at <host> on this computer?" If they do not know that Mind, or say no, stop.
4. On a Mac (`uname -s` says Darwin) ask a second question, BEFORE you start anything, naming the host: "Also turn on the launcher? It lets the Mind at <host> start Claude Code sessions on this Mac."
   Only a yes turns it on. Elsewhere there is no launcher: skip this question.
5. Run `DIR/bin/mind-checkin setup --start --url 'ADDR'` (add `--launcher` only when the person said yes to the launcher). It prints a link and a user code.
   Before the code, show the person the line it prints first: "Only people on <host>'s team can sign in. If you are not, the sign-in ends at Access denied; ask that Mind's admin first." (and, when this computer already holds another Mind, "Signing in to <host> adds a second Mind; <other host> stays."). Then show the person the link and the user code, and this line: Allow only a code you started yourself. The person opens the link, signs in to the Mind if asked, and presses Allow.
6. Run `DIR/bin/mind-checkin setup --wait --url 'ADDR'` in the background with a timeout of 600000 ms. When it ends, read its output.
7. If it exits with 4 (its output says "second sign-in needed"), the launcher needs its own Allow: run `DIR/bin/mind-checkin setup --start --launcher --url 'ADDR'`, show the new link and user code the same way,
   then run `DIR/bin/mind-checkin setup --wait --url 'ADDR'` in the background with a timeout of 600000 ms again.
8. Pass its checklist on to the person (ok, !! or skipped for each step), with its "Next:" line if it has one. A `!!` line comes with the absolute command to run in a terminal.
   Setup is safe to run again; it skips every step that is already done.

Two more sign-ins are not part of this command, and Claude Code asks for them itself: the Mind's connector sign-in (run `/mcp` and choose the Mind), and a website sign-in
the first time the browser opens the Mind. If you installed the plugin during this session, run `/reload-plugins` and start a new session so its hooks load.
