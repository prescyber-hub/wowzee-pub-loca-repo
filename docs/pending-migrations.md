# Pending migrations

Decided, not finished. `scripts/ci/check-apk-share.sh` prints each of these on
every run — commit, push, end of session — as a non-blocking `⏳` line, so they
stay visible while field testing continues. Each one is cleared by hand
**outside the tree**: a history rewrite, a provider console, a package rename.
Nothing in a normal commit can clear them, which is why they are pegs and not
failures.

When one is done, delete its section here and remove its `peg(...)` from the
check script. The script's own detection is what decides whether the ⏳ line
still appears, so a stale entry here will not keep nagging — and a cleared
entry that leaves its `peg()` behind will nag forever.

Opened 2026-10-24, after the signing key was found committed to the repo.

---

## P1 — Old signing key is still in git history

**State:** `android/app/ci-upload.jks` and `android/key.properties` are no
longer tracked, and `.gitignore` no longer un-ignores them. They remain
reachable in history from `fc360d4` onward.

**Why it matters:** untracking removes a file from the tip, not from the past.
Anyone with read access can still check out an old commit and extract the key
plus its passwords. A build signed with that key installs as a silent in-place
update over Wowzee — exactly the trust the `/share` sideload path rests on.

**Clear it:**

```bash
git filter-repo --invert-paths \
  --path android/app/ci-upload.jks \
  --path android/key.properties
git push --force --all
git push --force --tags
```

Then every existing clone must be re-cloned — a `pull` after a rewrite
reintroduces the old objects. The key has already been rotated
(`wowzee_release`, 4096-bit RSA, SHA384), so the one in history is dead weight
rather than the live key; purging it closes the window on old builds.

**Also required, and not detectable from source:** the four signing secrets
must exist in the repo settings (see
`.github/workflows/flutter-apk-build.yml`, "Ensure CI signing keystore"):

| secret | value |
| --- | --- |
| `ANDROID_KEYSTORE_B64` | `base64 -w0 android/app/wowzee-release.jks` |
| `ANDROID_KEYSTORE_PASSWORD` | store password |
| `ANDROID_KEY_PASSWORD` | key password |
| `ANDROID_KEY_ALIAS` | `wowzee_release` |

**Until they are set, CI still builds** — it warns, sets
`UNSTABLE_SIGNING=1`, and lets `build.gradle.kts` fall back to debug signing.
A red run puts no APK in anyone's hands, which defeats the point of the job.

The cost of that fallback is a per-runner key, so the signature differs
between runs and an in-place update over a previous build fails with "package
appears to be invalid". **That cost is zero for the current cycle**, because
the key rotation already broke in-place updates for every installed device —
the tester uninstalls first either way. It stops being free the moment these
secrets are set and upgrades are expected to work, which is exactly when the
fallback branch stops being taken.

So an APK from a run that printed the `Unstable signing` warning is
**fresh-install only**. Uninstall Wowzee before installing it.

---

## P2 — `applicationId` is still `com.example.loca_v6`

**Why it matters:** `com.example.*` is the Android Studio template default.
Play Protect weights it heavily, because no legitimate shipped app carries it,
and Play will not accept the package at all.

**Why it is bundled with P1:** renaming the package is as breaking as rotating
the key — a new `applicationId` is a different app, so the old one stays
installed alongside it. The key rotation already breaks in-place updates for
every installed device. Doing both in one migration costs users one reinstall
instead of two.

**Clear it:** rename in `android/app/build.gradle.kts` (`namespace` and
`applicationId`), move the Kotlin package directories, update the manifest's
accessibility-service name, and re-check anything keyed to the package name
(Supabase config, the `loca_v6/pip` and `loca_v6/installer` channel names, the
`${applicationId}.fileProvider` authority).

---

## P3 — E2 / Supabase credentials were literals in the workflow

**State:** `E2_ACCESS_KEY` and `E2_SECRET` appear as plaintext `||` fallbacks
in `.github/workflows/flutter-apk-build.yml`, for the `wowzee-bot` bucket.

**Why it matters:** these are live credentials in a tracked file, on the same
footing as the signing key was. **Deleting the text does not revoke them** —
they stay valid at Supabase until rotated there.

**Clear it:** rotate the S3 access key in the Supabase dashboard, put the new
values in repo secrets, and remove the `|| '...'` fallbacks so a missing
secret fails the build instead of silently using a published key.

---

## P4 — V1 signing is on and `minSdk` is unpinned

**State:** `enableV1Signing = true` in `android/app/build.gradle.kts`, with
`minSdk = flutter.minSdkVersion`.

**Why it matters:** V1 (JAR) signing is only required below API 24, and it is
the scheme behind the Janus tampering class. V2/V3 are what modern devices
verify. But V1 cannot be dropped without knowing `minSdk`, and that value is
inherited from whichever Flutter SDK builds the app rather than pinned here —
so dropping it blind would break installs on API 21–23 devices.

**Clear it:** pin `minSdk` explicitly in `build.gradle.kts`. If it is ≥ 24,
set `enableV1Signing = false` and add `enableV3Signing = true`. If the product
still needs API 21–23, leave V1 on and note that here instead.

---

## Not a peg, but owed

`DeviceIdentityService.getHardwareId()` is implemented end to end — native
`DeviceIdentityPlugin.kt` computes SHA-256 of `ANDROID_ID`, `MainActivity`
registers the channel — and called from nowhere. It stays in the tree
deliberately.

Wiring it needs a chainz2 change first: `ClientDevice` has no `hardware_id`
column, so sending the value would be inert. The dedupe belongs on the
backend — same `hardware_id`, same device row, with a new wallet UUID linked
to it.

Worth knowing before anyone treats this as the fix for "30 device rows from
one test phone": per `build.gradle.kts`'s own comment, every CI build used to
carry a different signature, which forces uninstall-before-install, which
wipes app data and mints a fresh anonymous Supabase UUID. Stable signing may
remove the cause. `hardware_id` is what would make the churn *recoverable*
when it does happen.
