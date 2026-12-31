// Top-level build file. Plugin versions are pinned here and applied
// per-module. Combo is chosen for compileSdk/targetSdk 35:
// AGP 8.7.3 needs Gradle 8.9 + JDK 17; Kotlin 2.0.21 pairs with the
// Compose compiler plugin of the same version.
plugins {
    id("com.android.application") version "8.7.3" apply false
    id("org.jetbrains.kotlin.android") version "2.0.21" apply false
    id("org.jetbrains.kotlin.plugin.compose") version "2.0.21" apply false
    id("org.jetbrains.kotlin.plugin.serialization") version "2.0.21" apply false
}
