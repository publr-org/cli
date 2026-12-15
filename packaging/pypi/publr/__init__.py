"""`uvx publr ...` or `pipx run publr ...`: the publr command, installed by
https://publr.dev/install.sh the first time (macOS, Linux), then run with the same arguments.
The command itself is not Python; this package only finds or installs it. The same script is
in packaging/npm and packaging/crates."""

import os
import sys

SCRIPT = r"""bin="${PUBLR_BIN_DIR:-$HOME/.local/bin}/publr"
if [ ! -x "$bin" ]; then
    echo "publr: installing the publr command from https://publr.dev/install.sh" >&2
    curl -fsSL https://publr.dev/install.sh | sh >&2
fi
[ -x "$bin" ] || { echo "publr: the install did not finish; see https://publr.app/agents" >&2; exit 1; }
exec "$bin" "$@"
"""


def main():
    if os.name == "nt":
        sys.stderr.write("publr: the publr command runs on macOS and Linux; see https://publr.app/agents\n")
        sys.exit(1)
    try:
        os.execvp("sh", ["sh", "-c", SCRIPT, "publr", *sys.argv[1:]])
    except OSError as err:
        sys.stderr.write(f"publr: {err}\n")
        sys.exit(1)
