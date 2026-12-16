#!/bin/sh
# run.json and timeline.md for runs made before run.sh wrote them, and the "Judged" column for
# release summaries made before release.sh had it. Safe to run again: run.json keeps a
# verdict judge.sh wrote, and a summary that has the column is left as it is.
#
#   sh backfill.sh                 # every run in reports/
#   sh backfill.sh <run folder>... # these runs only
#
# Each run gets record.sh and timeline.sh; a run whose folder has no report.md or no
# transcript.txt is named and skipped. Needs jq.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
[ $# -gt 0 ] || set -- "$here"/reports/*/

made=0 skipped=0
for out in "$@"; do
    out="${out%/}"
    if [ ! -f "$out/report.md" ] || [ ! -f "$out/transcript.txt" ]; then
        echo "backfill.sh: skipped $(basename "$out"): no report.md or transcript.txt"
        skipped=$((skipped + 1))
        continue
    fi
    sh "$here/record.sh" "$out"
    sh "$here/timeline.sh" "$out"
    made=$((made + 1))
done

# The summaries: an empty "Judged" column after "Verdict", or the run's verdict when judged.
for summary in "$here"/reports/release-*.md; do
    [ -f "$summary" ] || continue
    grep -q '^| Agent |.*| Judged |' "$summary" && continue
    awk -F'|' -v OFS='|' -v reports="$here/reports" '
        function judged(row,    run, cmd, v) {
            if (!match(row, /reports\/[^\/ ]+\/report\.md/)) return ""
            run = substr(row, RSTART + 8, RLENGTH - 18)
            cmd = "jq -r \".judged.verdict // empty\" \"" reports "/" run "/run.json\" 2>/dev/null"
            v = ""
            cmd | getline v
            close(cmd)
            return v
        }
        /^\| Agent \|/ { for (i = 2; i < NF; i++) if ($i ~ /^ *Verdict *$/) column = i }
        column && /^\|/ {
            if ($0 ~ /^\| Agent \|/) cell = " Judged "
            else if ($0 ~ /^\|---/) cell = "---"
            else cell = " " judged($0) " "
            $column = $column "|" cell
        }
        { print }
    ' "$summary" > "$summary.new"
    mv "$summary.new" "$summary"
    echo "backfill.sh: $(basename "$summary") has a Judged column"
done

echo "backfill.sh: $made runs have run.json and timeline.md; $skipped skipped"
