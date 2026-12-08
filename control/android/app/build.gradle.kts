import java.net.URI
import java.util.Base64
import java.util.Properties
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.kotlin.plugin.serialization")
}

val ndkVersionName = "28.2.13676358"
val minSdkLevel = 26

// 仓库布局：
//   limon/Cargo.toml                 cargo workspace 根
//   limon/crates/limon-client        control 端公共内核（uniffi 0.32），产出 liblimon_client.so
//   limon/control/android            本工程
//   limon/control/shared/renderer    对话渲染器（scripts/build-renderer.sh 生成 renderer.html）
// 默认编译三个 ABI 的内核并生成 Kotlin 绑定；-Plimon.skipRust=true 跳过（界面能编译、单元测试能跑，App 连不上服务器）。
val localProps = Properties().also { p ->
    rootProject.file("local.properties").takeIf { it.isFile }?.reader()?.use { r -> p.load(r) }
}
val sdkDir = localProps.getProperty("sdk.dir") ?: System.getenv("ANDROID_HOME") ?: System.getenv("ANDROID_SDK_ROOT")
val repoRoot: File = rootProject.projectDir.resolve("../..").normalize()
val skipRust = (findProperty("limon.skipRust") as String?)?.toBoolean() ?: false
val rustJniLibs = layout.buildDirectory.dir("generated/rust-jniLibs")
// uniffi 生成的 Kotlin 绑定：每次随 .so 重新生成，放在构建目录（不进 git，保证与 .so 一致）
val uniffiKotlinDir = layout.buildDirectory.dir("generated/source/uniffi/kotlin")

// ABI → Rust target → NDK clang（与 cargo-ndk 做的事一样：给每个 target 指定 NDK 的 clang 作链接器与 C 编译器，
// ring 的 C / 汇编代码也用它编译）。直接用 NDK 工具链，CI 不必另装 cargo-ndk。
data class RustAbi(val abi: String, val target: String, val clang: String)
val rustAbis = listOf(
    RustAbi("arm64-v8a", "aarch64-linux-android", "aarch64-linux-android$minSdkLevel-clang"),
    RustAbi("armeabi-v7a", "armv7-linux-androideabi", "armv7a-linux-androideabi$minSdkLevel-clang"),
    RustAbi("x86_64", "x86_64-linux-android", "x86_64-linux-android$minSdkLevel-clang"),
)

val hostOs: org.gradle.internal.os.OperatingSystem = org.gradle.internal.os.OperatingSystem.current()
val ndkDir: File by lazy { file("$sdkDir/ndk/$ndkVersionName") }
val ndkBin: File by lazy {
    val hostTag = when {
        hostOs.isMacOsX -> "darwin-x86_64"
        hostOs.isLinux -> "linux-x86_64"
        else -> "windows-x86_64"
    }
    ndkDir.resolve("toolchains/llvm/prebuilt/$hostTag/bin")
}
// Android Studio 启动的 Gradle 守护进程 PATH 里常常没有 ~/.cargo/bin
val cargo: String = System.getenv("CARGO")
    ?: file("${System.getProperty("user.home")}/.cargo/bin/cargo").takeIf { it.isFile }?.path
    ?: "cargo"
val exeSuffix = if (hostOs.isWindows) ".exe" else ""
val clangSuffix = if (hostOs.isWindows) ".cmd" else ""

fun Exec.checkRustEnv() {
    doFirst {
        require(repoRoot.resolve("Cargo.toml").isFile) { "找不到内核工程 $repoRoot/Cargo.toml（或用 -Plimon.skipRust=true 跳过）" }
        requireNotNull(sdkDir) { "local.properties 里没有 sdk.dir，也没有 ANDROID_HOME" }
        require(ndkBin.isDirectory) { "找不到 NDK $ndkVersionName：$ndkBin（sdkmanager --install \"ndk;$ndkVersionName\"）" }
    }
}

