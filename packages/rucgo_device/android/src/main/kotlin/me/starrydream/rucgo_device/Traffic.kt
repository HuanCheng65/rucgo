package me.starrydream.rucgo_device

import android.app.usage.NetworkStats
import android.app.usage.NetworkStatsManager
import android.content.Context
import android.net.ConnectivityManager
import android.os.Build
import android.os.Process

/** 系统记下的本应用流量，见 lib/net/traffic.dart。查自己的不用授权（安卓 7 起）。会查一阵，不能在主线程调。 */
object Traffic {
    @Suppress("DEPRECATION")
    fun query(context: Context, since: Long): List<Map<String, Any?>> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return emptyList()
        val stats = context.getSystemService(NetworkStatsManager::class.java)
        val uid = Process.myUid()
        val now = System.currentTimeMillis()
        val rows = mutableListOf<Map<String, Any?>>()

        fun read(found: NetworkStats, wifi: Boolean, foreground: Boolean?) = found.use {
            val bucket = NetworkStats.Bucket()
            while (it.hasNextBucket()) {
                it.getNextBucket(bucket)
                if (bucket.rxBytes + bucket.txBytes == 0L) continue
                rows.add(
                    mapOf(
                        "from" to bucket.startTimeStamp,
                        "to" to bucket.endTimeStamp,
                        "sent" to bucket.txBytes,
                        "received" to bucket.rxBytes,
                        "wifi" to wifi,
                        "foreground" to foreground,
                    )
                )
            }
        }

        for (type in listOf(ConnectivityManager.TYPE_MOBILE, ConnectivityManager.TYPE_WIFI)) {
            val wifi = type == ConnectivityManager.TYPE_WIFI
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                for (state in listOf(NetworkStats.Bucket.STATE_DEFAULT, NetworkStats.Bucket.STATE_FOREGROUND)) {
                    read(
                        stats.queryDetailsForUidTagState(type, null, since, now, uid, NetworkStats.Bucket.TAG_NONE, state),
                        wifi, state == NetworkStats.Bucket.STATE_FOREGROUND,
                    )
                }
            } else {
                read(stats.queryDetailsForUid(type, null, since, now, uid), wifi, null)
            }
        }
        return rows
    }
}
