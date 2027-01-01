plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

// The same numbers as in the other editions' builds: versions.env.
val versions = providers.fileContents(rootProject.layout.projectDirectory.file("../versions.env")).asText.get()
    .lines().mapNotNull { line -> line.substringBefore('#').split('=', limit = 2).takeIf { it.size == 2 } }
    .associate { it[0].trim() to it[1].trim() }

/** The app's own number, counted up by the workflow. */
val build = providers.environmentVariable("AYIME_BUILD").orElse("1").get().toInt()

android {
    namespace = "com.atlanyuey.ayime"
    compileSdk { version = release(37) { minorApiLevel = 2 } }
    buildToolsVersion = "37.0.0"
    ndkVersion = versions.getValue("ANDROID_NDK_VERSION")

    defaultConfig {
        applicationId = "com.atlanyuey.ayime"
        minSdk = versions.getValue("ANDROID_MIN_SDK").toInt()
        targetSdk = 37
        versionCode = build
        versionName = "0.1.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        ndk { abiFilters += providers.gradleProperty("abis").orElse("arm64-v8a,x86_64").get().split(',') }
        externalNativeBuild { cmake { arguments += "-DANDROID_STL=c++_static" } }
        // Signing in to Google Drive needs a client made for this package and its signature.
        val client = providers.environmentVariable("AYIME_GOOGLE_CLIENT").orElse("").get()
        buildConfigField("String", "GOOGLE_CLIENT", "\"$client\"")
        // Its answer comes as a link that starts with the client, the other way round.
        manifestPlaceholders["googleScheme"] = client.split('.').reversed().joinToString(".").ifEmpty { "com.atlanyuey.ayime.google" }
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = versions.getValue("ANDROID_CMAKE_VERSION")
        }
    }

    sourceSets["main"].assets.srcDirs("src/main/assets", "../data/assets")

    buildFeatures {
        compose = true
        buildConfig = true
    }

    androidResources {
        // Mapped right from the package.
        noCompress += listOf("ttf", "gguf")
        localeFilters += listOf("zh-rCN", "en")
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard.pro")
            // Signed afterwards, with a key that only its owner has.
        }
    }

    packaging { resources.excludes += listOf("META-INF/*", "DebugProbesKt.bin", "kotlin/**") }
    lint {
        // The views are made in code and live as long as the process; http is for devices at home (network.xml).
        disable += setOf("MissingTranslation", "ViewConstructor", "StaticFieldLeak", "UseKtx", "AcceptsUserCertificates", "InsecureBaseConfiguration", "ChromeOsAbiSupport")
    }
}

kotlin { jvmToolchain(21) }

dependencies {
    implementation(project(":core"))
    implementation(libs.coroutines.android)
    implementation(libs.androidx.core)
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui)
    implementation(libs.compose.foundation)
    implementation(libs.compose.material3)
    implementation(libs.activity.compose)
    implementation(libs.navigation3.runtime)
    implementation(libs.navigation3.ui)
    implementation(libs.lifecycle.compose)
    implementation(libs.camera.camera2)
    implementation(libs.camera.lifecycle)
    implementation(libs.camera.compose)
    implementation(libs.work)
    implementation(libs.zxing)
    implementation(libs.okhttp)
    androidTestImplementation(libs.test.runner)
    androidTestImplementation(libs.test.rules)
    androidTestImplementation(libs.uiautomator)
    androidTestImplementation(libs.junit)
}
