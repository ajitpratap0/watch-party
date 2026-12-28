import com.google.firebase.crashlytics.buildtools.gradle.CrashlyticsExtension
import java.net.URI
import java.security.MessageDigest
import java.util.Base64

plugins {
    id("com.android.application")
    id("com.google.firebase.crashlytics")
    // Omit the Performance plugin to keep automatic HTTP tracing off.
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Flutter passes the same base64-encoded definitions to Dart and Gradle.
// Pick one channel for the package, native Firebase resources and links.
val buildDefines = providers.gradleProperty("dart-defines").orNull.orEmpty()
    .split(',').filter { it.isNotEmpty() }
    .map { Base64.getDecoder().decode(it).toString(Charsets.UTF_8) }
    .groupBy({ it.substringBefore('=') }, { it.substringAfter('=', "") })

fun define(name: String): String? {
    val entries = buildDefines[name] ?: return null
    require(entries.size == 1) { "Duplicate Android build setting: $name" }
    return entries.single()
}

val beta = when (define("WP_ANDROID_BETA")) {
    "true" -> true
    "false", null -> false
    else -> error("WP_ANDROID_BETA must be true or false")
}
val betaHost = "watch-party-beta.watchparty-f3678.workers.dev"
val linkHost = if (beta) betaHost else "watch-party.watchparty-f3678.workers.dev"
val betaClientKey = define("WP_BETA_FIREBASE_API_KEY")
if (beta) {
    // A client key for the wrong project can route Firebase Auth incorrectly.
    // Pin the public Android SDK configuration without logging the input.
    val digest = MessageDigest.getInstance("SHA-256")
        .digest(betaClientKey.orEmpty().toByteArray())
        .joinToString("") { "%02x".format(it) }
    require(digest == "d9f3d25b065222917919afe447427dc2e579480fb9b9e34a9aca0ca6b479f49b") {
        "Supply the registered beta Android SDK configuration."
    }
    require(listOf("API_BASE", "INVITE_BASE").all { (define(it) ?: "https://$linkHost") == "https://$linkHost" } &&
        define("AUTH_EMULATOR").isNullOrEmpty() && define("GOOGLE_SERVER_CLIENT_ID").isNullOrEmpty()) {
        "Use staging origins and guest authentication for the isolated Android beta."
    }
} else {
    require(betaClientKey == null) { "Beta SDK configuration requires WP_ANDROID_BETA=true." }
    for (setting in listOf("API_BASE", "INVITE_BASE")) {
        val origin = define(setting) ?: continue
        val host = runCatching { URI(origin).host }.getOrNull()
        require(host?.trimEnd('.')?.equals(betaHost, ignoreCase = true) != true) {
            "The staging host requires WP_ANDROID_BETA=true."
        }
    }
}

// Only opt-in debug builds package the translator and its manifest.
val translationTest = define("WP_TRANSLATION") == "true"
val dictationTest = define("WP_DICTATION") == "true"

androidComponents {
    if (dictationTest) {
        onVariants(selector().withBuildType("debug")) { variant ->
            // Merge alongside the optional translation overlay, never into release.
            variant.sources.manifests.addStaticManifestFile("src/dictation/AndroidManifest.xml")
        }
    }
}

android {
    if (dictationTest) {
        sourceSets.getByName("debug").kotlin.srcDir("src/dictation/kotlin")
        sourceSets.getByName("testDebug").kotlin.srcDir("src/dictationTest/kotlin")
    }
    sourceSets.getByName("debug") {
        if (translationTest) {
            kotlin.srcDir("src/translation/kotlin")
            manifest.srcFile("src/translation/AndroidManifest.xml")
        }
    }
    namespace = "app.watchparty.watch_party"
    sourceSets.getByName("main").res.srcDir(if (beta) "src/beta/res" else "src/production/res")
    if (beta) {
        sourceSets.getByName("release").manifest.srcFile("src/beta/AndroidManifest.xml")
    }
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    // The optional test signing override requires an existing keystore file.
    // Public CI clears both inputs and uses the runner's default debug key.
    // For Google sign-in, check the certificate on the installed build.
    val testKeystore = if (beta) null else System.getenv("WP_TEST_KEYSTORE")?.let { file(it) }?.takeIf { it.exists() }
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
        applicationId = if (beta) "app.watchparty.watch_party.beta" else "app.watchparty.watch_party"
        manifestPlaceholders["inviteHost"] = linkHost
        manifestPlaceholders["appLabel"] = if (beta) "SyncRoom Beta" else "Watch Party"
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
    if (translationTest) {
        check(flutter.minSdkVersion >= 23)
        add("debugImplementation", "com.google.mlkit:translate:17.0.3")
    }
    testImplementation("junit:junit:4.13.2")
}
