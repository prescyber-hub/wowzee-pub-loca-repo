// Auto-patch namespace for old plugins that don't declare it (required by AGP 8.x+)
// Applied before evaluation so each library subproject gets a stable namespace.
subprojects {
    afterEvaluate {
        extensions.findByName("android")?.let { ext ->
            val android = ext as? com.android.build.gradle.LibraryExtension ?: return@let
            if (android.namespace == null) {
                android.namespace = group.toString().ifBlank { project.name }
            }
        }
    }
}

allprojects {
    repositories {
        google()
        mavenCentral()
        // FrostWire Maven repository for jlibtorrent 2.x (required for com.frostwire:* artifacts)
        // See: https://github.com/frostwire/frostwire-jlibtorrent#maven
        maven {
            url = uri("https://dl.frostwire.com/maven")
            content {
                includeGroup("com.frostwire")
            }
        }
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
