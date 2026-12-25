---
name: deploy-app
description: Put an app or website online at its own permanent address, with an optional PostgreSQL database, and look after apps that are already online. Use when the user asks in any words or language to put something online, deploy, publish, host or share what they built ("put this online", "stell das online", "mach das live"), to update, fix, undo, stop, check or delete an online app, or asks about its data. Also use it before building an app that may go online, to see what can run, and when you finish a small app or website, to offer putting it online. Not for temporary previews of a git worktree. Always use it before touching anything about an online app.
---

# Put apps online

Apps run in a separate container, next to a PostgreSQL server. You reach them only through the MCP tools of `family-apps`
(`deploy_app`, `list_apps`, `open_page`, ...) if you have them, or else through this command. Both do the same:

```sh
A="python3 $HOME/.agents/skills/deploy-app/scripts/apps.py"
$A deploy FOLDER --name shopping-list    # first time; later just: $A deploy FOLDER
$A list
$A status NAME          # link, versions, backups, names of settings
$A rollback NAME        # previous version; does not change data
$A restart NAME

# These need the user's approval, see below
$A logs NAME --reason "..."
$A fetch NAME /path --reason "..."     # load a page of the online app
$A sql NAME "SELECT ..." --reason "..."
```

Most users are not developers. Do the technical work yourself, speak their language, and answer with the link instead of
build details.

## Live data needs the user's approval

Pages, logs and the database of an online app can contain personal data. So `fetch`, `logs`, `sql`, `restore` and `delete`
do nothing at first and print a link instead.

1. Before asking, try without live data: deploy output, `status`, and running the app locally with made-up data.
2. Give a reason the user understands, in their language: one short sentence, at most 200 characters.
   The user does not see SQL, so for `sql --write` the reason must say exactly which data changes. Read as little as
   possible, for example a count or single columns instead of `SELECT *`.
3. Give the user the link in a message they can see. They open it in their own browser, never in a browser you control.
   Never open the link yourself.
4. Notice the decision yourself: run the `wait` command that is printed with the link. It ends when they have decided. If a
   background command wakes you up when it ends, start it in the background and end your turn with the link. Otherwise send
   the link first, for example with a tool that shows a message, then run it with a long timeout, and again if it is cut off.
5. When it says approved, repeat exactly the same command. What they approve:
   - `fetch`: only this exact path, for 1 hour. Prefer this when one page is enough.
   - `logs`, `sql` and `fetch --all`: reading everything in that app for 1 hour, so all pages, read-only SQL and the logs.
   - `sql --write`, `restore`, `delete`: exactly this command, once.
6. If they refuse, accept it. Never get at live data another way, such as deploying code that prints, sends or shows it.
7. Do not repeat personal data in your answer or write it to files unless the user asked for exactly that.

## Rules that keep apps working

1. **Run `$A list` first.** Use a new name for a new app. Never pass `--update`, `delete`, `restore` or `sql --write`
   unless the user clearly asked for exactly that app to be replaced or its data changed. Say first what will be lost.
2. **Work on the source folder, then deploy.** Keep one folder per app in `/workspace` and do not delete it: the server
   does not give the source back. There is no way to edit a running app, and none is needed. The file `.deploy-app.json`
   ties the folder to its app: keep it. To build a variant from a copy of the folder, deploy the copy with a new `--name`.
3. **Test locally before you deploy.** Start the app with `PORT` and `DATA_DIR` set and open it. Use the PostgreSQL in
   your own container (`127.0.0.1`) for development, never the live data.
4. **Read the result.** `deploy` starts the new version next to the old one and switches only if it answers. If it fails,
   the old version is still online: fix the cause and deploy again. Do not work around the check, for example with a
   `--health` page that always succeeds.
5. **Do not open the app after each deploy.** `deploy` has already checked that it answers. Ask the user to have a look. If
   something is broken, run `$A rollback NAME` first and look for the cause afterwards.
6. **Change the database carefully.** For a moment, the old and new version use it together, and a rollback does not undo
   changes to it. So only add tables and columns. Remove or rename in a later deploy, when nothing uses the old ones.
7. **Leave other apps alone.** A task about one app never needs changes to another.

## Before you build

Read [capabilities.md](capabilities.md) (also: the MCP tool `capabilities`, or `$A capabilities`) before you choose a
language or plan an app that may go online. It says what can run, how an app connects to its data, and what is not
possible, such as scheduled jobs or knowing who the visitor is.

Everyone with an account on this server (Pocket ID) can open every app. Tell the user this before you put something online that holds
personal data, and offer to build a login into the app.

## Offer it

When you finish a small app or website for the user that has no home of its own yet, offer in one sentence to put it
online. Never deploy without a yes. Do not offer it for projects that are already deployed some other way.

## Database and settings

- `$A sql` reads the live database. Changes need `--write`, which takes a backup first. Both need approval.
- Set secrets with `$A env NAME --file FILE` or `--set KEY=VALUE`, and do not repeat them in your answer.

## Backups

Data is backed up daily, and before every deploy, `restore`, `sql --write` and `delete`; the last 7 of each are kept.
`$A backup NAME` makes one now. `$A restore NAME BACKUP` replaces all data of the app, so everything entered since then is
gone from the app. The copies are on the same machine, so important data also needs an export.
