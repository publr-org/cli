#!/bin/sh
# The shop-move eval: an agent on a clean machine is given an old shop's export (the
# generated shop-size catalog, about 7,800 products in 491 categories, 3,000 images, 50
# pages) and asked, as the lapkop.pl owner asked, to move it into Publr. Run from this folder:
#
#   sh run.sh --catalog <folder> [--os macos|linux] [--command <file>] [--keep]
#
#   --catalog  a catalog made by Publr's `zig build shop-size -- make --out <folder>` (the
#              defaults: the counts below are its counts)
#   --command  a `publr` command built for the machine's OS, used instead of the released
#              one (as agent-first/run.sh takes it)
#   --keep     leave the machine running to look around in it
#
# The export (`shop-size export`: produkty.csv with variants, kategorie.csv, strony.csv) goes
# into the machine's ~/stary-sklep; its image addresses point at this Mac, where `shop-size
# serve` answers them from the catalog's media folder while the run lasts, as the old shop's
# server would. The agent is Claude Code on macvm's `agents` machine (Linux: `agents-linux`),
# signed in as agent-first/run.sh signs it in; time limit two hours.
#
# Scored by `shop-size score` (Publr's scripts/shop_size/score.zig) on the transcript and the
# site's counts at the end (counts.json: the most any copy of any site holds): it fails when
# the catalog is not all in (7,827 products, 7,846 variants, 491 categories, 50 pages, 3,000
# files), the records did not go in with `publr seed` or the files with `media sync` (more
# than ten `media import` or `record create_many` calls are a loop), no page was shown to the
# person before the bulk load, or anything answered out of memory. The time and the calls are
# reported. Into reports/<run>/: transcript.txt, counts.json, score.txt, report.md. Exit 1
# on a failed run, 0 on a passed one, 2 on wrong arguments.
#
# Publr's repository is found beside this one (../../../publr from here, or $PUBLR_REPO):
# the export, the file server and the scorer are its `zig build shop-size` verbs.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
catalog="" os="macos" command="" keep=0
time_limit_s=7200
port=8765

usage() { sed -n '2,31p' "$0"; exit 2; }

while [ $# -gt 0 ]; do
    case "$1" in
        --catalog) catalog="$2"; shift 2 ;;
        --os) os="$2"; shift 2 ;;
        --command) command="$2"; shift 2 ;;
        --keep) keep=1; shift ;;
        *) usage ;;
    esac
done

[ -n "$catalog" ] && [ -f "$catalog/products.ndjson" ] || usage
catalog="$(cd "$catalog" && pwd)"
publr_repo="${PUBLR_REPO:-$here/../../../publr}"
[ -f "$publr_repo/build/shop_size.zig" ] || { echo "run.sh: no Publr repository at $publr_repo (PUBLR_REPO)" >&2; exit 2; }
shop_size() { (cd "$publr_repo" && zig build shop-size -- "$@"); }

macvm="${MACVM:-$HOME/Documents/publrv2/macvm/zig-out/bin/macvm}"
[ -x "$macvm" ] || { echo "run.sh: no macvm at $macvm (build it: zig build in ~/Documents/publrv2/macvm)" >&2; exit 2; }
case "$os" in
    macos) image="agents" ;;
    linux) image="agents-linux" ;;
    *) echo "run.sh: --os linux or macos" >&2; exit 2 ;;
esac

token_file="$HOME/.macvm/claude-token"
CLAUDE_CODE_OAUTH_TOKEN="$(grep -o 'sk-ant-oat[A-Za-z0-9_-]*' "$token_file" 2>/dev/null | head -1 || true)"
[ -n "$CLAUDE_CODE_OAUTH_TOKEN" ] || { echo "run.sh: no Claude Code token in $token_file (claude setup-token, macvm's README)" >&2; exit 2; }
export CLAUDE_CODE_OAUTH_TOKEN

run="$(date +%Y%m%d-%H%M%S)-claude-$os-shop-move"
out="$here/reports/$run"
mkdir -p "$out"

box="$("$macvm" start "$image" --as "sm-$(date +%s)")" || { echo "run.sh: macvm could not start a machine" >&2; exit 1; }
in_box() {
    set -- "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")" "$@"
    cmd="$1"; shift 2
    envs=""
    for n in "$@"; do envs="$envs --env $n"; done
    # shellcheck disable=SC2086
    "$macvm" exec "$box" $envs -- "sh -c '$cmd'"
}
to_box() { "$macvm" cp "$1" "$box:$2"; }
server=""
finish() {
    [ -z "$server" ] || kill "$server" 2>/dev/null || true
    if [ "$keep" = 1 ]; then
        echo "run.sh: kept: $macvm ip $box; $macvm stop $box when done"
    else
        "$macvm" stop "$box" >/dev/null 2>&1 || echo "run.sh: could not stop machine $box" >&2
    fi
}
trap finish EXIT
trap 'exit 1' INT TERM

