# Sweepit

A native, menu-bar-only macOS utility for inspecting disk usage, cleaning caches and leftovers safely, and monitoring live system health.

Built from scratch in Swift 6 and SwiftUI for macOS 15+.

## Layout

- **Clean** — Compact Macintosh HD storage bar (with expandable 30-day trend), reclaimable summary, and grouped cleanup list (`Safe to clear`, `Review first`, `Managed by macOS`).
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
