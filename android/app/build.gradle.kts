plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val signingPath = System.getenv("VEILVAULT_KEYSTORE")
val integrationBuild = System.getenv("VEILVAULT_INTEGRATION_TEST") == "1"
val flutterTarget = providers.gradleProperty("target").orElse("lib/main.dart")
val integrationTarget = flutterTarget.get().replace('\\', '/').contains("integration_test/")
check(!integrationTarget || integrationBuild) {
    "Set VEILVAULT_INTEGRATION_TEST=1 to isolate integration tests from personal vaults."
}
val checkReleaseIdentity = tasks.register("checkReleaseIdentity") {
    val missing = listOf("VEILVAULT_KEYSTORE", "VEILVAULT_STORE_PASSWORD",
        "VEILVAULT_KEY_ALIAS", "VEILVAULT_KEY_PASSWORD")
        .filter { System.getenv(it).isNullOrBlank() }
    val hasKey = !signingPath.isNullOrBlank() && file(signingPath).isFile
    val testing = integrationBuild
    doLast {
        check(!testing) { "Unset VEILVAULT_INTEGRATION_TEST before building a release." }
        check(!integrationTarget) {
            "Integration targets cannot be distributed."
        }
        check(missing.isEmpty()) { "Missing release signing settings: " + missing.joinToString() }
        check(hasKey) { "VEILVAULT_KEYSTORE must point to a signing file." }
    }
}
tasks.matching { it.name == "preReleaseBuild" }.configureEach {
    dependsOn(checkReleaseIdentity)
}

android {
    namespace = "com.example.veilvault"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.example.veilvault"
        if (integrationBuild) {
            applicationIdSuffix = ".integration"
        }
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (!signingPath.isNullOrBlank()) {
            create("production") {
                storeFile = file(signingPath)
                storePassword = System.getenv("VEILVAULT_STORE_PASSWORD")
                keyAlias = System.getenv("VEILVAULT_KEY_ALIAS")
                keyPassword = System.getenv("VEILVAULT_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("production")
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
    implementation("com.google.guava:guava:33.3.1-android")
    implementation("androidx.work:work-runtime:2.8.1")
    implementation("com.google.android.gms:play-services-auth:21.0.0")
    implementation("androidx.biometric:biometric:1.1.0")
    implementation("androidx.documentfile:documentfile:1.0.1")
}
