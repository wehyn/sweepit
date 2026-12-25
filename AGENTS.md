# Working on Sweepit

## Build and test

- Use `scripts/check.sh` instead of `swift build` or `swift test`. It builds with warnings as errors and runs every
  test. While working, pass a filter: `scripts/check.sh --filter WalkFoundationTests`.
- Don't call `swift build` or `swift test` with other flags in the same checkout: switching flags recompiles
  everything. The tests take about a second; compiling is the cost.
- It waits while another checkout is being checked, so give it a timeout of 10 minutes or run it in the background.
  Don't start a second one, and don't use a separate `--scratch-path` or a fresh clone to get around the wait.
- Finish a set of edits before checking, rather than after every file.
- Build a release (`scripts/bundle.sh`) only to hand over the app or to check release-only behaviour.

## Reviews

- Review from the diff. Run `scripts/check.sh` in the checkout under review: it answers at once if exactly that code
  already passed. Build something of your own only to prove a specific finding.
- Subagents that edit different files of one change can share a checkout. A new worktree starts with a full build.

## Safety

- Never run a real clean, uninstall or Trash action, and never quit the user's apps. To look at the app, use a debug
  build with `SWEEPIT_DEMO=1`.
- The one exception is `scripts/real-clean-test.sh`, which cleans only made-up files in a throwaway macOS account. It
  asks for the user's Mac password, so run it only when the user asks for it.
