# Sweepit

A native, menu-bar-only macOS utility for inspecting disk usage, cleaning caches and leftovers safely, and monitoring live system health.

Built from scratch in Swift 6 and SwiftUI for macOS 15+. Uses Liquid Glass on macOS 26 and later. Building needs Xcode 26 or later.

## Layout

- **Home** — Free space, a storage bar, and what can be cleaned, grouped into `Safe`, `Review` and `Manual`. Each group and item opens its own page. The Clean bar at the bottom shows the selection, and the progress of a running clean with a Stop button.
  - **Growth notes** on rows that grew ≥50% and ≥1 GB this week, or came back after cleaning.
  - **Safe only** and **Add Review** select whole groups. The **Trash** is only ever emptied when you tick it yourself, and that is for good.
  - **Project build folders** (`node_modules`, `.build`, `target`, `DerivedData`, `.next`, `dist`/`build`, `Pods`, `.gradle`) in projects idle 14+ days, including coding-agent worktrees (`~/.t3`, `~/.codex`, `~/.cursor`), moved to Trash. Idle time is judged for the whole git repository. `build` counts only when the project's `.gitignore` lists it, and names like `dist`, `target` and `Pods` only next to their project file (`package.json`, `Cargo.toml`, `Podfile`).
  - **App-specific leftovers**: editor extension downloads, old Claude Code versions, updater downloads, app graphics caches, nvm downloads (Safe); Zen/Firefox site caches and unused Node versions (Review).
  - **Unrecognized caches** (Review): folders in `~/Library/Caches` and `~/.cache` that don't belong to a known app or tool, because some programs keep more than a cache there.
  - **Costly to get back** (Review): the pnpm store, downloaded tools and models such as Playwright browsers, and simulator devices go to the Trash; simulator runtimes ask for your password and are deleted for good.
  - Anything a running app or process is using is skipped, including tools started by `npx` or `uvx`.
  - Optional **low-space alert** (off by default) that notifies once when free space, read every minute, drops below 10/20/50 GB.
- **Applications** — Installed apps by size and last use, with leftover-aware uninstall.
- **Disk map** — Treemap of what uses space.
- **Activity** — Past cleanups and a 30-day trend of free space, recorded locally after each scan (`~/Library/Application Support/Sweepit/history.json`, ~90 days, at most hourly; Settings → Storage history deletes it).
- **Mac status** — Live CPU, memory pressure, network & SSD I/O, battery, and the apps using the most memory and CPU. Apps can be quit from the memory list.

## Development

```bash
# Build everything with warnings as errors and run the unit tests
./scripts/check.sh

# Before a release: real cleans on made-up files, in a throwaway macOS account (asks for your password)
./scripts/real-clean-test.sh

# Build and launch from the menu bar
swift run Sweepit

# Or build a standalone menu-bar .app bundle (LSUIElement = true)
chmod +x scripts/bundle.sh && ./scripts/bundle.sh
open dist/Sweepit.app
```

Pull requests and pushes to `main` run the same checks through GitHub Actions. A release is created by pushing a
semantic version tag such as `v0.8.0`. The release workflow signs with a Developer ID Application certificate,
notarizes the app, staples the ticket, verifies Gatekeeper acceptance and publishes a zip plus SHA-256 checksum.

The release workflow needs these repository secrets:

- `APPLE_CERTIFICATE_P12_BASE64`
- `APPLE_CERTIFICATE_PASSWORD`
- `APPLE_NOTARY_APPLE_ID`
- `APPLE_NOTARY_TEAM_ID`
- `APPLE_NOTARY_PASSWORD` (an app-specific password)

Local builds still use `git config sweepit.signIdentity` when it is set. That setting is private to the checkout and
is never read by the release workflow.

macOS asks for Sweepit's permissions again after every rebuild, unless you sign with your own certificate. A free one
from Xcode works: Settings › Accounts › Manage Certificates › + › Apple Development. Choose it once with its hash from
`security find-identity -v -p codesigning`, and again when you replace an expired certificate:

```bash
git config sweepit.signIdentity <hash>
```

Builds signed this way contain your name and team ID, so don't share them.

## License

MIT — see [LICENSE](LICENSE).
