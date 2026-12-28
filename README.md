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

Pull requests and pushes to main run the tests and exercise release packaging with disposable signing keys.
Run `scripts/test-release.sh` locally for the same offline signature, checksum, ZIP and mounted DMG tests after
dependencies resolve. It replaces the test artifacts in `dist/`. Never distribute these disposable-key builds.

Local builds still use `git config sweepit.signIdentity` when it is set. That setting is private to the checkout and
is never read by the release workflow.

macOS asks for Sweepit's permissions again after every rebuild, unless you sign with your own certificate. A free one
from Xcode works: Settings › Accounts › Manage Certificates › + › Apple Development. Choose it once with its hash from
`security find-identity -v -p codesigning`, and again when you replace an expired certificate:

```bash
git config sweepit.signIdentity <hash>
```

Builds signed this way contain your name and team ID, so don't share them.

## Installing and updating

Download the DMG from [GitHub Releases](https://github.com/wehyn/sweepit/releases/latest), drag Sweepit to
Applications, eject the image, then launch the installed copy. Hosted builds target Apple silicon and macOS 15+.
For an ad-hoc release, macOS may block launch or ask for permissions again after updates. Verify the source
and checksums first. If you trust the download, try opening it, then use System Settings → Privacy & Security
→ Open Anyway if offered. Managed Macs may prohibit this. Do not disable Gatekeeper. Sparkle signatures
authenticate updates after installation. They cannot establish Apple trust for the initial download.

In Settings → Software Update, use **Check for Updates…** or opt into automatic checks. Automatic download
and installation is a separate opt-in. Both start off. Cleaning and uninstalling defer update restarts.
Ordinary local bundles and command-line builds have no feed and never start Sparkle.

## Setting up releases

GitHub hosts both the [stable appcast](https://github.com/wehyn/sweepit/releases/latest/download/appcast.xml)
and version-specific ZIPs. No Pages setup is needed. The feed becomes available with the first published
stable release. Keep the repository public and reserve Latest for releases containing this feed.

1. Run `scripts/check.sh`, then `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account sweepit`.
   Back up the Keychain entry securely. Set Actions **variable** `SWEEPIT_ED25519_PUBLIC_KEY` to the printed
   public key. Use a new Sparkle 2.11 key (base64-encoded 32-byte seed). Keep the same key for subsequent builds.
2. Create the GitHub environment named `release` in repository settings. Transfer the private key into Actions **secret** `SWEEPIT_ED25519_PRIVATE_KEY` privately. For example,
   run this in a local shell with tracing off and an authenticated GitHub CLI. Never commit or print the seed. Protect the secret in the GitHub environment named `release` and restrict tag creation to trusted maintainers.

   ```bash
   (
     set -eu
     umask 077
     dir="$(mktemp -d)"
     trap 'rm -rf "$dir"' EXIT
     .build/artifacts/sparkle/Sparkle/bin/generate_keys --account sweepit -x "$dir/key"
     gh secret set --env release SWEEPIT_ED25519_PRIVATE_KEY < "$dir/key"
   )
   ```

3. For free distribution, explicitly set Actions **variable** `SWEEPIT_RELEASE_MODE` to `adhoc`.
   No Apple credentials are needed. The default `notarized` mode requires secrets `APPLE_CERTIFICATE_P12_BASE64`,
   `APPLE_CERTIFICATE_PASSWORD`, `APPLE_NOTARY_APPLE_ID`, `APPLE_NOTARY_TEAM_ID` and `APPLE_NOTARY_PASSWORD`
   (app-specific password). It signs with Developer ID and verifies notarization and stapling for app and DMG.
   Keep the same signing mode and Sparkle key after the first release. The workflow verifies the previous
   signed feed and blocks a mode change. Switching channels requires a planned migration or manual reinstall.
   Missing credentials fail the release. Protect release tags and restrict who can change the workflow.
4. When ready to publish, push a new increasing stable tag like `v0.8.0` on a commit from `main`. The workflow uses its increasing run
   number as CFBundleVersion. Keep that counter ahead of installed builds. It stages the signed appcast,
   ZIP, DMG and SHA-256 manifest in a draft before making it Latest. Inspect and resolve any failed draft
   before retrying. Download all four assets together and run `shasum -a 256 -c Sweepit-0.8.0.sha256`.
5. Test with two successive releases on a spare Mac. Install the first from its DMG, then check manually
   after publishing the second. Confirm the new version after relaunch and check that opt-in choices persist.
   To test separately, use a public fork and its own key pair. A new key requires a planned migration or manual reinstall.

For a local configured package, supply the same public variable and private secret as environment variables
(`SPARKLE_ED25519_PRIVATE_KEY` locally for the private value) and run
`SWEEPIT_VERSION=0.8.0 SWEEPIT_BUILD=1 scripts/release.sh --adhoc`. Set `GITHUB_REPOSITORY=owner/repo`
for a fork. This creates files only. Omit the flag for strict signing with `SWEEPIT_RELEASE_IDENTITY`
and the notary environment variables above.

## License

MIT — see [LICENSE](LICENSE). The bundled framework includes Sparkle’s license.
