package me.starrydream.rucgo

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

// 应用内更新要问系统的三件事，见 lib/update/installer.dart。把安装包交给系统安装器
// 由 open_filex 负责（它自带 FileProvider），这里只补它没有的。
object InstallChannel {
    fun register(activity: Activity, messenger: BinaryMessenger) {
        MethodChannel(messenger, "rucgo/install").setMethodCallHandler { call, result ->
            when (call.method) {
                // 本机支持的 ABI，优先的在前。挑哪个分包下载。
                "supportedAbis" -> result.success(Build.SUPPORTED_ABIS.toList())
                // 安卓 8 起「安装未知应用」按来源应用单独授权；之前是系统级的一个开关，
                // 由安装器自己提示，这里无从查起，按已允许处理。
                "canInstallPackages" -> result.success(
                    Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                        activity.packageManager.canRequestPackageInstalls()
                )
                // 直接打开本应用那一项的授权页，不让人在列表里找。
                "openInstallSettings" -> {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
                        result.error("unsupported", "安卓 8 以下没有按应用授权的安装设置", null)
                    } else {
                        try {
                            activity.startActivity(
                                Intent(
                                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:${activity.packageName}"),
                                )
                            )
                            result.success(null)
                        } catch (e: ActivityNotFoundException) {
                            result.error("unavailable", e.message, null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
}
