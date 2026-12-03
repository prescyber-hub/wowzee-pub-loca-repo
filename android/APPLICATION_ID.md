# Application ID

Current project uses:

    applicationId = "com.example.loca_v6"
    namespace     = "com.example.loca_v6"

`com.example.*` is a template ID. Play Console rejects it for production,
and sideloaded builds with example IDs look more suspicious to Play Protect.

Recommended production ID (pick one and keep it forever):

    com.wowzee.loca
    com.loca_v6.app

In `android/app/build.gradle.kts` change BOTH:

    namespace = "com.wowzee.loca"
    applicationId = "com.wowzee.loca"

If native/plugin code references `com.example.loca_v6` or `com.loca_v6`,
search-and-update package paths carefully, or keep namespace as-is and only
change applicationId (namespace can stay for Kotlin packages; applicationId
is what users install).

For a first clean install on a device that already has the old package:

    adb uninstall com.example.loca_v6

Then install the new signed release. Different applicationId = parallel install
possible, but wallet data will not migrate automatically.
