plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.atomylab.paddle_scope"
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
        applicationId = "com.atomylab.paddle_scope"
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("test") {
            // Same test-only key as link_app (project files, not in git), so every
            // build signs the same way and installs over the previous one.
            // Without it the machine's default debug key is used.
            val path = providers.gradleProperty("linkAppKeystore").orNull
                ?: System.getenv("ORG_GRADLE_PROJECT_linkAppKeystore")
            if (path != null) {
                storeFile = file(path)
                storePassword = providers.gradleProperty("linkAppKeystorePassword").orNull ?: "android"
                keyAlias = providers.gradleProperty("linkAppKeyAlias").orNull ?: "linkapp"
                keyPassword = providers.gradleProperty("linkAppKeystorePassword").orNull ?: "android"
            } else {
                initWith(getByName("debug"))
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("test")
        }
        debug {
            signingConfig = signingConfigs.getByName("test")
        }
    }
}

flutter {
    source = "../.."
}
