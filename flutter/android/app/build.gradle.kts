plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// The Play packager sets maximPlay explicitly. Also cover direct Flutter and
// Gradle bundleRelease invocations without changing locally installed APKs.
val playBundle = providers.gradleProperty("maximPlay").orNull == "true" ||
    gradle.startParameter.taskNames.any { it.substringAfterLast(':') in setOf("bundle", "bundleRelease") }

android {
    namespace = "one.maxim.maxim_messenger"
    compileSdk = 36
    ndkVersion = "26.3.11579264"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        applicationId = "one.maxim.maxim_messenger.mobile"
        // Play automatic protection requires minSdk >= 24.
        minSdk = if (playBundle) 24 else 23
        targetSdk = if (playBundle) maxOf(36, flutter.targetSdkVersion) else flutter.targetSdkVersion
        if (playBundle) {
            ndk { abiFilters += listOf("armeabi-v7a", "arm64-v8a", "x86_64") }
        }
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    if (playBundle) {
        sourceSets.getByName("release").manifest.srcFile("src/play/AndroidManifest.xml")
    }

    buildTypes {
        release {
            // Google Play bundles are signed separately with the upload key.
            signingConfig = if (playBundle) null else signingConfigs.getByName("debug")
        }
    }
}

flutter {
    source = "../.."
}
