package me.starrydream.python_probe

import android.app.Service
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Bundle
import android.os.Debug
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.Process
import android.os.SystemClock
import com.chaquo.python.Python
import com.chaquo.python.android.AndroidPlatform
import dalvik.system.BaseDexClassLoader
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.InetSocketAddress
import java.net.Socket
import kotlin.concurrent.thread

private fun Context.sample(name: String) = assets.open("python_probe/$name").use { it.readBytes() }

/** 绑上一个服务问一次，答完就让它的进程结束，下次又是从头开始。 */
class PythonProbePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var context: Context
    private lateinit var channel: MethodChannel

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "rucgo/python_probe").also { it.setMethodCallHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) = channel.setMethodCallHandler(null)

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) = when (call.method) {
        "native" -> ask(PythonService::class.java, result)
        "isolated" -> ask(IsolatedService::class.java, result)
        else -> result.notImplemented()
    }

    private fun ask(service: Class<out Service>, result: MethodChannel.Result) {
        val started = SystemClock.elapsedRealtime()
        var done = false
        lateinit var connection: ServiceConnection
        fun finish(answer: Map<String, Any?>) {
            if (done) return
            done = true
            context.unbindService(connection)
            result.success(answer)
        }
        connection = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName, binder: IBinder) {
                val reply = Messenger(Handler(Looper.getMainLooper()) { answer ->
                    val data = answer.data
                    finish(data.keySet().associateWith { data.getString(it) })
                    true
                })
                Messenger(binder).send(Message.obtain().apply {
                    replyTo = reply
                    data = Bundle().apply {
                        putLong("started", started)
                        putString("files", context.filesDir.path)
                    }
                })
            }

            override fun onServiceDisconnected(name: ComponentName) = finish(mapOf("error" to "进程退出了"))
        }
        if (!context.bindService(Intent(context, service), connection, Context.BIND_AUTO_CREATE)) {
            result.success(mapOf("error" to "服务没有绑上"))
        }
    }
}

abstract class ProbeService : Service() {
    abstract fun probe(request: Bundle): Map<String, String>

    override fun onBind(intent: Intent): IBinder = Messenger(Handler(Looper.getMainLooper()) { message ->
        val reply = message.replyTo
        val request = message.data
        thread {
            val answer = try {
                probe(request)
            } catch (e: Throwable) {
                mapOf("error" to e.toString())
            }
            reply.send(Message.obtain().apply {
                data = Bundle().apply { answer.forEach { (key, value) -> putString(key, value) } }
            })
        }
        true
    }).binder

    override fun onDestroy() = Process.killProcess(Process.myPid())
}

class PythonService : ProbeService() {
    override fun probe(request: Bundle): Map<String, String> {
        if (!Python.isStarted()) Python.start(AndroidPlatform(this))
        val python = Python.getInstance()
        python.builtins
        val started = SystemClock.elapsedRealtime()
        val module = python.getModule("rucgo_probe")
        val samples = listOf("report.docx", "lecture.pptx", "exams.xlsx").map { sample(it) }
        val text = module.callAttr("read", *samples.toTypedArray()).toString()
        val read = SystemClock.elapsedRealtime()
        module.callAttr("read", *samples.toTypedArray())
        val again = SystemClock.elapsedRealtime()
        return mapOf(
            "start" to "${started - request.getLong("started")}",
            "read" to "${read - started}",
            "again" to "${again - read}",
            "memory" to "${Debug.getPss() / 1024}",
            "text" to text,
        )
    }
}

class IsolatedService : ProbeService() {
    private fun attempt(action: () -> String) = try {
        action()
    } catch (e: Throwable) {
        "不能：${e.javaClass.simpleName}"
    }

    override fun probe(request: Bundle) = mapOf(
        "files" to attempt {
            val path = request.getString("files")!!
            File(path).list()?.let { "能，看到 ${it.size} 个" } ?: "不能"
        },
        "network" to attempt {
            Socket().use { it.connect(InetSocketAddress("223.5.5.5", 443), 5000) }
            "能"
        },
        "library" to attempt {
            System.loadLibrary("python3.13")
            "能"
        },
        "assets" to attempt { "能，${sample("report.docx").size} 字节" },
    ) + try {
        python(request.getLong("started"))
    } catch (e: Throwable) {
        mapOf("python" to "不能：${e.message}")
    }

    /** 在这里从头启动 Python，读写 Office，再装一个没有随 App 带的库。 */
    private fun python(asked: Long): Map<String, String> {
        val files = listOf("report.docx", "lecture.pptx", "exams.xlsx").associate { "/files/$it" to sample(it) } +
            ("/files/markdown.whl" to assets.open("python_sandbox/markdown.whl").use { it.readBytes() })
        val began = SystemClock.elapsedRealtime()
        Sandbox.start(this)
        val started = SystemClock.elapsedRealtime()
        val text = Sandbox.run(OFFICE, files)
        val read = SystemClock.elapsedRealtime()
        Sandbox.run(OFFICE, emptyMap())
        val again = SystemClock.elapsedRealtime()
        return mapOf(
            "python" to "能，$text",
            "wait" to "${began - asked}",
            "start" to "${started - began}",
            "read" to "${read - started}",
            "again" to "${again - read}",
            "install" to try { Sandbox.run(INSTALL, emptyMap()) } catch (e: Throwable) { "不能：${e.message}" },
            "download" to attempt {
                val library = assets.open("python_sandbox/library.bin").use { it.readBytes() }
                Sandbox.load(library)?.let { "不能：${it.decodeToString()}" } ?: "能"
            },
            "memory" to "${Debug.getPss() / 1024}",
        )
    }

    private companion object {
        const val OFFICE = """
import docx, rucgo_probe
names = ('report.docx', 'lecture.pptx', 'exams.xlsx')
result = rucgo_probe.read(*[open('/files/' + name, 'rb').read() for name in names])
docx.Document('/files/report.docx').save('/work/副本.docx')
result += f"，另存 Word {len(open('/work/副本.docx', 'rb').read())} 字节"
"""
        const val INSTALL = """
import zipfile
zipfile.ZipFile('/files/markdown.whl').extractall('/packages')
import markdown
result = '能，' + markdown.markdown('# 期末')
"""
    }
}

/** 完全在内存里的 Python，见 cxx/sandbox.c。一个进程只启动一次。 */
private object Sandbox {
    fun start(context: Context) {
        System.loadLibrary("sandbox")
        fun asset(name: String) = context.assets.open("python_sandbox/$name").use { it.readBytes() }
        // 动态库可能在安装时解开的文件夹里，也可能还在安装包里，由系统说在哪。
        val here = (context.classLoader as BaseDexClassLoader).findLibrary("sandbox")!!
        start(asset("bootstrap.py") + 0, asset("bundle.bin"), here.substringBeforeLast('/'))
            ?.let { throw IllegalStateException(it.decodeToString()) }
    }

    fun run(code: String, files: Map<String, ByteArray>) =
        run(code.encodeToByteArray() + 0, files.keys.toTypedArray(), files.values.toTypedArray()).decodeToString()

    /** 从内存装载一个动态库，失败时返回原因。 */
    external fun load(library: ByteArray): ByteArray?

    private external fun start(bootstrap: ByteArray, bundle: ByteArray, native: String): ByteArray?

    private external fun run(code: ByteArray, names: Array<String>, contents: Array<ByteArray>): ByteArray
}
