package me.starrydream.rucgo_device

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.provider.Telephony
import androidx.work.Data
import androidx.work.ExistingWorkPolicy
import androidx.work.ListenableWorker
import androidx.work.OneTimeWorkRequest
import androidx.work.WorkManager
import java.util.concurrent.TimeUnit

// 新短信到了：含迷你应用关心的关键词，就排一次 WorkManager 后台任务（lib/background/worker.dart
// 的 miniapp-sms），由它起迷你应用、回看收件箱、更新通知。
//
// 不在这里把短信内容交过去：后台照常从收件箱读，和打开应用时回看是同一条路、同一个编号，
// 不会重复处理。短信要等默认短信应用写进收件箱，所以晚几秒再跑。
class SmsReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        if (!RucgoDevicePlugin.granted(context)) return
        val body = Telephony.Sms.Intents.getMessagesFromIntent(intent).joinToString("") { it.messageBody ?: "" }
        val keywords = keywords(context)
        if (keywords.none { body.contains(it) }) return

        // workmanager 插件的工作类，用名字找，免得编译时依赖它。
        @Suppress("UNCHECKED_CAST")
        val worker = Class.forName("dev.fluttercommunity.workmanager.BackgroundWorker") as Class<out ListenableWorker>
        val request = OneTimeWorkRequest.Builder(worker)
            .setInitialDelay(DELAY_SECONDS, TimeUnit.SECONDS)
            .setInputData(Data.Builder().putString(DART_TASK_KEY, TASK).build())
            .build()
        // 接连几条时排在上一次后面跑，免得前一次已经读过收件箱、漏掉后到的。
        WorkManager.getInstance(context).enqueueUniqueWork(TASK, ExistingWorkPolicy.APPEND_OR_REPLACE, request)
    }

    companion object {
        private const val TASK = "miniapp-sms"
        private const val DART_TASK_KEY = "dev.fluttercommunity.workmanager.DART_TASK"
        private const val DELAY_SECONDS = 5L
        private const val PREFS = "rucgo_device"
        // 每个应用一个键：sms_keywords:<应用编号>。早先所有应用共用的 sms_keywords 一并清掉。
        private const val PREFIX = "sms_keywords:"
        private const val LEGACY = "sms_keywords"

        fun setKeywords(context: Context, app: String, keywords: List<String>) {
            val words = keywords.filter { it.isNotBlank() }.toSet()
            val edit = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().remove(LEGACY)
            if (words.isEmpty()) edit.remove(PREFIX + app) else edit.putStringSet(PREFIX + app, words)
            edit.apply()
        }

        private fun keywords(context: Context): Set<String> =
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).all
                .filterKeys { it.startsWith(PREFIX) }
                .values.flatMap { (it as? Set<*>)?.filterIsInstance<String>() ?: emptyList() }
                .toSet()
    }
}
