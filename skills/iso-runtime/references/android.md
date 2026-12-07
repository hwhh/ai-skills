# Android — isolated per-agent emulator

The Android half of [iso-runtime](../SKILL.md), which owns the isolation model (per-agent tag,
probed-free ports, `$ISO_*` vars, `iso_init`, `iso_down`, the evidence directory). This file
covers only what differs on Android and the driving surface the script does not wrap.

Run every block inside the SKILL's `bash -c` wrapper: the helpers refuse zsh, and
`$ISO_SERIAL` exists only after `iso_init` in the same bash process. Blocks that contain
single quotes (`input text '…'`) use its quoted-heredoc form.

```bash
bash -c 'source ~/.claude/skills/iso-runtime/scripts/iso-env.sh && iso_init && iso_android_up'
#              ~/.codex/skills/… under Codex
```

## Two things the script handles for you

When something is wrong, check these first.

**`$ISO_SERIAL` is derived, not remembered.** The emulator's serial follows its console port,
so `iso_init` sets `ISO_SERIAL="emulator-$ISO_ADB_PORT"` on every call, including when it
restores pinned ports. Every tool call is a fresh shell; without this, `iso_android_shot` and
`iso_down` would target `-s ""`, silently do nothing, and leak the emulator and AVD. An empty
`$ISO_SERIAL` means you skipped `iso_init` in this shell.

**The default system image matches the host arch.** `iso_android_up` with no argument picks
`arm64-v8a` on Apple Silicon and `x86_64` elsewhere (an x86_64 image on Apple Silicon has no
acceleration and is effectively unusable), and prefers an image already installed, newest API
first, so a bare call never starts a multi-GB download. Prefer `google_apis` over
`google_apis_playstore`: Play Store images have no `adb root` and no writable system.

```bash
iso_android_env                     # SDK tools on PATH for this shell
iso_android_list                    # installed system images
sdkmanager "system-images;android-36;google_apis;arm64-v8a"   # install one (network)
iso_android_up "system-images;android-36;google_apis;arm64-v8a"   # or pass none for the default
```

With no system image installed, `iso_smoke android` exits 3 with `NO_ANDROID_SYSTEM_IMAGE`
instead of downloading one.

## Boot

`iso_android_up` creates AVD `ci-<checkout>-<hash>` under `$ISO_SCRATCH/avd` (not
`~/.android/avd`, so agents never share device state), boots it with `-no-window -no-audio
-no-boot-anim -no-snapshot -memory 4096`, logs to `$ISO_EVIDENCE/emulator.log`, waits for
`sys.boot_completed` and the package manager (do not poll them yourself; it times out with the
emulator log), and runs `adb reverse` for Metro.

- **Why 4 GB:** at the 2 GB default the guest idles near its low watermark and the API 36
  kernel's vsock path fails large allocations, so adbd drops the transport mid-transfer. Large
  output (`exec-out`, `pull`, `uiautomator dump`) ends early with exit 0, then the device is
  offline for about half a second. Treat a short result as a dropped transport, not data. An
  emulator already running keeps its old RAM until recreated.
- **Provision once, reuse, destroy.** `avdmanager create --force` overwrites an existing AVD,
  so `iso_android_up` first checks whether `$ISO_SERIAL` is connected and reuses that emulator
  rather than recreating underneath a live run. Reset or recreate it when retained auth,
  offline, migration or persisted state could affect the result. Never `adb -s` a serial you
  did not provision, and never target `emulator-5554` by habit.
- **Ports:** the emulator claims two consecutive ports, an even console port and `console+1`
  for adb. `iso_init` leases both atomically from 5560 in steps of 2.

## Reaching host services from inside the emulator

`127.0.0.1` inside the emulator is the emulator, not your Mac. Use `adb reverse` (maps an
emulator port to the same host port; `iso_android_up` already does it for Metro) so both
platforms share one base URL:

