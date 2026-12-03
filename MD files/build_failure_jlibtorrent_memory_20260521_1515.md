# Build Failure Analysis: jlibtorrent Maven Resolution & Recurring Memory Constraints
**Date:** 2026-05-21 15:15:00+03:00
**Author:** Kilo (examination based on provided build log and codebase audit)
**Latest Failing Command:** `flutter build apk --release`
**Status:** Root causes identified; no code changes yet

---

## Executive Summary
Two persistent categories of build failures for `loca_v6` Android release APK:

1. **Primary (Latest Failure):** Dependency resolution for `com.frostwire:jlibtorrent:2.0.12.9` (and architecture variants) — artifacts exist but Gradle cannot find them because the FrostWire Maven repository (`https://dl.frostwire.com/maven`) was never added to the project.
2. **Recurring "Memory Constraint" Failures:** JVM heap / JIT / GC configuration in `android/gradle.properties` (tuned on 2026-05-20 for old Sandy Bridge CPU C2 crashes) uses `-Xmx3072m` + custom flags that cause "could not reserve enough space" / OOM / daemon spawn failures on memory-constrained environments (CI runners, low-RAM dev machines, Docker, etc.).

The 2026-05-21 torrent integration sprint added the five jlibtorrent lines without the required repository declaration, causing the exact failure shown in the reference log below.

---

## Reference: Exact Failure from Latest Attempt (2026-05-21)
```
Font asset "MaterialIcons-Regular.otf" was tree-shaken, reducing it from 1645184 to 6196 bytes (99.6% reduction). Tree-shaking can be disabled by providing the --no-tree-shake-icons flag when building your app.

FAILURE: Build failed with an exception.

* What went wrong:
Execution failed for task ':app:checkReleaseAarMetadata'.
> Could not resolve all files for configuration ':app:releaseRuntimeClasspath'.
   > Could not find com.frostwire:jlibtorrent:2.0.12.9.
     Searched in the following locations:
       - https://dl.google.com/dl/android/maven2/com/frostwire/jlibtorrent/2.0.12.9/jlibtorrent-2.0.12.9.pom
       - https://repo.maven.apache.org/maven2/com/frostwire/jlibtorrent/2.0.12.9/jlibtorrent-2.0.12.9.pom
       - https://storage.googleapis.com/download.flutter.io/com/frostwire/jlibtorrent/2.0.12.9/jlibtorrent-2.0.12.9.pom
       - https://plugins.gradle.org/m2/com/frostwire/jlibtorrent/2.0.12.9/jlibtorrent-2.0.12.9.pom
     Required by:
         project :app
   > Could not find com.frostwire:jlibtorrent-android-arm64:2.0.12.9.
   ... (identical 404s for -arm, -x86_64, -x86 variants)
BUILD FAILED in 2m 8s
```

This matches the declarations introduced in `android/app/build.gradle.kts:48-52` during the 2026-05-21 sprint.

---

## Detailed Examination Findings

### 1. jlibtorrent Dependency Problem (Immediate Blocker)
**Where declared:**
- `android/app/build.gradle.kts:47-52`
```kotlin
dependencies {
    // jlibtorrent dependencies for torrent functionality
    implementation("com.frostwire:jlibtorrent:2.0.12.9")
    implementation("com.frostwire:jlibtorrent-android-arm64:2.0.12.9")
    implementation("com.frostwire:jlibtorrent-android-arm:2.0.12.9")
    implementation("com.frostwire:jlibtorrent-android-x86_64:2.0.12.9")
    implementation("com.frostwire:jlibtorrent-android-x86:2.0.12.9")
}
```

**Repository configuration (insufficient):**
- `android/build.gradle.kts:2-5` (allprojects):
  ```kotlin
  repositories {
      google()
      mavenCentral()
  }
  ```
- `android/settings.gradle.kts:13-16` (pluginManagement) also only google + mavenCentral + gradlePluginPortal.

**Actual location of 2.0.12.9 (verified 2026-05-21):**
- https://dl.frostwire.com/maven/com/frostwire/jlibtorrent/2.0.12.9/ (exists since 2026-05-14 per server index)
- All four `-android-*` variants also published there.
- Official instructions in upstream frostwire-jlibtorrent README require:
  ```groovy
  repositories {
      maven {
          url "https://dl.frostwire.com/maven"
          content { includeGroup "com.frostwire" }
      }
  }
  ```

**Downstream impact:**
- `TorrentEnginePlugin.kt` (package `com.loca_v6`) imports `com.frostwire.jlibtorrent.*` classes (SessionManager, AddTorrentParams, etc.).
- Dart `lib/torrent_engine.dart` + micro-server endpoints are all wired but currently stubbed ("TODO: Call Android native layer").
- `proguard-rules.pro` already has keep rules for jlibtorrent.
- Build never reaches compilation of the Kotlin plugin because of AAR metadata phase failure on releaseRuntimeClasspath.

