# Agent Bar

Agent Bar is a macOS menu-bar app and the `agentbar` CLI for tracking AI coding-plan
usage across several accounts and routing agent work between them. This is a private
fork, maintained for its own multi-account workflow.

- See usage windows, reset times, account identity and available credits in the menu bar.
- Route builds and sub-agents through Codex → Claude → OpenCode Go by default.
- Balance work across accounts within each provider group by room above the floor.
  Balanced selection is the default; strict priority order is configurable.
- Keep a default 15% remaining floor for Codex and Claude. Accounts at the floor
  stay on cooldown until their usage window resets. OpenCode Go is unfloored.
- Inspect account recommendations, guard work, manage leases and detect continued
  use after a floor crossing from the CLI. HTTP and MCP interfaces support automation.

## Build from source

Use macOS 14 or later and Swift 6.2 or later. From this checkout:

```sh
make build                         # Swift debug build
./Scripts/package_app.sh release    # package Agent Bar.app
make start                         # build, package and launch the app
make check                         # repository checks
```

For a standalone CLI build, run `swift build -c release --product CodexBarCLI`.
The packaged helper is `Agent Bar.app/Contents/Helpers/agentbar`; put that helper
on your PATH as `agentbar` to use the examples below. There is no public Agent Bar
package-manager or website download channel documented here.

## CLI quick start

```sh
agentbar usage
agentbar usage --format json --pretty
agentbar accounts list --json
agentbar accounts status --role executor --json
agentbar floor-check --json
agentbar serve --host 127.0.0.1 --port 8765
```

Before starting `serve`, supply a cryptographically random token of at least 32
characters through `AGENTBAR_SERVE_TOKEN`. Clients send `Authorization: Bearer <token>`
on every data route, including `/health`. Never pass tokens in command arguments
or URLs. The explicit host above keeps the API local; see the [CLI reference](docs/cli.md)
for Tailscale access, scoped tokens and other commands. These examples are commands
to run yourself; usage collection can access provider credentials.

## Configuration and privacy

The default configuration is `~/.config/agentbar/config.json`. `AGENTBAR_CONFIG`
selects an explicit file; an absolute `XDG_CONFIG_HOME` changes the config root.
Start with the [example configuration](docs/agentbar-config.example.json) and
[configuration reference](docs/configuration.md). Some inherited documentation
still uses upstream CodexBar names; Agent Bar's CLI name is `agentbar`.

Keep secrets in the Keychain, never in configuration files. Agent Bar supports
Keychain-backed credentials and server tokens, but inherited configuration also
accepts file-based secrets: use `agentbar config migrate-secrets` to migrate those
rather than assuming every existing file is secret-free. Provider-owned CLI login
stores have their own storage rules. Never commit credentials or private account state.

See the [multi-account architecture](docs/MULTI_ACCOUNT_ARCHITECTURE.md) for design
context (including proposed work), and the [changelog](CHANGELOG.md) for shipped changes.

## Built on CodexBar

Built on Peter Steinberger's [CodexBar](https://github.com/steipete/CodexBar),
originally licensed under MIT. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)
for upstream attribution and third-party notices. This private fork is proprietary
and confidential; no license is granted under its [LICENSE](LICENSE).
