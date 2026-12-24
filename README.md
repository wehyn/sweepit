# Sweepit

A native, menu-bar-only macOS utility for inspecting disk usage, cleaning caches and leftovers safely, and monitoring live system health.

Built from scratch in Swift 6 and SwiftUI for macOS 15+.

## Layout

- **Clean** — Compact Macintosh HD storage bar (with expandable 30-day trend), reclaimable summary, and grouped cleanup list (`Safe to clear`, `Review first`, `Managed by macOS`).
  - **30-day trend** of free space with past clean runs marked, recorded locally after each scan (`~/Library/Application Support/Sweepit/history.json`, ~90 days, at most hourly; Settings → Forget history deletes it).
  - **Growth notes** on rows that grew ≥50% and ≥1 GB this week, or came back after cleaning.
  - **Free up…** auto-selects the least costly items for a 5–50 GB target; cleaning still goes through the confirmation sheet.
  - **Project build folders** (`node_modules`, `.build`, `target`, `DerivedData`, `.next`, `dist`/`build`, `Pods`, `.gradle`) in projects idle 14+ days, including coding-agent worktrees (`~/.t3`, `~/.codex`, `~/.cursor`), moved to Trash.
  - **App-specific leftovers**: editor extension downloads, old Claude Code versions, updater downloads, app graphics caches, nvm downloads (Safe); Zen/Firefox site caches and unused Node versions (Review).
  - Anything a running app or process is using is skipped, including tools started by `npx` or `uvx`.
  - Optional **low-space alert** (off by default) that notifies once when free space drops below 10/20/50 GB.
- **Explore** — `Disk map` treemap explorer and `Apps` breakdown with leftover-aware uninstall.
- **Live** — Real-time CPU, memory pressure, network & SSD I/O, battery, and top processes.

## Development

```bash
# Run unit tests (SweepitCore)
swift test

# Build and launch from the menu bar
swift run Sweepit

# Or build a standalone menu-bar .app bundle (LSUIElement = true)
chmod +x scripts/bundle.sh && ./scripts/bundle.sh
open dist/Sweepit.app
```

## License

MIT — see [LICENSE](LICENSE).