```bash
adb -s "$ISO_SERIAL" reverse "tcp:$ISO_API_PORT"    "tcp:$ISO_API_PORT"
adb -s "$ISO_SERIAL" reverse "tcp:$ISO_FBAUTH_PORT" "tcp:$ISO_FBAUTH_PORT"
```

`10.0.2.2` is the emulator's alias for the host loopback and works without `adb reverse`, but
means a different base URL than iOS.

## Install, launch, deep-link

There are no `iso_android_*` wrappers for these; use adb directly:

```bash
adb -s "$ISO_SERIAL" install -r -t /path/to/app-debug.apk     # -r replace, -t allow test builds
adb -s "$ISO_SERIAL" shell monkey -p <app.package.id> -c android.intent.category.LAUNCHER 1
adb -s "$ISO_SERIAL" shell am start -n "<app.package.id>/.MainActivity"   # explicit, quieter

# deep link (Expo dev client at THIS agent's Metro):
adb -s "$ISO_SERIAL" shell am start -a android.intent.action.VIEW \
  -d "<scheme>://expo-development-client/?url=http%3A%2F%2F127.0.0.1%3A$ISO_METRO_PORT"

adb -s "$ISO_SERIAL" shell pm list packages | grep <fragment>   # find the package id
```

## Drive the UI — coordinates are PIXELS here

This inverts the iOS rule. On iOS you read points from `iso_ui_tree`; on Android `uiautomator`
reports pixel bounds and `input tap` takes pixels. Do not carry an iOS coordinate across and do
not divide by the density.

```bash
adb -s "$ISO_SERIAL" shell uiautomator dump /sdcard/ui.xml
adb -s "$ISO_SERIAL" pull /sdcard/ui.xml "$ISO_EVIDENCE/ui.xml"
# bounds look like: bounds="[144,1008][936,1140]"  -> tap the centre: (540, 1074)

adb -s "$ISO_SERIAL" shell input tap 540 1074
adb -s "$ISO_SERIAL" shell input swipe 540 1600 540 600 300      # x1 y1 x2 y2 duration_ms
adb -s "$ISO_SERIAL" shell input keyevent KEYCODE_BACK           # also: HOME, ENTER, TAB
```

**Typing:** `input text` rejects literal spaces and mangles several characters. Encode spaces
as `%s` and quote the whole string. For quotes, `&` or unicode, tap the field and paste via the
app's own mechanism instead.

```bash
adb -s "$ISO_SERIAL" shell input text 'user@example.com'
adb -s "$ISO_SERIAL" shell input text 'hello%sworld'     # -> "hello world"
```

## Evidence

```bash
iso_android_shot home-screen        # -> $ISO_EVIDENCE/home-screen.png (adb exec-out screencap)

# logcat: clear, reproduce, then capture (the equivalent of iso_oslog on iOS)
adb -s "$ISO_SERIAL" logcat -c
# ...reproduce...
adb -s "$ISO_SERIAL" logcat -d > "$ISO_EVIDENCE/logcat.txt"
adb -s "$ISO_SERIAL" logcat -d --pid=$(adb -s "$ISO_SERIAL" shell pidof -s <app.package.id>) > "$ISO_EVIDENCE/app.log"
```

The iOS rule applies: a UI change is not done until you have run it and inspected an after
screenshot. See **pr** for the evidence tiers.

## Tear down

`iso_down` runs `adb emu kill`, deletes the AVD and kills servers, keeping `$ISO_EVIDENCE`. It
needs `ISO_SERIAL`, so run it in a shell that called `iso_init`, or the emulator survives and
the AVD leaks. AVDs live under `$ISO_SCRATCH/avd`, so look there for strays and set
`ANDROID_AVD_HOME` when deleting one by hand, or `avdmanager` looks in `~/.android/avd`:

```bash
ls -d /tmp/iso-ci/*/avd/*.avd 2>/dev/null || echo clean   # leftover per-agent AVDs
ANDROID_AVD_HOME=/tmp/iso-ci/<identity>/avd avdmanager delete avd -n ci-<identity>
```
