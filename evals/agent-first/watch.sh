#!/bin/sh
# In the sandbox, beside the agent: the first time a site the `publr` command lists answers
# 200, it writes the seconds since the request to /tmp/eval/first-page and the agent's round
# trips so far (its tool calls in /tmp/eval/transcript, counted with the pattern in
# /tmp/eval/tool-pattern) to /tmp/eval/first-page-round-trips. It reads only what the command
# lists and what the agent printed, so it knows nothing the agent does not.
started="$(cat /tmp/eval/started)"
pattern="$(cat /tmp/eval/tool-pattern)"
while :; do
    # Wherever the agent put the command: install.sh's folder (Desktop's link too) or Homebrew.
    for publr in "$HOME/.local/bin/publr" /opt/homebrew/bin/publr /usr/local/bin/publr; do
        [ -x "$publr" ] || continue
        for url in $("$publr" ls --json 2>/dev/null | sed -n 's/.*"site": *"\([^"]*\)".*/\1/p'); do
            if [ -n "$url" ] && curl -fs -o /dev/null "$url"; then
                seconds=$(( $(date +%s) - started ))
                calls="$(grep -cE "$pattern" /tmp/eval/transcript 2>/dev/null || true)"
                echo "${calls:-0}" > /tmp/eval/first-page-round-trips
                echo "$seconds" > /tmp/eval/first-page
                exit 0
            fi
        done
        break
    done
    sleep 1
done
