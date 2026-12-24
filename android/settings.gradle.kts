pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")
    includeBuild("build-logic")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.1.0" apply false
    id("org.jetbrains.kotlin.android") version "2.4.0" apply false
    // 桌面小组件用 Jetpack Glance 写，Glance 是 Compose，要 Compose 编译器插件；版本与 Kotlin 相同。
    id("org.jetbrains.kotlin.plugin.compose") version "2.4.0" apply false
    // 测速用，不进正式版，见 packages/python_probe。
    id("com.chaquo.python") version "17.2.0" apply false
}

include(":app")
