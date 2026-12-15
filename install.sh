#!/bin/sh
# The publr command for your OS and CPU, on your PATH:
#   curl -fsSL https://publr.dev/install.sh | sh
# and, in the same step, a first site, made, started and opened, its last line the one to run
# next (an agent starts here):
#   curl -fsSL https://publr.dev/install.sh | sh -s -- new <name> --for "<what the person asked>"
#
# It makes, runs, clones and deploys Publr sites; each site runs the Publr release it pins,
# fetched by the command when first needed. On a Mac, Homebrew does the same:
#   brew install publr-org/tap/publr
#
# The command's folder goes on your PATH through your shell's profile (~/.zshrc, ~/.bashrc).
#
# Optional:
#   PUBLR_BIN_DIR=<folder>    where the command goes (default: ~/.local/bin)
#   PUBLR_VERSION=v0.1.0      a release of the command (default: latest)
#   PUBLR_BINARY=<file>       a publr command you built, copied instead of downloaded
#   PUBLR_FIRST_SITE=<name>   a first site made right after, in ~/Publr
#   PUBLR_FETCH=0             no Publr release fetched now (the first `publr new` does)
# Nothing is asked: it runs piped into sh, from an agent as from a person. In an agent's
# sandbox (no network, or no writes outside the project) run it outside the sandbox: it
# downloads, and writes ~/.local/bin, ~/Publr and the command's config folder.
# Run again to update the command; sites and the Publr releases they run stay as they are.
# With Publr Desktop installed it adds nothing: Desktop carries the command and updates it,
# and ~/.local/bin/publr is made a link to Desktop's if it is not one already.
#
# A server that only runs a site needs no command: download a Publr release for it from
# https://github.com/publr-org/publr/releases.
set -eu

# `new <name> [flags]`: the words `publr new` takes, run once the command is installed.
if [ "$#" -gt 0 ] && [ "$1" != "new" ]; then
    echo "publr: install.sh takes \`new <name> --for \"<what the person asked>\"\` or nothing" >&2
    exit 2
fi

repo="https://github.com/publr-org/cli/releases"
version="${PUBLR_VERSION:-latest}"
bin_dir="${PUBLR_BIN_DIR:-$HOME/.local/bin}"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

download() {
    case "$(uname -s)" in
        Darwin) os="macos" ;;
        Linux)  os="linux" ;;
        *) echo "publr: unsupported OS '$(uname -s)'; download a build from $repo" >&2; exit 1 ;;
    esac

    case "$(uname -m)" in
        arm64|aarch64) arch="aarch64" ;;
        x86_64|amd64)  arch="x86_64" ;;
        *) echo "publr: unsupported CPU '$(uname -m)'; download a build from $repo" >&2; exit 1 ;;
    esac

    file="publr-$os-$arch"
    if [ "$version" = "latest" ]; then
        url="$repo/latest/download/$file"
    else
        url="$repo/download/$version/$file"
    fi

    echo "publr: downloading $url"
    if ! curl -fsSL "$url" -o "$tmp/publr" || ! curl -fsSL "$url.sha256" -o "$tmp/publr.sha256"; then
        echo "publr: could not download $file from $repo ($version). In a sandbox with no network," >&2
        echo "       run this outside it. Or build one (zig build in cli) and run this with" >&2
        echo "       PUBLR_BINARY=<path to zig-out/bin/publr>" >&2
        exit 1
    fi

    expected="$(cut -d' ' -f1 < "$tmp/publr.sha256")"
    if command -v sha256sum >/dev/null 2>&1; then
        actual="$(sha256sum "$tmp/publr" | cut -d' ' -f1)"
    else
        actual="$(shasum -a 256 "$tmp/publr" | cut -d' ' -f1)"
    fi
    if [ "$expected" != "$actual" ]; then
        echo "publr: checksum mismatch, refusing to install" >&2
        exit 1
    fi
}

