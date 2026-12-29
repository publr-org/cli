---
name: build-on-publr
description: "Build on Publr (a site and app platform driven by the `publr` command): content types, plugins with operations and roles, apps with .publr templates, on a project here or on a Publr elsewhere (self-hosted or Publr Cloud). Use whenever the task is to make something with Publr rather than to work on Publr itself, including when the work seems to need a change in Publr core: this skill decides whether core may change and how (only generic extension points, always as a pull request to publr-org/publr)."
metadata:
  internal: "true"
---

# Building on Publr

Publr is a small core plus everything else as plugins on the same SDK a third party uses.
A project is **content** people manage in the admin, **plugins** (content types,
operations, roles: what is stored and done) and **apps** (what people use at an address:
templates read at runtime, never compiled). It is never a modified core.

## Start here, every time

1. **Find the site.** Run the `publr` command on the PATH (Homebrew
   `brew install publr-org/tap/publr`, `curl -fsSL https://publr.dev/install.sh | sh`, or the
   one Publr Desktop installs). Never `./publr` or a binary inside a site's folder.
   - A folder with `publr.zon` (or a folder below one) is a site on this computer. Every
     command that is not the `publr` command's own (`new`, `ls`, `start`, `open`, …) goes to
     the Publr release that site runs, in the site's folder: `publr content list` from there
     is all it takes.
   - A folder with `.publr/site` builds the Publr that file names, running elsewhere (a
     server, Publr Cloud): every command from the folder goes to that site, no address or
     flag needed.
   - Neither: `publr ls` lists the person's sites, here, on Cloud and self-hosted; ask which one, or
     make one with `publr new <name> --for "<what the person asked, in their words>"`: it picks the preset,
     answers the marketplace plugins that fit and starts the plan in `.publr/plan.md`.
     `--like <site>` starts it with another site's apps, design system and plugins, no
     content.
   - **A new project is a new site.** In a site's folder, a request that sounds like another
     project (another business, "a new site for…", a shop when this site is a portfolio):
     ask the person whether it is a new site or part of this one before changing anything.
     A new site is `publr new` (it makes its own folder, never one inside this site), never
     an app added here unless they say so.
2. **Find what the task needs:** `publr find "<what you want to do>"` answers the commands
   and guide entries that fit, from the Publr in front of you. It matches English words only:
   describe the task in English, translating your person's words. Read the entries it names.
   `publr agents start` is the guide's one-screen start.
   The whole guide is `publr agents` (its SDK, its permissions, how plugins and apps are
   built); where it and this skill differ, it wins.