val buildRustTasks = rustAbis.map { a ->
    val envKey = a.target.uppercase().replace('-', '_')
    val ccKey = a.target.replace('-', '_')
    tasks.register<Exec>("buildRustCore_${a.abi.replace('-', '_')}") {
        description = "cargo build -p limon-client --release --target ${a.target} --lib"
        group = "limon"
        onlyIf { !skipRust }
        // cargo 自己做增量，每次都交给它判断
        outputs.upToDateWhen { false }
        workingDir = repoRoot
        checkRustEnv()
        commandLine(cargo, "build", "-p", "limon-client", "--release", "--target", a.target, "--lib")
        val clang = ndkBin.resolve(a.clang + clangSuffix).path
        environment("CARGO_TARGET_${envKey}_LINKER", clang)
        environment("CC_$ccKey", clang)
        environment("CXX_$ccKey", ndkBin.resolve(a.clang + "++" + clangSuffix).path)
        environment("AR_$ccKey", ndkBin.resolve("llvm-ar$exeSuffix").path)
        environment("ANDROID_NDK_HOME", ndkDir.path)
        environment("ANDROID_NDK_ROOT", ndkDir.path)
        // 版本号编进内核（limon_proto::version，事件流与请求头里用）
        System.getenv("LIMON_VERSION")?.takeIf { it.isNotBlank() }?.let { environment("LIMON_VERSION", it) }
    }
}

val copyRustCore by tasks.registering(Copy::class) {
    description = "把各 ABI 的 liblimon_client.so 复制到生成的 jniLibs"
    group = "limon"
    onlyIf { !skipRust }
    dependsOn(buildRustTasks)
    rustAbis.forEach { a ->
        from(repoRoot.resolve("target/${a.target}/release/liblimon_client.so")) { into(a.abi) }
    }
    into(rustJniLibs)
}

// 绑定生成器是 limon-client 自带的 bin（需要 --features bindgen），在主机上编译
val buildUniffiBindgen by tasks.registering(Exec::class) {
    description = "cargo build -p limon-client --features bindgen --bin uniffi-bindgen"
    group = "limon"
    onlyIf { !skipRust }
    outputs.upToDateWhen { false }
    workingDir = repoRoot
    checkRustEnv()
    commandLine(cargo, "build", "-p", "limon-client", "--features", "bindgen", "--bin", "uniffi-bindgen")
}

// 主机上编一份不剥符号的动态库，供绑定生成器读 uniffi 元数据
// （发布配置 strip = true，安卓 .so 里读不到元数据）；JVM 单元测试也用它冒烟测试真内核
val hostLibName = when {
    hostOs.isMacOsX -> "liblimon_client.dylib"
    hostOs.isWindows -> "limon_client.dll"
    else -> "liblimon_client.so"
}
val buildHostCoreLib by tasks.registering(Exec::class) {
    description = "cargo build -p limon-client --lib（主机，供 uniffi 读元数据）"
    group = "limon"
    onlyIf { !skipRust }
    outputs.upToDateWhen { false }
    workingDir = repoRoot
    checkRustEnv()
    commandLine(cargo, "build", "-p", "limon-client", "--lib")
}

// library 模式：从主机动态库读 uniffi 元数据生成 Kotlin（包名 cn.lemonit.limon.core 见 crates/limon-client/uniffi.toml）
val generateUniffiKotlin by tasks.registering(Exec::class) {
    description = "生成 uniffi Kotlin 绑定到 build/generated/source/uniffi/kotlin"
    group = "limon"
    onlyIf { !skipRust }
    dependsOn(buildUniffiBindgen, buildHostCoreLib)
    val lib = repoRoot.resolve("target/debug/$hostLibName")
    outputs.dir(uniffiKotlinDir)
    outputs.upToDateWhen { false }
    workingDir = repoRoot
    doFirst { uniffiKotlinDir.get().asFile.deleteRecursively() }
    doLast {
        val kt = uniffiKotlinDir.get().asFile.resolve("cn/lemonit/limon/core/limon_client.kt")
        require(kt.isFile) { "uniffi-bindgen 没有生成 limon_client.kt：检查 $lib 是否带 uniffi 元数据" }
    }
    commandLine(
        repoRoot.resolve("target/debug/uniffi-bindgen$exeSuffix").path,
        "generate", "--library", lib.path,
        "--crate", "limon_client",
        "--language", "kotlin", "--out-dir", uniffiKotlinDir.get().asFile.path, "--no-format",
    )
}