**Secondary code smell:** The inner `data class TorrentInfo` in the plugin is defined but never used (all handler methods return `Map<String,Any>` / `List<Map>` directly).

### 2. Recurring "Memory Constraint" Failures (Ongoing)
**Source of the tuning (2026-05-20 sprint_burst_20260520.md):**
- Hardware: i5-2500 Sandy Bridge (old CPU) + OpenJDK 17.0.18
- Symptoms seen previously:
  - SIGSEGV in C2 JIT `Matcher::xform()`
  - Serial GC crashes (`MarkSweep::follow_stack`)
  - Kotlin daemon JVM crashes on spawn
- Mitigation added to `android/gradle.properties`:
  ```properties
  org.gradle.jvmargs=-Xmx3072m -XX:MaxMetaspaceSize=512m -XX:ReservedCodeCacheSize=512m \
                    -Dfile.encoding=UTF-8 -XX:+UseG1GC
  kotlin.daemon.jvmargs=-Xmx2048m -XX:MaxMetaspaceSize=256m -XX:+UseG1GC
  org.gradle.workers.max=3
  ```
- These flags (especially 3 GB heap + G1) frequently trigger "memory constraint" / heap reservation errors when:
  - Total system RAM < ~6-8 GB
  - Running inside CI containers / GitHub Actions / GitLab runners with 2-4 GB limits
  - Multiple Gradle daemons or Flutter + Android Studio + emulator
  - Android emulators or other heavy processes active

**Evidence of the pattern:** The 2026-05-20 doc explicitly documents "Build Fix (OpenJDK 17 C2 JIT Crash on Sandy Bridge)" and the resulting gradle.properties changes. The user continues to report "memory constraint" errors on subsequent builds.

**Other memory-related notes in repo:**
- `file_upload_chunking_solution.md` discusses Flask 16 MB upload memory limit (unrelated to Gradle).
- No `.github/workflows` or CI config visible that would pin memory limits.

### 3. Other Observations During Audit
- Namespace `com.example.loca_v6` (build.gradle.kts:9) vs. plugin package `com.loca_v6` (directory + source) — not a build blocker yet but inconsistent with MainActivity location.
- `android/app/proguard-rules.pro` created and contains jlibtorrent keeps.
- All torrent REST handlers in `lib/micro-server.dart:3096+` are stub implementations returning static JSON; native bridge never reached.
- No `maven { ... }` block for FrostWire anywhere in the tree (confirmed via grep).
- Version 2.0.12.9 is newer than examples in the 2026-05-21 sprint doc (which referenced 2.0.12.7/2.0.12.8).

---

## Recommended Immediate Actions (Not Yet Applied)
1. Add FrostWire Maven repository to `android/build.gradle.kts` (allprojects.repositories) **and** `settings.gradle.kts` if needed for plugin resolution.
2. (Optional) Pin a slightly older proven version (2.0.12.7) if 2.0.12.9 introduces API drift.
3. For memory constraint mitigation: make heap size conditional or provide a low-memory profile (e.g. `ORG_GRADLE_JVMARGS=-Xmx1536m` override for CI).
4. After repo fix, run `flutter clean && flutter pub get && flutter build apk --release` and verify `TorrentEnginePlugin` compiles against the real jlibtorrent classes.
5. Consider moving all custom Kotlin plugins under `com.example.loca_v6` package for consistency.

---

## Files Examined (Non-Exhaustive)
- `android/app/build.gradle.kts`
- `android/build.gradle.kts`
- `android/settings.gradle.kts`
- `android/gradle.properties`
- `android/app/src/main/kotlin/com/loca_v6/TorrentEnginePlugin.kt`
- `android/app/src/main/kotlin/com/example/loca_v6/MainActivity.kt`
- `lib/torrent_engine.dart`
- `lib/micro-server.dart` (torrent handlers)
- `android/app/proguard-rules.pro`
- `pubspec.yaml`
- `MD files/sprint_burst_torrent_20260521.md`
- `MD files/sprint_burst_20260520.md`
- Upstream verification via https://dl.frostwire.com/maven (live indices)

---

## Conclusion
The current build is blocked at dependency resolution because the jlibtorrent integration work (2026-05-21) omitted the mandatory custom Maven repository. The "memory constraint" complaints are the side-effect of the earlier CPU-specific JVM hardening that set high heap sizes without environment guards. Fixing the repository will unblock the immediate APK build; hardening the Gradle memory config will stop the recurring constraint failures.

Document created fresh per request. No other files modified.
