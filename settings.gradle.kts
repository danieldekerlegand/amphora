import org.gradle.api.initialization.resolve.RepositoriesMode

pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        // Google's mirror of Maven Central, for tests only. Robolectric's runtime is a 159 MB jar, and
        // Maven Central refuses it to CI with 429 often enough to fail the job (three runs, 2026-12-25).
        maven("https://maven-central.storage-download.googleapis.com/maven2") {
            content { includeGroup("org.robolectric") }
        }
        mavenCentral()
    }
}

rootProject.name = "Amphora"
include(":android")
