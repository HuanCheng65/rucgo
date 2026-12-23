plugins {
    `java-gradle-plugin`
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

tasks.withType<JavaCompile>().configureEach { options.encoding = "UTF-8" }

dependencies {
    // 运行时用 App 那边已经加载的那份，这里只为编译。版本与 settings.gradle.kts 里的一致。
    compileOnly("com.android.tools.build:gradle-api:9.1.0")
    compileOnly("org.ow2.asm:asm:9.9")
}

gradlePlugin {
    plugins.create("platformViewFrames") {
        id = "rucgo.platform-view-frames"
        implementationClass = "me.starrydream.build.PlatformViewFramesPlugin"
    }
}