// 渲染器：scripts/build-android.sh 会把 control/shared/renderer/dist/renderer.html 复制进 assets；
// 直接用 Gradle 构建时，assets 里没有就从 dist 复制一份（dist 也没有时调试包照常出、发布包失败）
val rendererAsset = file("src/main/assets/renderer.html")
val rendererDist = repoRoot.resolve("control/shared/renderer/dist/renderer.html")
val syncRenderer by tasks.registering {
    description = "确保 assets/renderer.html 存在"
    group = "limon"
    doLast {
        if (rendererDist.isFile && (!rendererAsset.isFile || rendererDist.lastModified() > rendererAsset.lastModified())) {
            rendererAsset.parentFile.mkdirs()
            rendererDist.copyTo(rendererAsset, overwrite = true)
        }
        if (!rendererAsset.isFile) logger.warn("没有 assets/renderer.html：先运行 scripts/build-renderer.sh（会话页将显示空白）")
    }
}

// 内置浏览器的页面注入脚本（docs/browser.md 5）：原样从 control/shared/browser/agent.js 复制到生成的 assets/browser/agent.js
val browserAssets = layout.buildDirectory.dir("generated/browser-assets")
val syncBrowserAgent by tasks.registering(Copy::class) {
    description = "复制 control/shared/browser/agent.js 到 assets/browser/"
    group = "limon"
    from(repoRoot.resolve("control/shared/browser/agent.js"))
    into(browserAssets.map { it.dir("browser") })
    doFirst { require(repoRoot.resolve("control/shared/browser/agent.js").isFile) { "找不到 control/shared/browser/agent.js" } }
}

// ---------------- 签名 ----------------
// 发布包必须用正式签名（永不更换），从环境变量读：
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
    compileSdk = 36
    ndkVersion = ndkVersionName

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
        applicationId = "cn.lemonit.limon"
        minSdk = minSdkLevel
        targetSdk = 36
        versionCode = env("LIMON_VERSION_CODE")?.toIntOrNull() ?: 1
        versionName = env("LIMON_VERSION")?.removePrefix("v") ?: "0.1.0"
        ndk { abiFilters += rustAbis.map { it.abi } }
        buildConfigField("boolean", "HAS_CORE", (!skipRust).toString())
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            // 只有正式签名；没有时 checkReleaseSigning 让构建失败
            signingConfig = signingConfigs.findByName("release")
        }
        debug {
            applicationIdSuffix = ".debug"
            versionNameSuffix = "-debug"
        }
    }

    sourceSets["main"].java.srcDir(if (skipRust) "src/nocore/java" else "src/core/java")
    sourceSets["main"].assets.srcDir(browserAssets)
    if (!skipRust) {
        sourceSets["main"].jniLibs.srcDir(rustJniLibs)
        sourceSets["main"].java.srcDir(generateUniffiKotlin.map { uniffiKotlinDir.get() })
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    packaging {
        resources.excludes += setOf(
            "/META-INF/{AL2.0,LGPL2.1}",
            "/META-INF/versions/9/OSGI-INF/MANIFEST.MF",
            "/META-INF/versions/9/module-info.class",
        )
    }

    testOptions {
        unitTests.isReturnDefaultValues = true
        unitTests.isIncludeAndroidResources = true
        unitTests.all { test ->
            test.maxHeapSize = "2g"
            // 截图测试的 PNG 输出到 app/build/outputs/roborazzi/
            test.systemProperty("roborazzi.test.record", "true")
            // 真内核冒烟测试：主机 JVM 上用 JNA 加载主机版 limon_client 动态库
            test.systemProperty("limon.hostLibDir", repoRoot.resolve("target/debug").path)
            test.systemProperty("limon.skipRust", skipRust.toString())
            System.getenv("HTTPS_PROXY")?.let { URI(it) }?.takeIf { it.host != null && it.port > 0 }?.let { u ->
                test.systemProperty("https.proxyHost", u.host)
                test.systemProperty("https.proxyPort", u.port.toString())
            }
        }
    }

    lint {
        abortOnError = false
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
        freeCompilerArgs.add("-opt-in=kotlin.ExperimentalUnsignedTypes")
    }
}

