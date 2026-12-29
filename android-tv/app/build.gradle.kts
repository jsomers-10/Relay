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
        versionCode = 4
        versionName = "0.4.0"
    }
    buildFeatures { compose = true }
}

dependencies {
    implementation("androidx.work:work-runtime:2.10.5")
    implementation("androidx.media3:media3-exoplayer-rtsp:1.9.3")
    implementation("androidx.media3:media3-exoplayer-dash:1.9.3")
    implementation("androidx.media3:media3-exoplayer-hls:1.9.3")
    implementation("androidx.media3:media3-ui:1.9.3")
    implementation("androidx.media3:media3-datasource-okhttp:1.9.3")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    testImplementation("junit:junit:4.13.2")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.9.4")
    implementation("androidx.activity:activity-compose:1.11.0")
    implementation("androidx.tv:tv-material:1.0.1")
    implementation("androidx.compose.foundation:foundation:1.9.3")
}

// Share the desktop directory without packaging its workspace or private media.
val stationAssets = tasks.register<Copy>("stationAssets") {
    from(rootProject.file("../Stations.json"))
    into(layout.buildDirectory.dir("stationAssets"))
}
android.sourceSets["main"].assets.srcDir(layout.buildDirectory.dir("stationAssets").get().asFile)
tasks.named("preBuild") { dependsOn(stationAssets) }
