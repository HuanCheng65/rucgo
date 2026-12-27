package me.starrydream.rucgo_device

import android.app.usage.UsageStatsManager
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.PowerManager

// 系统此刻怎么看这个 App 的网络。后台醒来连不上时写进运行记录（lib/background/network.dart）。
//
// 系统挡住 App 时 activeNetwork 为空，和手机真的没网分不开，所以把静置、省电等几样一起记下。

object NetworkState {
    fun describe(context: Context): String {
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        val power = context.getSystemService(PowerManager::class.java)
        val found = connectivity.activeNetwork?.let { connectivity.getNetworkCapabilities(it) }
        val parts = mutableListOf(
            "network=" + when {
                found == null -> "none"
                found.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "vpn"
                found.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                found.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
                else -> "other"
            },
            "validated=${found?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) ?: false}",
            "idle=${power.isDeviceIdleMode}",
            "saver=${power.isPowerSaveMode}",
            "unrestricted=${power.isIgnoringBatteryOptimizations(context.packageName)}",
            "dataSaver=${connectivity.restrictBackgroundStatus}",
        )
        if (Build.VERSION.SDK_INT >= 28) {
            parts += "bucket=${context.getSystemService(UsageStatsManager::class.java).appStandbyBucket}"
        }
        if (Build.VERSION.SDK_INT >= 33) parts += "lightIdle=${power.isDeviceLightIdleMode}"
        return parts.joinToString(" ")
    }
}
