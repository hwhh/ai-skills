# iOS — simulator notes

Part of [iso-runtime](../SKILL.md), which owns the isolation model and the `iso_ios_*` helpers.
This file holds the manual equivalents and the Xcode 27 breakage that does not belong in the
always-loaded body.

## Creating the device by hand

Each agent gets its own device named `ci-<worktree>`, created on demand and deleted by
`iso_down`. `iso_ios_up` does the creation; these are the prerequisites and the manual
equivalent.

```bash
iso_ios_list                       # installed iPhone device types + iOS runtimes
# No iOS runtime listed? install one (no App Store, no GUI needed):
xcodebuild -downloadPlatform iOS   # or Xcode ▸ Settings ▸ Components

iso_ios_up                         # fresh `simctl create` "ci-<worktree>" in the DEFAULT set, boots headless
# manual equivalent (DEFAULT device set — a private `--set` sandbox is invisible to idb_companion,
# so taps/typing fail; isolation comes from the unique name + always targeting by UDID):
# xcrun simctl create "$ISO_TAG" \
#   "com.apple.CoreSimulator.SimDeviceType.iPhone-16" \
#   "com.apple.CoreSimulator.SimRuntime.iOS-18-2"      # ids from `iso_ios_list`
```

Never create, boot or delete a device by a name that is not yours.

## macOS 26 → 27 (Xcode 27): what broke and what `iso_init` already handles

- Xcode 27 moved `SimulatorKit.framework` to `Contents/SharedFrameworks`. The
  `_iso_xcode_shim` used by `iso_idb_up` restores the path expected by older companions,
  including Xcode's bundle metadata. A loaded framework, successful HID RPC, accessibility
  tree, or screenshot **does not prove taps or typing work**: a 2022 companion still reported
  success while its Indigo taps did nothing on Xcode 27.
- Xcode 27 drops legacy Indigo button/keyboard input and makes touch unreliable. Keep
  compatible installed tools when an actual input check passes; if they fail, use an owned,
  pinned DTUHID-capable companion with a compatible client. The official v1.6.10 distribution
  restored taps against an unchanged simulator UI. Keep its `Resources/` beside the companion,
  target only your `$ISO_UDID` and `$ISO_IDB_PORT`, and leave installed/global tools alone.
  Prove an actual tap **and typing** before calling the input path healthy; matching versions
  alone do not establish that proof.
- `idb ui describe-all` / `describe-point`, `simctl` screenshots, install, launch, boot, and
  `xcodebuild` can work while HID does not. If a DTUHID-compatible idb is unavailable,
  `maestro --device $ISO_UDID test flow.yaml` uses its own XCTest runner for UI input.
- **A stray x86_64 CLI now fails hard** with `Bad CPU type in executable`, because a clean
  macOS 27 machine has no Rosetta. Seen with a standalone `firebase` in `/usr/local/bin`
  shadowing a native npm one — check `file $(which <tool>)` and prefer the arm64 copy on PATH
  before reaching for `softwareupdate --install-rosetta`.
- `xcrun instruments` was removed in Xcode 27; use `xcrun xctrace`.
