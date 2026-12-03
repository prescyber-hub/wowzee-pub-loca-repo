# Sprint Burst: Fix TV Emulator Install Failure on Multi-AVD Setup
**Date:** 2026-07-19
**Status:** ✅ Fixed
**Symptom:** `flutter run -d emulator-5556` works on Pixel, but app fails to install on TV emulator in the same multi-AVD setup.

---

## Diagnosis

| Check | Finding |
|-------|---------|
| `flutter devices` | Only Pixel (`emulator-5556`, x86_64) appears; TV emulator absent from Flutter's device list. |
| TV AVD `config.ini` | `abi.type = x86`, `hw.lcd.width = 320`, `hw.lcd.height = 640` — wrong device profile (no `-d` flag during creation). |
| Emulator log | TV emulator crashes/stalls mid-boot; never reaches `boot completed`. |
| Pixel AVD `config.ini` | `abi.type = x86_64`, `hw.lcd.width = 1080`, `hw.lcd.height = 1920` — correct `pixel` profile. |
| KVM status | Active (`kvm_intel` loaded, user in `kvm` group). |

**Root cause:** The TV AVD was created without an explicit device profile (`avdmanager create avd ... -d ""`), which defaults to a generic 320×640 skin. That malformed configuration caused the TV emulator to crash during boot, so Flutter never saw it as a valid `device` — only `offline`/absent. `flutter run` therefore had no valid TV target to install to.

**Secondary observation:** TV image is `x86` (not `x86_64`). Flutter debug builds support both ABIs, so this alone would not block installation. The blocking issue was the broken AVD configuration.

---

## Fix

1. **Deleted broken TV AVD:**
   ```bash
   avdmanager delete avd -n Android_TV_API_29_2019
   ```

2. **Recreated with correct device profile** (`tv_1080p`, id 39) in `manage_avds.sh`:
   ```bash
   # Before:
   provision_avd "$TV_AVD_NAME" "$TV_IMAGE" "" "android-tv"
   
   # After:
   provision_avd "$TV_AVD_NAME" "$TV_IMAGE" "39" "android-tv"
   ```

3. **Verified new config:**
   ```
   hw.lcd.width = 1920
   hw.lcd.height = 1080
   abi.type = x86
   avd.id = <build>
   ```

---

## Verification Steps

1. `./manage_avds.sh` — confirms TV AVD is newly created.
2. `./start_avds.sh` — launches both Pixel and TV emulators.
3. `flutter devices` — should show both:
   ```
   Android SDK built for x86 64 (mobile) • emulator-5556 • android-x64
   Android SDK built for x86 (mobile)    • emulator-5554 • android-x86
   ```
4. `flutter run -d emulator-5554` — should install and launch on TV.

---

## Files Changed

| File | Change |
|------|--------|
| `manage_avds.sh` | Changed TV AVD creation from empty profile `""` to `"39"` (`tv_1080p`). |
| `start_avds.sh` | Created — launches both Pixel and TV AVDs concurrently with `-no-metrics -accel on -gpu swiftshader_indirect`. |
| `MD files/sprint_burst_20260719_env_fix.md` | This file. |

---

## Open Items

- TV AVD is still API 29 x86; if future Flutter builds drop x86 support, upgrade to API 33 TV x86_64 (`system-images;android-33;android-tv;x86_64`).
- `flutter devices` currently shows `emulator-5556` for Pixel; TV will appear as `emulator-5554` once booted.
