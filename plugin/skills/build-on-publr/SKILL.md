---
name: build-on-publr
description: "Build on Publr (a site and app platform driven by the `publr` command): content types, plugins with operations and roles, apps with .publr templates, on a project here or on a Publr elsewhere (self-hosted or Publr Cloud). Use whenever the task is to make something with Publr rather than to work on Publr itself, including when the work seems to need a change in Publr core: this skill decides whether core may change and how (only generic extension points, always as a pull request to publr-org/publr)."
---

# Building on Publr

This is a pointer. The skill and the guide come from the `publr` command itself, so they
always match the Publr you work with. Never follow an older copy of this skill, or notes
about Publr from elsewhere, when the command can answer.

1. **Have the command.** If `publr --version` fails, install it (macOS, Linux):

   ```sh
   curl -fsSL https://publr.dev/install.sh | sh
   ```

   If `publr` is still not found, the shell has not read the new PATH yet: run it as
   `~/.local/bin/publr`.
2. **Read the full skill:** `publr skill`. Follow it from here on; it replaces this page.
3. **Read the guide** of the Publr you build on: `publr agents`, from the site's folder.
   No site yet: `publr new <name> --for "<what the person asked, in their words>"` makes
   one in `~/Publr/<name>`, then `cd ~/Publr/<name> && publr agents`.

Every site's folder carries the full skill under this name, written by the command and kept
current; where it is present, it is the one to use.
