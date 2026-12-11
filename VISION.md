# Vision

## Agent Bar North Star for this fork

An operator with several approved accounts can finish a week of work without
an avoidable quota stop or a surprise bill. Keep the upstream CodexBar vision
below as context. The first job for this fork is reliable allocation.

Start with the existing balance tests. Replay the same synthetic week under
strict priority and balanced selection. Include stale readings, concurrent
leases, a reset and a provider exclusion. Record eligible jobs, deferrals,
floor breaches and manual switches for each policy. Any excluded account
selected or stale reading treated as fresh is a failure. Investigate that
before optimising throughput.

Next, compare against authorised, anonymised operating records. Track stops
per 100 jobs alongside completion rate so rejecting more work cannot look
like success. Keep a weekly decision with the input dates and reproduction
command. Never probe live accounts to fill a gap.

Treat this as an operating advantage first. Saved time and unused quota are
cost measures. Only evaluate a paid team offer if independent operators show
the same recurring problem and the distribution terms permit it. Keep the
offer in draft. Escalate new spend and production access to Ben.

## Upstream vision

CodexBar is the menu bar control surface for AI provider limits, credits, spend, status, and reset windows. It should keep adding useful provider coverage while preserving fast refreshes, privacy-first local data handling, and shared provider-driven UI instead of one-off surfaces.

## Merge by Default

- Performance improvements, unless they add too much complexity.
- Bug fixes with clear cause and bounded risk.
- New model/provider support that follows existing descriptor, strategy, settings, and test patterns.
- Small UI or UX tweaks.
- Documentation fixes.

## Needs Sign-Off

- New features.
- Package, dependency, or toolchain changes.
- Broad refactors or architecture changes.
- Changes that add meaningful maintenance complexity.
- Behavior changes that affect provider auth, data storage, releases, or user privacy.
- Provider additions that need new host APIs, bespoke UI, broad filesystem access, or unclear auth/privacy behavior.

## Platform Scope

- macOS is the home of the UI: the menu bar app, widgets, and any future native surfaces.
- The CLI (`codexbar`) is cross-platform: macOS and Linux are supported today, with feature parity for usage, cost, serve, and hooks wherever platform APIs allow.
- Windows is an aspiration, not a commitment: if Swift's Windows support matures enough to stop fighting us, shipping the CLI (and eventually more) there would be welcome. Contributions keeping the core portable are valued now.
- Desktop-environment integrations beyond macOS (KDE widgets, GNOME extensions, etc.) belong in separate, community-maintained projects consuming `codexbar serve` or `codexbar usage --json`; we link good ones from the README rather than absorbing them.
- Linux desktop and Omarchy are owner-requested exceptions: `Integrations/Linux` maintains portable Qt windows and a tray frontend consuming the Linux CLI; `Integrations/Omarchy` is a thin shell adapter sharing that backend. Provider fetching and authentication remain in the shared core/CLI.
