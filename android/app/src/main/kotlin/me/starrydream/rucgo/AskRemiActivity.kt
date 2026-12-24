package me.starrydream.rucgo

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import android.widget.Toast
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import java.io.File
import java.io.IOException
import kotlin.concurrent.thread
import org.json.JSONArray

/**
 * 别的应用的分享面板里的「问 Remi」：把分享来的文件复制到缓存，再打开 App，放进 Remi 的
 * 输入框，由用户写好问题再发。没有界面。
 *
 * 文件要在这里复制：读对方文件的权限随这个 Activity 结束而收回。放在
 * `cache/shared/<编号>/<第几个>/<文件名>`，交给 App 的只有编号（见 lib/state/shared.dart）。
 */
class AskRemiActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.trim().orEmpty()
        val uris = streams()
        thread(name = "ask-remi") {
            val root = File(cacheDir, "shared")
            // 以前没有发出去的不留。
            root.listFiles()?.forEach { if (System.currentTimeMillis() - it.lastModified() > KEEP_MS) it.deleteRecursively() }
            val id = System.currentTimeMillis().toString()
            var problem: Int? = if (uris.size > MAX_FILES) R.string.share_too_many else null
            var copied = 0
            for ((index, uri) in uris.take(MAX_FILES).withIndex()) {
                try {
                    copy(uri, File(root, "$id/$index"))
                    copied++
                } catch (_: TooLarge) {
                    problem = R.string.share_too_large
                } catch (_: IOException) {
                    problem = R.string.share_unreadable
                } catch (_: SecurityException) {
                    problem = R.string.share_unreadable
                }
            }
            runOnUiThread {
                problem?.let { Toast.makeText(this, it, Toast.LENGTH_LONG).show() }
                if (copied > 0 || text.isNotEmpty()) open(id, text)
                finish()
            }
        }
    }

    private fun open(id: String, text: String) {
        val to = JSONArray(listOf("ask", id, text.take(MAX_TEXT))).toString()
        startActivity(
            Intent(this, MainActivity::class.java)
                .setAction(HomeWidgetLaunchIntent.HOME_WIDGET_LAUNCH_ACTION)
                .setData(Uri.Builder().scheme("rucgo").authority("open").appendQueryParameter("to", to).build())
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        )
    }

    private fun copy(uri: Uri, folder: File) {
        folder.mkdirs()
        val target = File(folder, nameOf(uri))
        val input = contentResolver.openInputStream(uri) ?: throw IOException("打不开分享来的文件")
        try {
            input.use { from ->
                target.outputStream().use { to ->
                    val buffer = ByteArray(64 * 1024)
                    var total = 0L
                    while (true) {
                        val n = from.read(buffer)
                        if (n < 0) break
                        total += n
                        if (total > MAX_BYTES) throw TooLarge()
                        to.write(buffer, 0, n)
                    }
                }
            }
        } catch (e: Exception) {
            folder.deleteRecursively()
            throw e
        }
    }

    /** 对方给的文件名，只留最后一段；没有给时用「文件」。 */
    private fun nameOf(uri: Uri): String {
        val given = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst() && !it.isNull(0)) it.getString(0) else null
        }
        val name = given?.substringAfterLast('/')?.replace(Regex("[\\x00-\\x1f]"), "")?.trim('.', ' ').orEmpty()
        // 文件系统按字节限长。
        return name.ifEmpty { getString(R.string.share_unnamed) }.takeLast(60)
    }

    private fun streams(): List<Uri> = when (intent.action) {
        Intent.ACTION_SEND_MULTIPLE ->
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION") intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
            }.orEmpty()
        else ->
            listOfNotNull(
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION") intent.getParcelableExtra(Intent.EXTRA_STREAM)
                }
            )
    }
        // 只收别的应用经内容提供者给的；`file:` 地址可能指向本应用自己的私有文件。
        .filter { it.scheme == "content" && it.authority?.startsWith(packageName) != true }

    override fun finish() {
        super.finish()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            overrideActivityTransition(OVERRIDE_TRANSITION_CLOSE, 0, 0)
        } else {
            @Suppress("DEPRECATION") overridePendingTransition(0, 0)
        }
    }

    private class TooLarge : IOException()

    private companion object {
        // 与 lib/agent/attachments.dart 的 maxSentFiles、maxSentBytes 一致。
        const val MAX_FILES = 9
        const val MAX_BYTES = 50L * 1024 * 1024
        const val MAX_TEXT = 20000
        const val KEEP_MS = 24L * 60 * 60 * 1000
    }
}
