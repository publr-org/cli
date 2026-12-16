#!/bin/sh
# Dawid's verdict on one run, next to the harness's: after reading its timeline.md (and the
# site, when the machine was kept), he says whether the run passed and why.
#
#   sh judge.sh <run folder> passed|failed "<note>"    # reports/<run>, or only <run>
#
# Written: "judged": {verdict, note, at} in the run's run.json (made first with record.sh
# when missing), a "Judged" row under "Verdict" in its report.md, and the verdict in the
# "Judged" column of every release summary (reports/release-*.md) that lists the run. Judging
# a run again replaces the earlier verdict in all three. Needs jq. The exit status is 2 on
# wrong arguments.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
[ $# -eq 3 ] || { sed -n '2,11p' "$0"; exit 2; }
out="$1" verdict="$2" note="$3"
[ -d "$out" ] || out="$here/reports/$1"
[ -f "$out/report.md" ] || { echo "judge.sh: no report.md in $out" >&2; exit 2; }
case "$verdict" in
    passed|failed) ;;
    *) echo "judge.sh: the verdict is passed or failed" >&2; exit 2 ;;
esac
command -v jq >/dev/null 2>&1 || { echo "judge.sh: needs jq" >&2; exit 2; }
out="$(cd "$out" && pwd)"
run="$(basename "$out")"
at="$(date +%Y-%m-%dT%H:%M:%S%z)"

[ -f "$out/run.json" ] || sh "$here/record.sh" "$out"
jq --arg verdict "$verdict" --arg note "$note" --arg at "$at" \
    '.judged = { verdict: $verdict, note: $note, at: $at }' "$out/run.json" > "$out/run.json.new"
mv "$out/run.json.new" "$out/run.json"

# report.md: the row under the harness's verdict, one line, its bars escaped.
row="| Judged | $verdict ($(printf '%s\n' "$at" | sed 's/T/ /; s/:[0-9][0-9][-+].*//')): $(printf '%s' "$note" | tr '\n' ' ' | sed 's/|/\\|/g') |"
ROW="$row" awk '
    /^\| Judged \| / { next }
    { print }
    /^\| Verdict \| / { print ENVIRON["ROW"] }
' "$out/report.md" > "$out/report.md.new"
mv "$out/report.md.new" "$out/report.md"

# The release summaries listing the run: its row's "Judged" cell.
for summary in "$here"/reports/release-*.md; do
    [ -f "$summary" ] && grep -q "reports/$run/report.md" "$summary" || continue
    awk -F'|' -v OFS='|' -v run="reports/$run/report.md" -v verdict="$verdict" '
        /^\| Agent \|/ { for (i = 2; i < NF; i++) if ($i ~ /^ *Judged *$/) column = i }
        column && index($0, run) { $column = " " verdict " " }
        { print }
    ' "$summary" > "$summary.new"
    mv "$summary.new" "$summary"
done

echo "judge.sh: $run judged $verdict"