3. **Find where the project runs.**
   - Here: `publr agents` ends by saying whether this site's server runs and at which
     address (what to open in a browser). If none runs, `publr start` runs it in the
     background (`publr open` opens its admin, signed in). While it runs, every other command
     from this folder goes to it: no address or flag needed.
   - **Every session is a branch**, here and elsewhere: never change the live site. First
     `publr branch create --name "<the task>"` (it answers `name`, `address`: the
     preview, and `review`); give the person the preview link (`address`) at once, as it shows
     the work while you build. On a site on this computer, `create` also makes the site's
     own address and its admin show the branch, with a bar saying it is your session, until
     it is merged or discarded: the person opens the site as always and watches; what they
     change in that admin goes into your session. Nothing to do for it, and the live site
     stays live. Then `publr branch locate --name <name>` for its
     `folder`: every file you write (`apps/`, `plugins/`, `publr.zon`) goes there. Run each
     command from the site's folder with `--env <name>` first (`publr --env <name>
     record list`, `publr --env <name> plugin build --name <plugin>`). When done, end with
     what `publr --env <name> done "<what was built, one or two lines>"` prints, as it is:
     the preview, the review link and the admin. `publr open <review>` opens it for the
     person, signed in. They merge it in one click.
   - **No screen:** when your person cannot open this computer (a server, a machine over
     SSH, a hosted agent), run `publr deploy` before the branch: it prints a link your person
     opens, wherever they are, to approve this computer, then puts the site on Publr Cloud
     (free on `.publr.app`) and the folder becomes a copy of it, so you work there and end
     with the review link `publr push` prints. Never open a tunnel (cloudflared, ngrok):
     it puts the admin on the internet.
   - Elsewhere (a server, Publr Cloud): a folder set up from the site's Overview is signed
     in and names it in `.publr/site`. Any other: `publr login <address>` prints a link its
     owner approves in that Publr's admin; then `publr --site <address> <command>`. Never
     ask for a password or a token.
   - To build on a site elsewhere (Publr Cloud or another server), work in a copy of it:
     `publr clone <address>` brings it down into a folder of its own, you work there, and
     `publr push` sends the work up as a branch for review (the folder is the branch: make
     none in it). When done, give the person the review link `push` prints.
4. **Ask, then plan, before code.** Ask the person first: what the site is for, what it must
   do (sell, take bookings, send mail?) and, when the command says the site has no admin of
   theirs yet, the email they sign in with. Then say what the people running the site will
   see in the admin and what visitors will see, in `.publr/plan.md` (`publr new --for` starts
   it with what was asked and the plugins that may fit), and the journeys people make on the
   site from start to end, in plain words: each becomes a test. Agree both with the person
   you work for.
5. **Work outside, hand Publr the result.** Do the work you can outside Publr with your own
   tools: download files, scrape, convert, clean and shape the data, in a folder of your
   own. Hand Publr the finished result through the `publr` command: `publr seed --file` for
   records, the media folder and `media sync` for files. Publr stores, checks and serves; it
   is not your downloader or your script runner. Records: shape them into one file (a JSON
   array of documents, or one a line, each as `record create` takes it), then
   `publr --env <name> seed --type <type> --file <path> --publish`: it sends them in batches,
   each all or nothing, and stops at a refused one, naming it. Never pass many documents on
   the command line yourself: a long command passes the system's limit.
6. **Show the person something first.** On a large import (a shop moved in, a catalogue):
   import a handful, build the product page and the listing on the branch, give the person
   the preview, then load the rest.

## Decide where each need goes

Walk this ladder for every requirement. Stop at the first rung that works.

1. **It already exists.** First `publr find "<what you want to do>"`: the commands and guide
   entries that fit the task. Then `publr <namespace> <verb> --help` on what it found,
   and the plugins installed (`publr plugin list`). Your commands run as the site's agent
   device, here and elsewhere: never pass `--as-admin` or `--as`, which are the person's.
   **Core first.** The website starter already has `pages`, for the site's pages. Content
   types, settings, media and prices need no plugin. Install any other plugin only when the
   request names what it does (selling, bookings, sending mail, several
   languages or currencies), never because it may be needed later. Tell your person each one
   you install and why, in their words.
   **Then Publr's marketplace.** When the request needs such a feature, do not rebuild what a
   plugin gives. Ask:
   `publr plugin find --request "<what your person asked, in their words>"`, then
   `publr plugin install --name <name>` for each plugin it answers that the request needs
   (its requirements come with it; read its `scope`, what it is not for). Each answers at
   once with an id; `publr job answer --id <id>` reads what landed, `waiting` until it does.
   Use what they bring; build only what none of them gives.
2. **It is content.** A content type, a field, a settings type: made with
   `publr content_type create --definition '<json>'` (`publr content_type create --help`
   shows the definition) and edited in the admin. No plugin and no code for that. Only
   when code must come with the type (operations on it, hooks, rules beyond its fields'
   validation) does a plugin declare it, as a `publr.record.define` in its one
   `publr.plugin.define` registration. The site's own settings (name, phone, opening
   hours) are a settings type made the same way (`"kind":"settings"`). Never a table of
   your own.
   Prices are `money` fields (any currency, written by core), pictures `media`, links to
   other records `reference`; a shop's currency is set on `orders`, which comes with
   selling. Categories, tags and any shared list records are filed under are a
   **taxonomy** (`publr taxonomy create`; in a plugin `publr.taxonomy.define`), never a
   text field. Read the `hints` a command answers: each names an API that fits a field
   better.
   **A page's words and pictures are content too,** also when you move, copy or rebuild a
   site or make one from a design: the markup goes in templates and components, each text
   and picture in a field the owner edits (a group for a section, a repeater for cards or
   steps, `media`, `reference`; `richtext` only for a body whose shape the writer decides).
   Never paste a page's HTML into a record: `set:html` is the last resort.
3. **It is a page.** A template in an app, a dynamic island for what is per visitor. A new
   frontend is a new app in the same project.
4. **It is behaviour.** An operation in a plugin (`publr.operation.define`, its words in
   doc comments), built with `publr plugin build` after `publr plugin check --dir
   plugins/<name>` passes. An operation is `<plugin>.<verb>`; one an app's visitors call
   says `.untrusted_callers = true`, and the app's pages reach it at
   `<mount>/_actions/app.<plugin>.<verb>` (there is no `_api` address). An app reaches
   every plugin unless its `app.zon` lists `.plugins` to fence it in.
5. **Only core can make it possible.** A missing capability or extension point, never a
   missing feature of your project. Name the gap to the person, then follow
   [references/core-changes.md](references/core-changes.md).

Most needs stop at 2, 3 or 4. Reaching rung 5 is rare and must be justified in writing.

## Never

- Edit Publr core to make the project work, or ship a patched copy of it.
- Grant a plugin a permission yourself, or approve anything for the person: they approve
  in the admin. Finish by saying what waits and where.
- Delete anything for good on someone's behalf (a content type, a user, a plugin, records
  purged). A device is refused it anyway; say what should go.
- Keep a secret in the database, an app, a plugin's source or the repository.
- Weaken a check, a test or a permission to make something pass.

## When something does not work, or the person has feedback

When the person says something is wrong, slow or missing in Publr, or wants to give
feedback: write your notes (what they asked; what you did, in order; what did not work and
how you got around it; what you looked for and did not find, `publr find` searches
included; what was surprisingly good), then `publr report "<their words>" --notes <file>`.
It packs the session and says what is in it, sending nothing. Show them; only when they
say yes, `publr report --send <file>`, and give them the report id it answers.

## Checklist before finishing

- [ ] Every requirement sits on the lowest rung of the ladder that works.
- [ ] No file of Publr core changed, or each change is a pull request per
      [references/core-changes.md](references/core-changes.md).
- [ ] The rules in `publr agents` ("How to build well") hold for every plugin and app.
- [ ] Every operation and field has its doc comment words; a call without permission is
  denied and changes nothing.
- [ ] `publr plugin check --dir plugins/<name>` passes for every plugin.
- [ ] The admin and the pages match what was agreed, checked in a browser.
- [ ] Every agreed journey is a test in the site's `tests` folder and `publr test` passes;
      what it lists as reached by no test is tested, or the person knows why not.
- [ ] The work is in a branch, and your last message gives its review link.
- [ ] What waits for the person (permissions, drafts to publish, a branch to merge) is listed for them.
