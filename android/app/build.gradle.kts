import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
    id("rucgo.platform-view-frames")
}

/** 正式签名的配置，见下面 signingConfigs。 */
val releaseKey: File = File(System.getProperty("user.home"), ".android/rucgo-release.properties")

android {
    namespace = "me.starrydream.rucgo"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // flutter_local_notifications 的定时提醒用到 java.time，安卓 8 以下没有，
        // 要靠脱糖补上。
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
    }

    // 应用只有中英文，系统库自带的其余七十来种语言的文字不打进安装包。
    // 加语言时这里要一起加。
    androidResources {
        localeFilters += listOf("zh", "en")
    }

    // 打 release 包时不再把所有插件过一遍 lint。
    lint {
        checkReleaseBuilds = false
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

    // 正式签名。证书与密码不进仓库，放在本机 ~/.android/rucgo-release.properties：
    //   storeFile=rucgo-release.jks   （相对这个文件所在目录）
    //   storePassword=…
    //   keyAlias=rucgo
    //   keyPassword=…
    // 每个工作目录、构建服务器各放一份同样的，就都能打出同一签名的包。
    signingConfigs {
        create("release") {
            if (releaseKey.exists()) {
                val props = Properties().apply { releaseKey.inputStream().use { load(it) } }
                fun need(key: String) = props.getProperty(key)
                    ?: throw GradleException("${releaseKey.path} 里没有 $key")
                storeFile = File(releaseKey.parentFile, need("storeFile"))
                storePassword = need("storePassword")
                keyAlias = need("keyAlias")
                keyPassword = need("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
        }
    }
}

// 没有正式签名配置时，release 包在签名这一步失败并说清缺什么，不悄悄改用调试证书：
// 调试证书签的包与正式包不能互相覆盖安装，发出去就收不回来。
tasks.matching { it.name == "packageRelease" || it.name == "signReleaseBundle" }.configureEach {
    doFirst {
        if (!releaseKey.exists()) {
            throw GradleException("release 包需要正式签名：缺 ${releaseKey.path}，格式见 android/app/build.gradle.kts")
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

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
