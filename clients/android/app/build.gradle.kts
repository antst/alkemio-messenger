import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
}

android {
    namespace = "io.alkem.messenger"
    compileSdk = 35
    ndkVersion = "27.2.12479018"

    defaultConfig {
        applicationId = "io.alkem.messenger"
        minSdk = 26
        targetSdk = 35
        versionCode = System.getenv("ALKEMIO_VERSION_CODE")?.toIntOrNull()?.coerceAtLeast(1) ?: 1
        versionName = System.getenv("ALKEMIO_VERSION_NAME")?.takeIf { it.isNotBlank() } ?: "0.0.1"

        ndk {
            abiFilters += listOf("arm64-v8a", "x86_64")
        }

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        vectorDrawables {
            useSupportLibrary = true
        }
    }

    signingConfigs {
        val storePath = System.getenv("ALKEMIO_RELEASE_STORE_FILE")
        val storePass = System.getenv("ALKEMIO_RELEASE_STORE_PASSWORD")
        val keyAliasEnv = System.getenv("ALKEMIO_RELEASE_KEY_ALIAS")
        val keyPass = System.getenv("ALKEMIO_RELEASE_KEY_PASSWORD")
        if (!storePath.isNullOrBlank() &&
            !storePass.isNullOrBlank() &&
            !keyAliasEnv.isNullOrBlank() &&
            !keyPass.isNullOrBlank()
        ) {
            create("release") {
                storeFile = file(storePath)
                storePassword = storePass
                keyAlias = keyAliasEnv
                keyPassword = keyPass
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            signingConfigs.findByName("release")?.let { signingConfig = it }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    sourceSets {
        getByName("main") {
            kotlin.srcDirs("src/main/java", "src/generated/kotlin")
        }
    }

    testOptions {
        unitTests {
            isIncludeAndroidResources = true
            isReturnDefaultValues = true
        }
    }

    packaging {
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

val syncGeneratedSources by tasks.registering {
    description = "Syncs UniFFI Kotlin bindings and Clarity design tokens from repo target/ if present."
    val repoRoot = rootProject.projectDir.parentFile.parentFile
    val uniffiSrc = file("$repoRoot/target/uniffi-kotlin/uniffi/alkemio_ffi/alkemio_ffi.kt")
    val uniffiDst = file("src/generated/kotlin/uniffi/alkemio_ffi/alkemio_ffi.kt")
    val designSrc = file("$repoRoot/target/design-kotlin/AlkemioClarityTokens.kt")
    val designDst = file("src/generated/kotlin/io/alkem/messenger/design/AlkemioClarityTokens.kt")

    doLast {
        if (uniffiSrc.exists()) {
            uniffiDst.parentFile.mkdirs()
            val raw = uniffiSrc.readText(Charsets.UTF_8)
            val conflictRegex = Regex(
                """val `message`: kotlin\.String\n(\s*)\) : FfiException\(\) \{\n\s*override val message\n\s*get\(\) = "message=\$\{ `message` \}"\n\s*\}""",
            )
            val matchCount = conflictRegex.findAll(raw).count()
            if (matchCount == 0) {
                throw GradleException(
                    "Expected UniFFI FfiException `message` conflict pattern not found in alkemio_ffi.kt. " +
                        "Upstream UniFFI may have fixed this — please inspect and update syncGeneratedSources.",
                )
            }
            val patched = conflictRegex.replace(raw) { m ->
                "override val `message`: kotlin.String\n${m.groupValues[1]}) : FfiException()"
            }
            uniffiDst.writeText(patched, Charsets.UTF_8)
        }
        if (designSrc.exists()) {
            designDst.parentFile.mkdirs()
            designSrc.copyTo(designDst, overwrite = true)
        }
        if (!uniffiDst.exists() || !designDst.exists()) {
            throw GradleException(
                "Missing generated Kotlin sources. Run scripts/build-android-ffi.sh from the repository root first."
            )
        }
    }
}

tasks.named("preBuild") {
    dependsOn(syncGeneratedSources)
}

dependencies {
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.activity.compose)

    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.graphics)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.compose.foundation)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.material3.window.size)

    implementation(libs.androidx.navigation.compose)
    implementation(libs.androidx.browser)
    implementation(libs.coil.compose)
    implementation(libs.livekit.android)
    implementation(libs.kotlinx.coroutines.android)
    implementation("${libs.jna.aar.get()}@aar")

    debugImplementation(libs.androidx.compose.ui.tooling)
    debugImplementation(libs.androidx.compose.ui.test.manifest)

    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.robolectric)
    testImplementation(libs.androidx.test.core)
    testImplementation(libs.jna.jvm)
    testImplementation(platform(libs.androidx.compose.bom))
    testImplementation(libs.androidx.compose.ui.test.junit4)
}
