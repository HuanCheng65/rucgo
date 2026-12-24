package me.starrydream.remi_python

import android.app.Service
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.ParcelFileDescriptor
import android.os.Process
import io.flutter.plugin.common.MethodCall
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/** cxx/ 里的两侧：App 用 [serve]，隔离进程用 [python]。 */
internal object Native {
    init {
        System.loadLibrary("sandbox")
    }

    external fun serve(at: Array<String>, folders: Array<String>, writable: BooleanArray): Int

    external fun python(
        channel: Int, input: Int, output: Int, errors: Int, cwd: String, arguments: Array<String>, environment: Array<String>,
    ): Int
}

/** 运行一次 `python <arguments>`：一个新的隔离进程，结束或到时间就没有了。 */
internal class PythonRun(private val context: Context, private val call: MethodCall) {
    val id: String = call.argument("id")!!
    private val ending = AtomicReference<String>()

    /** 有了答复、被停下、进程没了，都算完。 */
    private val finished = CountDownLatch(1)

    fun stop(why: String) {
        ending.compareAndSet(null, why)
        finished.countDown()
    }

    /** `{code}`，没有正常结束时是 `{ended: 原因}`。 */
    fun start(): Map<String, Any?> =
        // 安卓 10 起一个服务可以同时开几个隔离进程，以前的只能一个接一个。
        if (Build.VERSION.SDK_INT >= 29) run() else oneAtATime.withLock { run() }

    private fun run(): Map<String, Any?> {
        if (ending.get() != null) return mapOf("ended" to ending.get())
        val mounts = call.argument<List<Map<String, Any>>>("mounts")!!
        val channel = Native.serve(
            mounts.map { it["at"] as String }.toTypedArray(),
            mounts.map { it["folder"] as String }.toTypedArray(),
            mounts.map { it["writable"] as Boolean }.toBooleanArray(),
        )
        check(channel >= 0) { "通道没有建好：${-channel}" }
        var code: Int? = null
        val gone = CountDownLatch(1)
        val connection = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName, binder: IBinder) {
                binder.linkToDeath({ crashed() }, 0)
                val reply = Messenger(Handler(Looper.getMainLooper()) {
                    code = it.arg1
                    finished.countDown()
                    true
                })
                val handles = mapOf(
                    "channel" to ParcelFileDescriptor.adoptFd(channel),
                    "input" to ParcelFileDescriptor.open(
                        File(call.argument<String>("input") ?: "/dev/null"), ParcelFileDescriptor.MODE_READ_ONLY),
                    "output" to create(call.argument<String>("output")!!),
                    "errors" to create(call.argument<String>("errors")!!),
                )
                Messenger(binder).send(Message.obtain().apply {
                    replyTo = reply
                    data = Bundle().apply {
                        handles.forEach { (name, handle) -> putParcelable(name, handle) }
                        putString("cwd", call.argument<String>("cwd"))
                        putStringArray("arguments", call.argument<List<String>>("arguments")!!.toTypedArray())
                        putStringArray("environment", call.argument<Map<String, String>>("environment")!!
                            .map { (key, value) -> "$key=$value" }.toTypedArray())
                    }
                })
                handles.values.forEach { it.close() }
            }

            override fun onServiceDisconnected(name: ComponentName) = crashed()

            private fun crashed() {
                gone.countDown()
                stop(CRASHED)
            }
        }
        val service = Intent(context, PythonService::class.java)
        val bound = if (Build.VERSION.SDK_INT >= 29) {
            context.bindIsolatedService(service, Context.BIND_AUTO_CREATE, id, context.mainExecutor, connection)
        } else {
            context.bindService(service, connection, Context.BIND_AUTO_CREATE)
        }
        check(bound) { "服务没有绑上" }
        if (!finished.await(call.argument<Int>("seconds")!!.toLong(), TimeUnit.SECONDS)) stop(TIMEOUT)
        // 解绑之后进程自己退出，死循环也一样。等它走了再给结果，文件不会再变。
        context.unbindService(connection)
        gone.await(5, TimeUnit.SECONDS)
        return code?.let { mapOf("code" to it) } ?: mapOf("ended" to ending.get())
    }

    private fun create(path: String) = ParcelFileDescriptor.open(
        File(path),
        ParcelFileDescriptor.MODE_CREATE or ParcelFileDescriptor.MODE_TRUNCATE or ParcelFileDescriptor.MODE_WRITE_ONLY,
    )

    companion object {
        const val STOPPED = "stopped"
        const val TIMEOUT = "timeout"
        const val CRASHED = "crashed"
        private val oneAtATime = ReentrantLock()
    }
}

class PythonService : Service() {
    override fun onBind(intent: Intent): IBinder = Messenger(Handler(Looper.getMainLooper()) { message ->
        val reply = message.replyTo
        val request = message.data.apply { classLoader = ParcelFileDescriptor::class.java.classLoader }
        // Python 的递归上限按 8 MB 的主线程栈定，新线程默认只有 1 MB。
        Thread(null, {
            @Suppress("DEPRECATION")
            fun handle(name: String) = request.getParcelable<ParcelFileDescriptor>(name)!!.detachFd()
            val code = Native.python(
                handle("channel"), handle("input"), handle("output"), handle("errors"),
                request.getString("cwd")!!, request.getStringArray("arguments")!!, request.getStringArray("environment")!!,
            )
            reply.send(Message.obtain().apply { arg1 = code })
        }, "python", 8L shl 20).start()
        true
    }).binder

    override fun onDestroy() = Process.killProcess(Process.myPid())
}