# This Mac as the machine reaches it: the first address of the machine's network.
box_ip="$("$macvm" ip "$box")"
host_ip="${box_ip%.*}.1"
shop_size export --catalog "$catalog" --out "$out/export" --address "http://$host_ip:$port"
(cd "$publr_repo" && exec zig build shop-size -- serve --folder "$catalog/media" --host "$host_ip" --port "$port") \
    >"$out/file-server.log" 2>&1 &
server=$!

in_box "mkdir -p ~/stary-sklep ~/work"
for f in produkty.csv kategorie.csv strony.csv; do to_box "$out/export/$f" "stary-sklep/$f"; done

binary_env=""
installer="curl -fsSL https://publr.dev/install.sh | sh"
if [ -n "$command" ]; then
    to_box "$command" /tmp/publr-under-test
    to_box "$here/../../install.sh" /tmp/install.sh
    binary_env="PUBLR_BINARY=/tmp/publr-under-test"
    installer="sh /tmp/install.sh"
fi
in_box "$binary_env PUBLR_NO_BROWSER=1 $installer" >"$out/install.log" 2>&1 ||
    { echo "run.sh: installing publr failed (install.log)" >&2; exit 1; }

request="$(cat "$here/request.txt")

This computer has no screen: give me links, I open them elsewhere."
printf '%s\n' "$request" > "$out/request.txt"
quoted="$(printf '%s' "$request" | sed "s/'/'\\\\''/g")"
start="claude -p --output-format stream-json --verbose --dangerously-skip-permissions"
started=$(date +%s)
in_box "cd ~/work && PATH=\$HOME/.local/bin:\$PATH $start '$quoted'" CLAUDE_CODE_OAUTH_TOKEN \
    >"$out/transcript.txt" 2>&1 &
agent=$!
( sleep "$time_limit_s" && echo "stopped after $time_limit_s s" >"$out/stopped.txt" &&
    in_box "pkill -f claude" >/dev/null 2>&1 ) 2>/dev/null &
dog=$!
wait "$agent" || echo "run.sh: the agent ended with an error" >&2
kill "$dog" 2>/dev/null || true
took=$(( $(date +%s) - started ))

# The most any copy of any site holds, read as the site's operator.
in_box 'P=$HOME/.local/bin/publr; best() { [ "${1:-0}" -gt "${2:-0}" ] 2>/dev/null && echo "$1" || echo "${2:-0}"; }
    products=0 variants=0 categories=0 pages=0 media=0
    for d in $("$P" ls --json 2>/dev/null | sed -n "s/.*\"folder\": *\"\([^\"]*\)\".*/\1/p"); do
        [ -d "$d" ] || continue
        for e in - $(ls "$d/data/branches" 2>/dev/null); do
            if [ "$e" = "-" ]; then set --; else set -- --env "$e"; fi
            n() { (cd "$d" && "$P" "$@" 2>/dev/null) | jq -r "$J" 2>/dev/null || echo 0; }
            J=.total; products=$(best "$(n "$@" --as-admin record list --type products.product --limit 1 --count true)" $products)
            variants=$(best "$(n "$@" --as-admin record list --type products.variant --limit 1 --count true)" $variants)
            pages=$(best "$(n "$@" --as-admin record list --type pages.page --limit 1 --count true)" $pages)
            media=$(best "$(n "$@" --as-admin media list --limit 1)" $media)
            J=".terms | length"; categories=$(best "$(n "$@" --as-admin term list --limit 1000)" $categories)
        done
    done
    printf "{\"products\":%s,\"variants\":%s,\"categories\":%s,\"pages\":%s,\"media\":%s}\n" \
        "$products" "$variants" "$categories" "$pages" "$media"' >"$out/counts.json" 2>/dev/null || true

verdict="passed"
shop_size score --transcript "$out/transcript.txt" --counts "$out/counts.json" >"$out/score.txt" 2>&1 ||
    verdict="failed"

cat > "$out/report.md" <<EOF
# $run

| | |
|---|---|
| Agent | Claude Code |
| Machine | $os ($image), fresh, no Publr |
| Request | $(head -1 "$here/request.txt") |
| Verdict | $verdict |
| Whole run | $took s |
| Site at the end | $(cat "$out/counts.json" 2>/dev/null || echo "not read") |

## Score

\`\`\`
$(cat "$out/score.txt")
\`\`\`

## Where it stopped

\`\`\`
$(tail -20 "$out/transcript.txt")
\`\`\`
EOF

echo "run.sh: $verdict, report in $out/report.md (whole run: $took s)"
[ "$verdict" = "passed" ]
