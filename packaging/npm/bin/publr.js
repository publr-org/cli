#!/usr/bin/env node
// `npx @publr/cli ...`: the publr command, installed by https://publr.dev/install.sh the first time
// (macOS, Linux), then run with the same arguments. The command itself is not JavaScript; this
// package only finds or installs it. The same script is in packaging/pypi and packaging/crates.
"use strict";

const { spawnSync } = require("node:child_process");

const script = `bin="\${PUBLR_BIN_DIR:-$HOME/.local/bin}/publr"
if [ ! -x "$bin" ]; then
    echo "publr: installing the publr command from https://publr.dev/install.sh" >&2
    curl -fsSL https://publr.dev/install.sh | sh >&2
fi
[ -x "$bin" ] || { echo "publr: the install did not finish; see https://publr.app/agents" >&2; exit 1; }
exec "$bin" "$@"`;

if (process.platform === "win32") {
    console.error("publr: the publr command runs on macOS and Linux; see https://publr.app/agents");
    process.exit(1);
}

const run = spawnSync("sh", ["-c", script, "publr", ...process.argv.slice(2)], { stdio: "inherit" });
if (run.error) {
    console.error(`publr: ${run.error.message}`);
    process.exit(1);
}
process.exit(run.status === null ? 1 : run.status);
