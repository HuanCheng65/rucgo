// 只在 CI 用：放进 ~/.gradle/init.d/。
// 托管机共用出口 IP，Maven Central 常回 429。这里把 Maven Central 换成 Google 的官方镜像，
// 并让 io.flutter（引擎产物，只在 Flutter 自己的仓库里）不再先去 Google/Maven Central 问一遍。
val central = "https://repo.maven.apache.org/maven2"
val mirror = "https://maven-central.storage-download.googleapis.com/maven2/"

fun RepositoryHandler.tune() {
    withType(MavenArtifactRepository::class.java).configureEach {
        val repo = this
        val u = repo.url.toString().trimEnd('/')
        if (u == central) repo.setUrl(mirror)
        if (u == central || u.startsWith("https://dl.google.com/dl/android/maven2")) {
            repo.content { excludeGroup("io.flutter") }
        }
    }
}

beforeSettings {
    pluginManagement.repositories.tune()
    dependencyResolutionManagement.repositories.tune()
}

allprojects {
    buildscript.repositories.tune()
    repositories.tune()
}
