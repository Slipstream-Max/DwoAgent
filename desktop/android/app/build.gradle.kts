plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.dwoagent.mobile"
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.dwoagent.mobile"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    val signingPath = providers.environmentVariable("DWO_ANDROID_KEYSTORE").orNull
    val signingPassword = providers.environmentVariable("DWO_ANDROID_SIGNING_PASSWORD").orNull
    if (!signingPath.isNullOrBlank()) {
        signingConfigs.create("distribution") {
            storeFile = file(signingPath)
            storePassword = requireNotNull(signingPassword)
            keyAlias = "dwoagent-mobile"
            keyPassword = signingPassword
        }
    }
    buildTypes {
        release {
            // No fallback to the debug certificate for a distribution build.
            signingConfig = signingConfigs.findByName("distribution")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // Same version as flutter_local_notifications. Provides Live Updates on API 36.0.
    implementation("androidx.core:core:1.19.0")
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

flutter {
    source = "../.."
}

// Package just the Flutter target ABIs. Only dialers are built on mobile.
// No system VPN permission or downloaded executables.
val connectProject = rootProject.file("../../backend/connect")
val connectLibs = layout.buildDirectory.dir("generated/dwoConnect/jniLibs")
val connectNdk = androidComponents.sdkComponents.ndkDirectory
val connectPlatforms = (findProperty("target-platform") as? String
    ?: "android-arm,android-arm64,android-x64").split(",")
val connectRelease = gradle.startParameter.taskNames.any {
    it.contains("release", ignoreCase = true) || it.contains("profile", ignoreCase = true)
}
val buildConnect by tasks.registering {
    inputs.files(connectProject.resolve("Cargo.toml"), connectProject.resolve("Cargo.lock"))
    inputs.dir(connectProject.resolve("src"))
    inputs.property("platforms", connectPlatforms)
    inputs.property("release", connectRelease)
    inputs.property("ndk", flutter.ndkVersion)
    outputs.dir(connectLibs)
    doLast {
        val os = System.getProperty("os.name")
        val host = when {
            os.startsWith("Windows") -> "windows-x86_64"
            os.startsWith("Mac") -> "darwin-x86_64"
            else -> "linux-x86_64"
        }
        val bin = connectNdk.get().asFile.resolve("toolchains/llvm/prebuilt/$host/bin")
        val suffix = if (os.startsWith("Windows")) ".exe" else ""
        val clang = bin.resolve("clang$suffix").absolutePath
        val output = connectLibs.get().asFile
        val artifacts = connectPlatforms.map { platform ->
            val (abi, target) = when (platform) {
                "android-arm64" -> "arm64-v8a" to "aarch64-linux-android"
                "android-arm" -> "armeabi-v7a" to "armv7-linux-androideabi"
                "android-x64" -> "x86_64" to "x86_64-linux-android"
                else -> error("Unsupported Android platform $platform")
            }
            val compilerTarget = target.replace("armv7-", "armv7a-") + "24"
            val key = target.replace('-', '_')
            val cargoKey = "CARGO_TARGET_" + key.uppercase()
            val args = mutableListOf("cargo", "rustc", "--locked", "--target-dir", "target",
                "--lib", "--no-default-features", "--crate-type", "cdylib", "--target", target)
            if (connectRelease) args.add("--release")
            val build = ProcessBuilder(args).directory(connectProject).redirectErrorStream(true)
            build.environment().apply {
                put("CC_$key", clang)
                put("CFLAGS_$key", "--target=$compilerTarget")
                put("AR_$key", bin.resolve("llvm-ar$suffix").absolutePath)
                put("${cargoKey}_LINKER", clang)
                put("${cargoKey}_RUSTFLAGS",
                    "-C link-arg=--target=$compilerTarget -C link-arg=-Wl,-z,max-page-size=16384")
            }
            val process = build.start()
            process.inputStream.bufferedReader().useLines { lines ->
                lines.forEach { logger.lifecycle(it) }
            }
            check(process.waitFor() == 0) { "dwo-connect build failed for $target" }
            val profile = if (connectRelease) "release" else "debug"
            abi to connectProject.resolve("target/$target/$profile/libdwo_connect.so")
        }
        output.listFiles()?.filter { dir -> artifacts.none { it.first == dir.name } }
            ?.forEach { it.resolve("libdwo_connect.so").delete() }
        for ((abi, lib) in artifacts) {
            lib.copyTo(output.resolve("$abi/libdwo_connect.so"), overwrite = true)
        }
    }
}
android.sourceSets.getByName("main").jniLibs.srcDir(connectLibs.get().asFile)
tasks.named("preBuild").configure { dependsOn(buildConnect) }
