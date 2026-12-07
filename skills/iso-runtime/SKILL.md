---
name: iso-runtime
description: >-
  Run or verify an app in a FULLY ISOLATED throwaway runtime per agent: iOS simulator,
  Android emulator, Metro/Expo bundler, headless web profile, seeded personas (app harness).
  Use to run/drive an app, verify on an Android emulator, capture screenshots, or reach an
  authenticated state without manual signup. simctl + idb + adb only, NEVER computer-use.
---

# iso-runtime — isolated per-agent app runtime + evidence capture

You are likely one of several agents on this machine, each in its own git worktree. If you
grab "the booted simulator" or a default Metro port you collide with another agent and both
of you get corrupted results. This skill gives you a private slice of the machine.

Android (install, adb tap/type, UI tree, logcat): [references/android.md](references/android.md).
Manual simulator creation and Xcode 27 breakage: [references/ios.md](references/ios.md).
Authenticated or data-backed app, personas, seeded fixtures:
[references/app-harness.md](references/app-harness.md); to build or repair a project's harness,
[references/app-harness-contract.md](references/app-harness-contract.md).

## The one rule

**Never use `booted`. Never use a default/shared port.** Every device command carries an
explicit `--udid "$ISO_UDID"` (iOS) or `-s "$ISO_SERIAL"` (Android). Each agent gets:

- **its own device**: a fresh `simctl create` / `avdmanager create` named
  `ci-<checkout>-<hash>`, targeted by UDID or serial, so N agents' devices coexist;
- **its own servers on freshly leased ports**: `iso_init` probes for an unused port for Metro /
  idb / API / firebase / web / adb, claims it through a shared atomic lease (closing the
  check-then-bind race) and pins it in `/tmp/iso-ci/<identity>/ports.env`, so every later
  shell and your running Metro see the same ports. `iso_down` releases the leases and pins.

Drive devices with simctl + idb + adb only, never computer-use: it shares one OS cursor and
desktop, so it cannot run in parallel and is non-deterministic. A correctness requirement.

### The identity is the whole basis of isolation

`ISO_WORKTREE`, derived by `iso_init` from the git checkout root plus a 12-character hash of
its absolute path, makes every name and port above unique; two agents with the same identity
share a scratch dir, ports and device, and fight. Each agent needs its own checkout (see `build`). If two must share a directory, or
your shells move between a repo root and a nested package that is its own git repo, set an
explicit identity, repeated verbatim in EVERY call (not `$$`, which changes per shell):

```bash
ISO_WORKTREE=myfeature-agent2 bash -c 'source ~/.claude/skills/iso-runtime/scripts/iso-env.sh && iso_init'
```

### Lifecycle: provision once per worktree, then destroy

```bash
iso_init && iso_ios_up      # (or iso_android_up) provisions THIS agent's device
# ... build, drive, capture evidence ...
iso_down                    # deletes the sim/AVD, kills servers, keeps $ISO_EVIDENCE
```

`iso_ios_up` / `iso_android_up` are safe to re-run: a device of this identity that is already
**running** is reused; only a **shut-down** leftover is replaced. Never delete or boot a device
by name that isn't yours. `iso_down` is not optional: a skipped teardown leaks a simulator/AVD
and its disk (the `agent-gc` sweep after 10 inactive days is a crash backstop). If you drive the
device with raw `simctl`/`adb` in a long session, call `iso_touch` so the collector does not
mistake it for abandonment. Leak check: `xcrun simctl list devices | grep ci-` and
`ls -d /tmp/iso-ci/*/avd/*.avd` (AVDs live under `$ISO_SCRATCH`, not `~/.android/avd`).

## UI evidence is mandatory; setup is proportional

A UI change is **not done** until you have run it and inspected an after screenshot, taken
headlessly by `iso_shot` / `iso_android_shot` into `$ISO_EVIDENCE`. Small contained changes
need one after image; comparative claims, visual regressions and high-risk stateful behavior
also need `before-*` from the base revision, captured before editing. Reuse the device and warm
bundler for ordinary visual work; reset or recreate it when retained state (auth, cache, money,
permissions) is part of the claim. Do not build a preview harness or second device without an
unanswered risk. Embed shots in the PR with `iso_publish` (see **pr**) only when a project authorizes an evidence repo (`ISO_EVIDENCE_REPO`); otherwise publish none and keep the local artifact paths and tables. You enforce this
yourself: by the time CI nudges or a reviewer objects, it is too late.

## Use it

The helpers need **bash** and refuse other shells, zsh included (the usual agent and macOS
default): a half-run `iso_init` once let `iso_ios_up` adopt another agent's booted simulator.
Every tool call is a fresh shell, so functions and `$ISO_*` variables never carry over. Run each
call through `bash -c`, sourcing the installed symlink and re-running `iso_init`, which is
idempotent and restores this identity's pinned ports and recorded device:

```bash
bash -c 'source ~/.claude/skills/iso-runtime/scripts/iso-env.sh && iso_init >/dev/null && iso_ios_up'
#               ~/.codex/skills/iso-runtime/scripts/iso-env.sh          (Codex)
```

Keep the wrapper single-quoted so `$ISO_WEB_PORT` and friends expand after `iso_init`. A block
containing single quotes would split it apart (a silent no-op), so pass it as a quoted heredoc,
which also stops a command that reads stdin, such as `adb shell`, swallowing the script:

```bash
bash -c "$(cat <<'ISO'
source ~/.claude/skills/iso-runtime/scripts/iso-env.sh && iso_init >/dev/null
ISO_BUNDLER_CMD='npm run dev -- --port $ISO_METRO_PORT' iso_metro_up
ISO
)"
```