# Publr Desktop's command, when Desktop is installed: one `publr` per machine, Desktop's.
desktop_publr=""
for app in "/Applications/Publr Desktop.app" "$HOME/Applications/Publr Desktop.app"; do
    if [ -x "$app/Contents/MacOS/publr" ]; then
        desktop_publr="$app/Contents/MacOS/publr"
        break
    fi
done

if ! mkdir -p "$bin_dir" 2>/dev/null || [ ! -w "$bin_dir" ]; then
    echo "publr: $bin_dir cannot be written; in a sandbox, run this outside it" >&2
    exit 1
fi
if [ -n "$desktop_publr" ]; then
    if [ "$(readlink "$bin_dir/publr" 2>/dev/null || true)" != "$desktop_publr" ]; then
        rm -f "$bin_dir/publr"
        ln -s "$desktop_publr" "$bin_dir/publr"
    fi
    echo "publr: Publr Desktop already provides publr at $bin_dir/publr; nothing to install"
else
    if [ -n "${PUBLR_BINARY:-}" ]; then
        cp "$PUBLR_BINARY" "$tmp/publr"
    else
        download
    fi

    install -m 755 "$tmp/publr" "$bin_dir/publr"
    echo "publr: $("$bin_dir/publr" --version) in $bin_dir/publr"
fi

# On the PATH from the next terminal on: the line added to the shell's profile once, as
# other installers do. A shell already open (an agent's, usually: it runs the next command
# in the same one) does not read it, so it is told to call the command by its full path.
publr="publr"
case ":$PATH:" in
    *":$bin_dir:"*) ;;
    *)
        publr="$bin_dir/publr"
        line="export PATH=\"$bin_dir:\$PATH\""
        case "${SHELL:-}" in
            */zsh)  profile="$HOME/.zshrc" ;;
            */bash) profile="$HOME/.bashrc" ;;
            */fish) profile="$HOME/.config/fish/conf.d/publr.fish"; line="fish_add_path \"$bin_dir\"" ;;
            *)      profile="$HOME/.profile" ;;
        esac
        if grep -qsF "$line" "$profile"; then
            :
        elif mkdir -p "$(dirname "$profile")" 2>/dev/null &&
            printf '\n# publr\n%s\n' "$line" >> "$profile" 2>/dev/null; then
            echo "publr: added $bin_dir to your PATH in $profile"
        else
            echo "publr: $profile could not be written; add this line to your shell's profile:"
            echo "  $line"
        fi
        # With `new`, its last line names the command as this shell can run it.
        if [ "$#" -eq 0 ]; then
            echo "publr: new terminals find \`publr\`; this one does not yet: run it as $publr"
        fi
        ;;
esac

# The Publr release a new site runs, fetched now, so the install is the one step that needs
# the network: every step after it (`publr new`, building, running the site) works offline.
# PUBLR_FETCH=0 leaves it to the first `publr new`.
if [ "${PUBLR_FETCH:-1}" != "0" ]; then
    if ! "$bin_dir/publr" versions fetch; then
        echo "publr: no Publr release fetched yet; the first \`publr new\` fetches it"
    fi
fi

# `new <name> --for "<request>"` given: the site made, started and opened; `publr new` ends
# with the one line to run next.
if [ "$#" -gt 0 ]; then
    rm -rf "$tmp"
    trap - EXIT
    exec "$bin_dir/publr" "$@"
fi

site="${PUBLR_FIRST_SITE:-}"
if [ -n "$site" ] && [ "$site" != "-" ]; then
    "$bin_dir/publr" new "$site"
else
    # Publr Desktop offered in the command's words, when it is missing and there is a
    # screen (`publr new` offers it itself).
    if [ -z "${desktop_publr:-}" ]; then
        "$bin_dir/publr" desktop invite || true
    fi
    echo
    echo "Next: $publr new <name> --for \"<what the person asked>\""
fi
