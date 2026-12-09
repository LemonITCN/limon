import java.util.Base64

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// ---------------- 发布签名（docs/signing.md，永不更换） ----------------
// 发布包必须用正式签名，从环境变量读（scripts/build-control-flutter.sh android 与 CI 设置）：
//   LIMON_ANDROID_KEYSTORE（keystore 文件路径）或 LIMON_ANDROID_KEYSTORE_BASE64（keystore 的 base64）
//   LIMON_ANDROID_KEYSTORE_PASSWORD、LIMON_ANDROID_KEY_ALIAS、LIMON_ANDROID_KEY_PASSWORD
// 缺任何一项时发布构建直接失败，绝不退回调试签名。调试包用调试签名。
data class ReleaseKey(val file: File, val storePassword: String, val alias: String, val keyPassword: String)
fun env(name: String): String? = System.getenv(name)?.trim()?.takeIf { it.isNotEmpty() }
val releaseKeyProblems = mutableListOf<String>()
val releaseKey: ReleaseKey? = run {
    val path = env("LIMON_ANDROID_KEYSTORE")
    val b64 = env("LIMON_ANDROID_KEYSTORE_BASE64")
    val file: File? = when {
        path != null -> file(path).also { if (!it.isFile) releaseKeyProblems += "LIMON_ANDROID_KEYSTORE 指向的文件不存在" }
        b64 != null -> layout.buildDirectory.file("tmp/signing/release.keystore").get().asFile.also { f ->
            f.parentFile.mkdirs()
            runCatching { f.writeBytes(Base64.getMimeDecoder().decode(b64)) }
                .onFailure { releaseKeyProblems += "LIMON_ANDROID_KEYSTORE_BASE64 不是有效的 base64" }
        }
        else -> null.also { releaseKeyProblems += "没有 LIMON_ANDROID_KEYSTORE 或 LIMON_ANDROID_KEYSTORE_BASE64" }
    }
    val storePw = env("LIMON_ANDROID_KEYSTORE_PASSWORD") ?: "".also { releaseKeyProblems += "没有 LIMON_ANDROID_KEYSTORE_PASSWORD" }
    val alias = env("LIMON_ANDROID_KEY_ALIAS") ?: "".also { releaseKeyProblems += "没有 LIMON_ANDROID_KEY_ALIAS" }
    val keyPw = env("LIMON_ANDROID_KEY_PASSWORD") ?: "".also { releaseKeyProblems += "没有 LIMON_ANDROID_KEY_PASSWORD" }
    if (file == null || releaseKeyProblems.isNotEmpty()) null else ReleaseKey(file, storePw, alias, keyPw)
}

val checkReleaseSigning by tasks.registering {
    description = "发布构建前检查正式签名的环境变量"
    group = "limon"
    doLast {
        if (releaseKey == null) {
            throw GradleException("发布包必须用正式签名，不会退回调试签名：" + releaseKeyProblems.joinToString("；"))
        }
    }
}

android {
    namespace = "cn.lemonit.limon"
    // flutter_local_notifications、androidx.core 1.19 要求至少用 API 37 编译（只影响编译，targetSdk 不变）
    compileSdk = maxOf(flutter.compileSdkVersion, 37)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // flutter_local_notifications 要 Java 8+ API 脱糖
        isCoreLibraryDesugaringEnabled = true
    }

    signingConfigs {
        if (releaseKey != null) {
            create("release") {
                storeFile = releaseKey.file
                storePassword = releaseKey.storePassword
                keyAlias = releaseKey.alias
                keyPassword = releaseKey.keyPassword
                enableV1Signing = true
                enableV2Signing = true
                enableV3Signing = true
            }
        }
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "cn.lemonit.limon"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // 版本号由 flutter build 的 --build-name / --build-number 注入（scripts/build-control-flutter.sh；
        // versionCode 在 CI 里是 GitHub Actions 的运行序号，比旧的原生客户端大，可以直接覆盖安装）。
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // 只有正式签名；没有时 checkReleaseSigning 让构建失败
            signingConfig = signingConfigs.findByName("release")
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

afterEvaluate {
    tasks.findByName("preReleaseBuild")?.dependsOn(checkReleaseSigning)
}

dependencies {
    // 检查更新：把下载的 APK 经 FileProvider 交给系统安装器（MainActivity 的 limon/update 通道）
    implementation("androidx.core:core:1.13.1")
    // 系统通知（flutter_local_notifications）要的 Java API 脱糖
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}