```bash
iso_doctor ios                # non-mutating prerequisite check (ios|android|web) before builds
iso_native_key                # fingerprint of lockfiles/native config anywhere in this checkout
                              #   (an app under mobile/ included), keying a dev-client cache
```

### iOS (the common case)

```bash
iso_ios_list                  # installed iPhone device types + iOS runtimes
                              #   none? xcodebuild -downloadPlatform iOS (no App Store or GUI)
iso_ios_up                    # fresh sim "ci-<worktree>" in the DEFAULT device set, headless
iso_metro_up                  # starts once, waits until ready, then reuses this agent's server;
                              #   Expo by default, else ISO_BUNDLER_CMD='<cmd on $ISO_METRO_PORT>'
iso_ios_install /path/to/App.app     # from `expo run:ios` or an EAS local build
iso_ios_launch <BUNDLE_ID>
iso_ios_load <url-scheme>     # deep-links the Expo dev client at THIS agent's Metro;
                              #   iso_ios_openurl <url> for any other stack
iso_idb_up                    # idb companion on $ISO_IDB_PORT, required to TAP/TYPE (background it)
iso_ui_tree                   # a11y frames in POINTS: read tap targets from here, not pixels
iso_tap 196 540               # RN <Pressable> needs a press duration (default 0.15)
iso_type "user@example.com"
iso_shot home-screen          # -> $ISO_EVIDENCE/home-screen.png  (your evidence)
iso_oslog <process-name>      # app log to $ISO_EVIDENCE/oslog.txt; arm it BEFORE reproducing a bug
```

The default device set is deliberate: a private `--set` sandbox is invisible to
`idb_companion`, so taps fail. Startup never clears Metro; clear caches only once logs identify
a corrupt cache. Store the project's dev-client artifact under the exact `iso_native_key`: the
default key covers dependency and native inputs and deliberately ignores package scripts, so a
start-command-only edit does not trigger a native rebuild.

### Android

```bash
iso_android_env               # SDK tools on PATH (many Macs only have adb there)
iso_android_up                # AVD "ci-<worktree>" on $ISO_ADB_PORT, headless; the default image
                              #   matches the host arch and prefers one already installed
iso_android_shot home-screen  # targets $ISO_SERIAL, which iso_init derives in every shell
```

Everything else is in [references/android.md](references/android.md). The one thing most likely
to catch you out: Android coordinates are **pixels**, the inverse of iOS's points.

### Web (dashboard / landing)

```bash
iso_background web-server npm run dev -- --port "$ISO_WEB_PORT"
iso_background chrome chrome $(iso_web_profile) "http://127.0.0.1:$ISO_WEB_PORT"
```

### Smoke: does this machine boot an isolated device?

`iso_smoke ios|android` boots this identity's device, launches Settings, checks it is running
(a screenshot right after launch can still show the boot logo), runs `iso_down` and asserts no
device remains. That `iso_down` covers the whole identity: run it under a throwaway
`ISO_WORKTREE`. It never downloads anything. Exit `0` ok; `1` `BOOT_FAILED`, `NO_RESPONSE` or
`DEVICE_LEFT`; `2` refused (usage, no `iso_init`, or `DEVICE_EXISTS`); `3` prerequisite missing,
named on stderr: `NO_IOS_RUNTIME`, `NO_ANDROID_SDK` or `NO_ANDROID_SYSTEM_IMAGE`.

## Project hooks (the backend the app talks to)

The script owns device and port isolation; **your project owns its mock backend.** Start it on
`$ISO_API_PORT` / `$ISO_FBAUTH_PORT` against a throwaway DB under `$ISO_SCRATCH`, point the app
at `API_BASE_URL=http://127.0.0.1:$ISO_API_PORT`, and keep the project's mock/offline flag set
so no real service is reachable. Start long-lived processes via `iso_background`, e.g.
`iso_background api env PORT="$ISO_API_PORT" npm run mock-api`, so `iso_down` and `agent-gc`
account for children too. An auth emulator boots EMPTY: don't hand-create an account or guess
credentials, load the **app harness** ([references/app-harness.md](references/app-harness.md)).
Per-project specifics (quirks, seed commands, logins) live in that project's `CLAUDE.md` /
`AGENTS.md`; read them first.

## General mobile gotchas

- **Phone-number / SMS sign-in hangs on the simulator** (no APNs): use an email-based dev login.
- **Validate modal/sheet headers by tapping through in-app, not by deep link**: deep links
  mount a route as stack-root and mis-render the header.
- **Keep idb's child environment restricted.** `iso_idb_up` and `_iso_idb` launch with only
  process settings and the computed `DEVELOPER_DIR`; companions log their environment. Never
  publish `$ISO_EVIDENCE/companion.log`, even sanitized: `iso_publish` is public.

## macOS 27 / Xcode 27: what broke and what `iso_init` already handles

- **Visible simulator window:** `iso_ios_up` boots headless. Open **Xcode > Open Developer Tool
  > Device Hub**, select the already-owned simulator and view its compact screen. Xcode's
  signed GUI is `Contents/Applications/DeviceHub.app` (`com.apple.dt.Devices`); the missing old
  `Developer/Applications/Simulator.app` does not mean a damaged installation. Device Hub is
  only the viewer: keep `simctl` and idb targeted to `$ISO_UDID`. See
  [Apple's Device Hub guidance](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices).
- A loaded framework, HID RPC, accessibility tree or screenshot **does not prove taps or typing
  work**: prove a real tap **and typing** before calling the input path healthy. The SimulatorKit
  shim, the DTUHID companion, the x86_64 CLI trap and the rest: [references/ios.md](references/ios.md).
