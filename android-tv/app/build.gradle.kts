plugins {
    id("com.android.application") version "9.1.1"
    id("org.jetbrains.kotlin.plugin.compose") version "2.2.10"
}

android {
    namespace = "local.relay.iptv.tv"
    compileSdk = 37

    defaultConfig {
        applicationId = "local.relay.iptv.tv"
        minSdk = 24
        targetSdk = 37
        versionCode = 1
        versionName = "0.1.0"
    }
    buildFeatures { compose = true }
}

dependencies {
    implementation("androidx.activity:activity-compose:1.11.0")
    implementation("androidx.tv:tv-material:1.0.1")
    implementation("androidx.compose.foundation:foundation:1.9.3")
}
