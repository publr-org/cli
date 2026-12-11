#!/bin/sh
# In the sandbox, beside the agent: the seconds from the request to the first time a site
# the `publr` command lists answers 200, written to /tmp/eval/first-page. It reads only what
# the command lists, so it knows nothing the agent does not.
started="$(cat /tmp/eval/started)"
while :; do
    for url in $("$HOME/.local/bin/publr" ls --json 2>/dev/null | sed -n 's/.*"site": *"\([^"]*\)".*/\1/p'); do
        if [ -n "$url" ] && curl -fs -o /dev/null "$url"; then
            echo $(( $(date +%s) - started )) > /tmp/eval/first-page
            exit 0
        fi
    done
    sleep 5
done
