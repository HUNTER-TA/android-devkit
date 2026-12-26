plugins {
    alias(libs.plugins.android.library)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
    `maven-publish`
}

val libVersion = libs.versions.updaterLib.get()

android {
    namespace = "io.github.hunterta.updater"
    compileSdk = 35

    defaultConfig {
        minSdk = 33
        consumerProguardFiles("consumer-rules.pro")
    }

    buildTypes {
        release {
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    buildFeatures {
        compose = true
    }

    lint {
        abortOnError = true
        warningsAsErrors = false
        checkDependencies = false
    }

    publishing {
        singleVariant("release") {
            withSourcesJar()
        }
    }
}

dependencies {
    implementation(libs.androidx.core.ktx)
    implementation(libs.kotlinx.coroutines.android)

    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.material.icons.extended)

    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.org.json)
}

publishing {
    publications {
        register<MavenPublication>("release") {
            groupId = "io.github.hunter-ta"
            artifactId = "android-updater"
            version = libVersion

            afterEvaluate {
                from(components["release"])
            }

            pom {
                name.set("HUNTER-TA Android Updater")
                description.set("Lightweight GitHub Releases in-app updater with SHA-256 verification and Compose Material 3 UI")
                url.set("https://github.com/HUNTER-TA/android-devkit")
            }
        }
    }
    repositories {
        maven {
            name = "LocalStaging"
            val stagingPath = System.getenv("MAVEN_STAGING_DIR")
                ?: rootProject.layout.buildDirectory.dir("maven-staging").get().asFile.absolutePath
            url = uri(file(stagingPath))
        }
    }
}
