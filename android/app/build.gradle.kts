import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
    // Generates Java classes from the Android TV Remote .proto files
    // (android/app/src/main/proto/). javalite keeps the runtime small.
    id("com.google.protobuf") version "0.9.4"
}

// Release signing. Without this, `flutter build apk --release` fell back to
// the DEBUG keystore -- and CI runners have no ~/.android/debug.keystore, so
// Gradle minted a fresh random one every run. Every build therefore carried a
// different signature, and installing build N over build N-1 died at the
// signature check with INSTALL_FAILED_UPDATE_INCOMPATIBLE ("App not installed",
// right at the end of the install).
//
// key.properties is NEVER committed; CI writes it from repo secrets (see
// .github/workflows/flutter-apk-build.yml). If it's absent -- e.g. a local
// checkout without the secrets -- we fall back to debug signing so the build
// still works, just without upgrade-compatible signatures.
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties()
val hasReleaseKeystore = keystorePropertiesFile.exists()
if (hasReleaseKeystore) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "com.wowzee.loca"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.wowzee.loca"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // P4 (2026-12-07): pin minSdk explicitly instead of inheriting
        // flutter.minSdkVersion, which drifts with the Flutter toolchain.
        // API 24+ lets us drop V1 (JAR) signing — the Janus tampering scheme —
        // and rely on V2/V3, which modern devices verify strictly. This drops
        // API 21–23 support; the app already targets API 33+ (POST_NOTIFICATIONS,
        // FOREGROUND_SERVICE_DATA_SYNC), so that floor is consistent.
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk {
            // Flutter does not ship a release engine for 32-bit x86 – do not add "x86" here
            abiFilters += listOf("armeabi-v7a", "arm64-v8a", "x86_64")
        }
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = rootProject.file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
                enableV1Signing = false
                enableV2Signing = true
                enableV3Signing = true
            }
        }
    }

    // BouncyCastle's jdk18on artifacts (bcprov/bcpkix/bcutil) and jspecify
    // all ship an identical META-INF/versions/9/OSGI-INF/MANIFEST.MF path as
    // part of being multi-release jars. mergeReleaseJavaResource fails on the
    // duplicate unless told which copy to keep; content is packaging
    // metadata only, so any one copy is fine.
    packaging {
        resources {
            pickFirsts += "META-INF/versions/9/OSGI-INF/MANIFEST.MF"
            pickFirsts += "META-INF/versions/9/module-info.class"
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            // Do not set isMinifyEnabled / isShrinkResources here — Flutter/AGP
            // defaults apply. Setting minify=false while shrink is on breaks configure.
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    // Torrent functionality now uses libtorrent_flutter (FFI) - no jlibtorrent needed

    // Android TV Remote protocol v2 (ported from tronikos/androidtvremote2, Apache-2.0)
    implementation("com.google.protobuf:protobuf-javalite:3.25.3")
    // Self-signed X.509 cert builder for TvRemoteCert's software RSA client
    // identity (java.security has no certificate-generation API of its own).
    // jdk18on artifacts avoid the classpath clashes older bcprov/bcpkix
    // artifacts had with Android's own trimmed-down BC-derived classes.
    implementation("org.bouncycastle:bcpkix-jdk18on:1.78.1")
}

protobuf {
    protoc {
        artifact = "com.google.protobuf:protoc:3.25.3"
    }
    generateProtoTasks {
        all().forEach { task ->
            task.builtins {
                // Android projects don't get a pre-registered "java" builtin from
                // the protobuf plugin (only JVM projects do), so create it rather
                // than looking it up -- named() fails with
                // "PluginOptions with name 'java' not found".
                create("java") {
                    option("lite")
                }
            }
        }
    }
}
