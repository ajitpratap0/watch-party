plugins {
    // AGP 9 compiles Kotlin itself.
    id("com.android.application")
}

android {
    namespace = "app.watchparty.synctrial"
    compileSdk = 36

    defaultConfig {
        // A separate package: installing or removing the trial never touches Watch Party.
        applicationId = "app.watchparty.synctrial"
        minSdk = 29
        targetSdk = 36
        versionCode = 1
        versionName = "trial-1"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

dependencies {
    testImplementation("junit:junit:4.13.2")
}