tasks.named("preBuild") {
    dependsOn(syncRenderer, syncBrowserAgent)
    if (!skipRust) dependsOn(copyRustCore, generateUniffiKotlin)
}

afterEvaluate {
    tasks.named("preReleaseBuild") {
        dependsOn(checkReleaseSigning)
        doFirst {
            require(rendererAsset.isFile) { "发布包缺 assets/renderer.html：先运行 scripts/build-renderer.sh" }
            require(!skipRust) { "发布包必须带内核，不能用 -Plimon.skipRust=true" }
        }
    }
}

tasks.withType<Test>().configureEach {
    if (!skipRust) dependsOn(buildHostCoreLib)
    testLogging {
        events("failed")
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
        showCauses = true
        showStackTraces = true
    }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2025.04.01")
    implementation(composeBom)
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.foundation:foundation")
    // 只用 material3 的下拉刷新与少量底层件，外观全部自绘
    implementation("androidx.compose.material3:material3")
    debugImplementation("androidx.compose.ui:ui-tooling")

    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.appcompat:appcompat:1.7.1")
    implementation("androidx.activity:activity-compose:1.10.1")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    implementation("androidx.lifecycle:lifecycle-process:2.8.7")
    implementation("androidx.biometric:biometric:1.1.0")
    implementation("androidx.datastore:datastore-preferences:1.1.7")
    implementation("androidx.webkit:webkit:1.13.0")

    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.8.1")

    // uniffi 生成的 Kotlin 绑定通过 JNA 调用 liblimon_client.so
    implementation("net.java.dev.jna:jna:5.19.1@aar")

    // 扫码填服务器地址、两步验证二维码：CameraX 取景 + ZXing core（纯 Java，不依赖 Google Play 服务）
    implementation("com.google.zxing:core:3.5.3")
    val cameraX = "1.4.2"
    implementation("androidx.camera:camera-camera2:$cameraX")
    implementation("androidx.camera:camera-lifecycle:$cameraX")
    implementation("androidx.camera:camera-view:$cameraX")

    testImplementation("junit:junit:4.13.2")
    // 主机 JVM 上跑真内核冒烟测试要用带桌面本地库的 JNA（安卓用的 @aar 只有安卓 .so）
    testImplementation("net.java.dev.jna:jna:5.19.1")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.10.2")

    // 界面截图：JVM 上用 Robolectric 渲染 Compose，Roborazzi 存 PNG
    testImplementation(composeBom)
    testImplementation("androidx.compose.ui:ui-test-junit4")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
    testImplementation("org.robolectric:robolectric:4.14.1")
    // 截图用 NATIVE 图形模式，显式钉住与 4.14.1 对应的原生运行库，缓存后可离线跑
    testImplementation("org.robolectric:nativeruntime-dist-compat:1.0.16")
    testImplementation("io.github.takahirom.roborazzi:roborazzi:1.43.0")
    testImplementation("io.github.takahirom.roborazzi:roborazzi-compose:1.43.0")
    testImplementation("io.github.takahirom.roborazzi:roborazzi-junit-rule:1.43.0")
}
