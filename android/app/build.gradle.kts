import java.util.Properties
import java.util.Base64

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Flutter 把 --dart-define 以 Base64、逗号分隔的形式传给 Gradle。
val guGaFullEdition = (project.findProperty("dart-defines") as? String).orEmpty()
    .split(',').filter { it.isNotEmpty() }
    .mapNotNull { runCatching { String(Base64.getDecoder().decode(it), Charsets.UTF_8) }.getOrNull() }
    .any { it == "GUGA_EDITION=full" }

android {
    namespace = "app.guga.schedule"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "app.guga.schedule"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // 正式签名读取 android/key.properties（已被 git 忽略，密钥库放在仓库之外）。
    // 没有这个文件时退回调试签名，仅供本机调试，不能用于发布。
    val keyProperties = Properties().apply {
        val file = rootProject.file("key.properties")
        if (file.exists()) file.inputStream().use { load(it) }
    }
    val hasReleaseKey = keyProperties.getProperty("storeFile") != null

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                storeFile = file(keyProperties.getProperty("storeFile"))
                storePassword = keyProperties.getProperty("storePassword")
                keyAlias = keyProperties.getProperty("keyAlias")
                keyPassword = keyProperties.getProperty("keyPassword")
            }
        }
    }

    // 完整版才合并应用内更新所需的安装权限与 provider（src/full/AndroidManifest.xml），商店版不带。
    if (guGaFullEdition) {
        for (type in listOf("debug", "profile", "release")) {
            sourceSets.maybeCreate(type).manifest.srcFile("src/full/AndroidManifest.xml")
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseKey) {
                signingConfigs.getByName("release")
            } else {
                logger.warn("未找到 android/key.properties，release 包使用调试签名，不能用于发布。")
                signingConfigs.getByName("debug")
            }
        }
    }
}

flutter {
    source = "../.."
}

// 即使绕过双版脚本直接运行 flutter build，完整版 release 也不能缺公钥。
val validateAdapterReleaseKey = tasks.register("validateAdapterReleaseKey") {
    doLast {
        val defines = (project.findProperty("dart-defines") as? String).orEmpty()
            .split(',').filter { it.isNotEmpty() }.associate { item ->
                val decoded = String(Base64.getDecoder().decode(item), Charsets.UTF_8)
                val parts = decoded.split('=', limit = 2)
                if (parts.size != 2) throw GradleException("dart-defines 格式无效")
                parts[0] to parts[1]
            }
        if (defines["GUGA_EDITION"] == "full") {
            val key = try { Base64.getDecoder().decode(defines["GUGA_ADAPTER_PUBLIC_KEY"].orEmpty()) }
                catch (_: IllegalArgumentException) { byteArrayOf() }
            if (key.size != 32 || defines.getOrDefault("GUGA_ADAPTER_KEY_ID", "release-1").isBlank()) {
                throw GradleException("完整版 release 必须配置有效的 Ed25519 公钥和 keyId，请使用 --update-config 构建。")
            }
        }
    }
}
tasks.configureEach {
    if (name == "compileFlutterBuildRelease") dependsOn(validateAdapterReleaseKey)
}

dependencies {
    implementation("androidx.webkit:webkit:1.12.0")
    androidTestImplementation("androidx.test.ext:junit:1.3.0")
    androidTestImplementation("androidx.test:runner:1.7.0")
}
