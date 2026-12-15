# publr

The `publr` command makes, runs, clones and deploys Publr sites. It is not written in
JavaScript: this package installs it the first time, from https://publr.dev/install.sh, and
runs it with the arguments you give.

```sh
npx @publr/cli new bakery --for "a bakery site with online orders"
```

The usual way to install it (macOS, Linux):

```sh
curl -fsSL https://publr.dev/install.sh | sh
```

Agents: start at https://publr.app/agents. Source: https://github.com/publr-org/cli.
