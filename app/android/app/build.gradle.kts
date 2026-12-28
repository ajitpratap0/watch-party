import com.google.firebase.crashlytics.buildtools.gradle.CrashlyticsExtension

plugins {
    id("com.android.application")
    id("com.google.firebase.crashlytics")
    // Omit the Performance plugin to keep automatic HTTP tracing off.
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "app.watchparty.watch_party"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    // The optional test signing override requires an existing keystore file.
    // Public CI clears both inputs and uses the runner's default debug key.
    // For Google sign-in, check the certificate on the installed build.
    val testKeystore = System.getenv("WP_TEST_KEYSTORE")?.let { file(it) }?.takeIf { it.exists() }
    signingConfigs {
        if (testKeystore != null) {
            create("phoneTest") {
                storeFile = testKeystore
                storePassword = System.getenv("WP_TEST_KEYSTORE_PASSWORD")
                keyAlias = "watchparty-test"
                keyPassword = System.getenv("WP_TEST_KEYSTORE_PASSWORD")
            }
        }
    }

    defaultConfig {
        applicationId = "app.watchparty.watch_party"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        // Generate Crashlytics build IDs locally. Never upload build artifacts.
        configureEach {
            configure<CrashlyticsExtension> {
                mappingFileUploadEnabled = false
                nativeSymbolUploadEnabled = false
            }
        }
        debug {
            if (testKeystore != null) signingConfig = signingConfigs.getByName("phoneTest")
        }
        release {
            // Hand off an unsigned APK for separate, approved signing.
            // Neither the runner's debug key nor phoneTest belongs here.
            signingConfig = null
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    testImplementation("junit:junit:4.13.2")
}
