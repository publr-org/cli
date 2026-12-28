# publr

One command for Publr sites on this computer and on Cloud. It makes, runs, clones and
deploys sites; each site runs the Publr release it pins (`.publr = "0.6.4"` in its
`publr.zon`), fetched and checked by the command when first needed. Inside a site's folder
every other command goes to that site's Publr, so `./publr` is never typed.

```
publr new shop            a site in ~/Publr, started, the admin opened signed in
publr ls                  every site: on this computer (and where each stands against Cloud), on
                          Cloud, and the self-hosted ones this computer is signed in to
publr start|stop|restart  one or more sites (stop --all)
publr open shop [path]    the admin in your browser, signed in (--print: just the link)
publr logs shop           the end of its server log
publr rm shop [--yes]     stop it and move it to its folder's .trash
publr rename shop store   its folder renamed (running: restarted); a Cloud site on Cloud
publr cloud login         this computer signed in to Cloud, Publr Desktop with it
publr upgrade shop        moved to the newest Publr its host runs, once it checked a copy of it
                          (--check: only say what would stop it; --prompt: that for an agent)
publr init [<path>]       a folder made a site, or an existing one listed
publr config              the default folder and the other folders
publr versions            the Publr releases kept, which site runs which
cd ~/Publr/shop && publr content list    handed on to the site's Publr
```

Install: `brew install publr-org/tap/publr`, `curl -fsSL https://publr.dev/install.sh | sh`,
or Publr Desktop, which carries the same command and puts it on the PATH when it starts.

For agents: `publr.app/agents` and `publr.app/llms.txt` (in the website, `site/apps/www`)
send an agent to the command, which carries the skill (`skills/build-on-publr/`, printed by
`publr skill`, written into every site's folder) and its Publr's guide (`publr agents`).
Skill directories carry a stub of it instead (`plugin/skills/build-on-publr/`) that installs
the command and hands over to `publr skill`, so no listing falls behind a release:

```
/plugin install build-on-publr --marketplace publr-org/cli     Claude Code
npx skills add publr-org/cli                                   skills.sh, for most agents
```

Config lives in `~/Library/Application Support/Publr` (macOS) or `~/.config/publr`
(`$PUBLR_CONFIG` overrides): `config.zon`, the releases kept (`versions/`), the sign-on key
every local site trusts, the helper's log. The helper (signing a site's admin in again when
its session ends) runs per config, on a port worked out from the config's folder (9100 to
9999), so a test's config never answers for yours; starting a site sets it to trust its own
config's helper and key again when it trusts another, and a helper left by a rebuilt binary
is replaced. Each site keeps what this computer knows of it
(port, name, process) in its own `.publr/local.json`. A port is chosen under a lock in the cache
(below), shared by every config, so two `publr` processes never give two sites the same one.

Each local site is at a name of its own, `http://<name>.localhost`, its admin at
`http://admin.<name>.localhost`: a browser keeps a host's cookies for every port, so sites
sharing `localhost` filled each other's requests with their cookies. Starting a site starts
the router (`publr router`, in the background) on port 80, one for the whole computer: it
reads each request's `Host`, finds the site's port in `routes/<name>` in the computer's cache
folder (`~/Library/Caches/Publr/routes`, or `$PUBLR_CACHE_DIR/routes`, shared by every config
as port 80 is) and passes the connection there both ways as it is, WebSockets and streams
included. It answers only this computer. A name is given once and kept; a second site of the
same name gets `<name>-2`. Where port 80 cannot be had (another program holds it; Linux keeps
it for root), sites are at their names on their own ports, `http://<name>.localhost:<port>`.
A site left running by an older `publr` is routed as it runs, no restart, the next time
`publr ls` lists it or any site starts. Its server still knows itself by its port, so the
router asks it at those names (`Host`, `Origin`, `Referer`) and turns its redirects back to
the plain ones, one request a connection; links in its pages keep the port until `publr
start` starts it again at its own addresses. Routes of folders deleted or renamed by hand
go then too.

## Building

`zig build` (Zig 0.17.1) puts the command in `zig-out/bin/publr`; `zig build test` runs the
tests and the options rule of Publr's tidy (it reads `../publr/scripts/tidy.zig`). Desktop
links the core as the `publr_cli` module, which carries no compiler.

The command carries Zig's compiler for `plugin build` and `publr zig` (`publr_zig`,
`../lib/zig`: no LLVM, wasm32 only, about 8 MB packed). Building it takes minutes, so for
this computer the build takes `../lib/zig/zig-out/toolchain.tar.gz` when it is there
(`zig build toolchain` in lib/zig makes it); `-Dtoolchain-archive=<file>` names another, for
another target. It is written out once into `~/Library/Caches/Publr` (macOS) or
`~/.cache/publr` (`$PUBLR_CACHE_DIR` overrides).

`publr plugin build --name <n>` asks the Publr the site runs for the build (`plugin
prepare`: its SDK, the plugin's docs, views and the interfaces it builds against, and the
compiler's arguments), compiles, then has that Publr check the module (`plugin check
--file`) and install it. For a site elsewhere (`--site`) that Publr is a copy of the release
the site runs, and the module goes up in pieces.

`publr plugin module --name <n> --out <file>` writes a plugin the site has installed to a
file, for a build to take with `--with`: the command asks the site's `plugin module` for
every piece, decodes them and checks the size. Without `--out` it is Publr's, handed on.

`publr media add --file <path>` adds a file on this computer to a site's library: the site
never reads this disk. For a site elsewhere (`--site`) the bytes go to its `/media/upload`
with this computer's token; for the site here they are put where its uploads arrive and its
own `media upload` takes them in. With `--as-admin` it is Publr's, handed on.

Releases: Actions → Release (`.github/workflows/release.yml`) publishes the four binaries,
`install.sh` and `SHA256SUMS`, then rewrites the Homebrew formula
(`packaging/homebrew/publr.rb`) in `publr-org/homebrew-tap`.
