plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "me.starrydream.rucgo"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "me.starrydream.rucgo"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // 版本规则见 docs/release.md：pubspec.yaml 只写语义化版本名，版本号由它算出，
        // 提交号在打包时注入（release 才有，见下面的 androidComponents）。
        versionCode = versionCodeOf(flutter.versionName)
        versionName = "${flutter.versionName}+dev"
    }

    // 原生库在安装包里压缩存放，安装时解压。默认不压缩（可直接映射、装得快），
    // 包要大几 MB，超过了往手机上直接发文件的 30 MB 上限。
    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

// release 包的版本名是「版本名+提交号」。提交号由打包脚本用 `-PgitSha=…` 传进来；
// 没传就在真正用到时失败，不发一个说不清来自哪次提交的包。debug 包不对外，保留 +dev。
androidComponents {
    onVariants(selector().withBuildType("release")) { variant ->
        val name = flutter.versionName
        val sha = providers.gradleProperty("gitSha")
            .orElse(provider { throw GradleException("release 包需要提交号：用 tool/build_release.sh 打包，或传 -PgitSha=<提交号>") })
        variant.outputs.forEach { output -> output.versionName.set(sha.map { "$name+$it" }) }
    }
}

/**
 * 由语义化版本名算出版本号：主 × 1000000 + 次 × 10000 + 修订 × 100 + 档位。
 * 档位：alpha.N 为 N（1–29），beta.N 为 29+N（30–69），rc.N 为 69+N（70–89），正式版 99。
 * 先后与语义化版本一致，预发布排在同版本正式版之前。格式不对、超出档位的直接失败。
 */
fun versionCodeOf(name: String): Int {
    val m = Regex("""^(\d+)\.(\d+)\.(\d+)(?:-(alpha|beta|rc)\.(\d+))?$""").matchEntire(name)
        ?: throw GradleException("版本名「$name」不是「主.次.修订」或「主.次.修订-alpha|beta|rc.N」")
    val (major, minor, patch) = m.destructured.toList().take(3).map { it.toInt() }
    if (minor > 99 || patch > 99) throw GradleException("版本名「$name」的次版本、修订号超过 99，版本号放不下")
    val stage = m.groupValues[4]
    val n = m.groupValues[5].toIntOrNull()
    val slot = when (stage) {
        "" -> 99
        "alpha" -> n!!.takeIf { it in 1..29 }
        "beta" -> n!!.takeIf { it in 1..40 }?.plus(29)
        "rc" -> n!!.takeIf { it in 1..20 }?.plus(69)
        else -> null
    } ?: throw GradleException("版本名「$name」的预发布序号超出档位（alpha 1–29、beta 1–40、rc 1–20）")
    return major * 1_000_000 + minor * 10_000 + patch * 100 + slot
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
