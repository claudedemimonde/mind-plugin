---
name: add-test-repo
description: Use when the user says "/add-test-repo", "add <repo> to the test PCs", or "let <repo> run Studio tests on the pool". Lets another GitHub repo run Studio tests on the pool's Studio test PCs with scripts/pm-add-test-repo, or queues a to-do for the Mind operator when this person cannot run it.
---

# /add-test-repo: let a repo run Studio tests on the pool

One script does it: `scripts/pm-add-test-repo owner/repo` in a project-mind checkout (INSTALL.md "Add a repo to the Studio test PCs"; DESIGN.md "Adding a repo to the Studio test PCs"). The repo is `owner/name`, lowercase. Ask for it if the person did not give one.

## 1. Can this person run it?

The script needs both of these:
- a project-mind checkout (`scripts/pm-add-test-repo` exists), and
- Mind-operator access to the VM: `gcloud` signed in, and `gcloud --project project-mind-498722 compute ssh project-mind --zone us-central1-a --tunnel-through-iap --command true` works (the same access `scripts/pm-mind-logs` uses).

Check both yourself. If either is missing (a contractor, a laptop without the checkout), do not try. Raise one Mind to-do with `raise_decision`, `kind: "do"`, no `ownerSub` (the Mind's default owner gets it). Title: "Add owner/repo to the Studio test PCs". `context`: who asked and why. Step: the exact command, `scripts/pm-add-test-repo owner/repo --dry-run`, then `scripts/pm-add-test-repo owner/repo`. Tell the person it is queued and the operator will do it. Stop there.

## 2. Dry run

Run `scripts/pm-add-test-repo owner/repo --dry-run`. It changes nothing. Show the person:
- the Studio PCs it will add (a PC marked phone is skipped: it takes no Studio tests),
- the env check: any of `TASK_ASSIGN_REPOS`, `SHIP_REPOS`, `TASK_ASSIGN_TRUSTED` on the VM that lacks the repo.

If the script refuses (bad repo, no PC found, repo does not share a Mind with the home repo), say what it printed and stop.

## 3. Missing env lines

The script never edits the VM env. If it printed `MISSING` lines, the operator does this (do not do it for them, and never print or paste the secrets in that file):
1. Add the exact line the script printed to `deploy/gce/gce.env.tpl`. That file is gitignored and holds secrets: edit only that one line with a small edit, never rewrite the whole file, never show the file.
2. Deploy: `deploy/gce/gce-deploy --tag current`.
3. Run the dry run again; every list should say `has owner/repo`.

`SHIP_REPOS` ends with `@<fallback-login>` in the printed line: fill that in (copy it from another entry). `TASK_ASSIGN_TRUSTED` copies the home repo's logins: trim it to who may ask.

## 4. Apply

Run `scripts/pm-add-test-repo owner/repo` (no `--dry-run`). It shares each Studio PC, waits about 35 seconds for the Mind's PC list, then re-reads the registry. Hosts and runners need no edit or restart.

If it reports the repo needs a base-map release, say so and give the steps it printed. Say only what the script reports. If it does not mention a base map, do not bring it up.

## 5. Verify

Every PC must print `ok: <pc> serves owner/repo`. A `MISSING` line means that PC is not updated: run the script again (it is safe to repeat). Then suggest one `request_test_run` of a real scenario in that repo, so the first run proves the whole path. Do not queue it unless the person agrees.
