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
import android.os.ParcelFileDescriptor
import android.os.Process
import android.os.SystemClock
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.zip.ZipInputStream
import kotlin.concurrent.thread

/** cxx/ 里的两侧：App 用 [serve]，隔离进程用 [python]。 */
internal object Native {
    init {
        System.loadLibrary("sandbox")
    }

    external fun serve(at: Array<String>, folders: Array<String>, writable: BooleanArray): Int

    external fun python(channel: Int, output: Int, arguments: Array<String>): Int
}

/** 隔离进程里的 python 命令：一次一个进程，文件和联网都由 App 代办。 */
internal class Sandbox(private val context: Context) {
    private val home = File(context.filesDir, "python_probe")

    class Ran(val code: Int, val output: String, val milliseconds: Long, val memory: Int)

    /** 解开 Python。以后这一份从网上下载，现在从安装包里拿。 */
    private fun install() {
        home.deleteRecursively()
        for (name in listOf("python", "work", "files", "tmp")) File(home, name).mkdirs()
        ZipInputStream(context.assets.open("python_sandbox/python.zip").buffered()).use { zip ->
            generateSequence { zip.nextEntry }.filter { !it.isDirectory }.forEach { entry ->
                val file = File(home, "python/${entry.name}")
                file.parentFile!!.mkdirs()
                file.outputStream().use { zip.copyTo(it) }
            }
        }
        for (name in listOf("report.docx", "lecture.pptx", "exams.xlsx")) {
            File(home, "files/$name").writeBytes(context.assets.open("python_probe/$name").use { it.readBytes() })
        }
    }

    /** 运行一次 `python <arguments>`，进程结束后返回。 */
    private fun python(vararg arguments: String): Ran {
        val began = SystemClock.elapsedRealtime()
        val mounts = listOf(
            // 装库只能写这几处，标准库改不了。
            Triple("/python/lib/python3.13/site-packages", "python/lib/python3.13/site-packages", true),
            Triple("/python/lib", "python/lib", false),
            Triple("/python", "python", true),
            Triple("/work", "work", true),
            Triple("/files", "files", false),
            Triple("/tmp", "tmp", true),
        )
        val channel = Native.serve(
            mounts.map { it.first }.toTypedArray(),
            mounts.map { File(home, it.second).path }.toTypedArray(),
            mounts.map { it.third }.toBooleanArray(),
        )
        check(channel >= 0) { "通道没有建好：${-channel}" }
        val output = File(home, "output.txt")
        val answered = CountDownLatch(1)
        val ended = CountDownLatch(1)
        var answer: Bundle? = null
        val connection = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName, binder: IBinder) {
                binder.linkToDeath({ ended.countDown() }, 0)
                val reply = Messenger(Handler(Looper.getMainLooper()) {
                    answer = it.data
                    answered.countDown()
                    true
                })
                val handles = listOf(
                    ParcelFileDescriptor.adoptFd(channel),
                    ParcelFileDescriptor.open(output, ParcelFileDescriptor.MODE_CREATE or
                        ParcelFileDescriptor.MODE_TRUNCATE or ParcelFileDescriptor.MODE_WRITE_ONLY),
                )
                Messenger(binder).send(Message.obtain().apply {
                    replyTo = reply
                    data = Bundle().apply {
                        putParcelable("channel", handles[0])
                        putParcelable("output", handles[1])
                        putStringArray("arguments", arrayOf(*arguments))
                    }
                })
                handles.forEach { it.close() }
            }

            override fun onServiceDisconnected(name: ComponentName) {
                answered.countDown()
                ended.countDown()
            }
        }
        check(context.bindService(Intent(context, SandboxService::class.java), connection, Context.BIND_AUTO_CREATE)) { "服务没有绑上" }
        val inTime = answered.await(150, TimeUnit.SECONDS)
        val took = SystemClock.elapsedRealtime() - began
        context.unbindService(connection)
        ended.await(5, TimeUnit.SECONDS)
        return Ran(
            answer?.getInt("code") ?: if (inTime) -1 else -2,
            output.readText().trim(),
            took,
            answer?.getInt("memory") ?: 0,
        )
    }

    private fun seconds(milliseconds: Long) = "%.1f 秒".format(milliseconds / 1000.0)

    fun probe(): Map<String, String> {
        val began = SystemClock.elapsedRealtime()
        install()
        val installed = SystemClock.elapsedRealtime() - began
        val steps = listOf(
            "什么也不做" to arrayOf("-c", "print('能')"),
            "读写 Office" to arrayOf("-c", OFFICE),
            "再读写一次" to arrayOf("-c", OFFICE),
            "联网" to arrayOf("-c", NETWORK),
            "pip 装 markdown" to arrayOf("-m", "pip", "install", "-q", "markdown"),
            "pip 装 numpy（要装载编译好的库）" to arrayOf("-m", "pip", "install", "-q", "--pre", "numpy"),
            "用装好的库" to arrayOf("-c", INSTALLED),
        )
        return linkedMapOf("解压 Python" to seconds(installed)) + steps.associate { (name, arguments) ->
            val ran = python(*arguments)
            val code = when (ran.code) {
                0 -> ""
                -1 -> "进程中途退出，"
                -2 -> "超时，"
                else -> "退出码 ${ran.code}，"
            }
            name to "$code${seconds(ran.milliseconds)}，${ran.memory} MB。${ran.output.takeLast(600)}"
        }
    }

    private companion object {
        const val OFFICE = """
import docx, lxml.etree, openpyxl, pptx
from PIL import Image
document = docx.Document('/files/report.docx')
document.save('副本.docx')
book = openpyxl.load_workbook('/files/exams.xlsx')
book.active['F1'] = '=SUM(D2:D3)'
book.save('副本.xlsx')
open('a.xml', 'w').write('<a>期末</a>')
Image.new('RGB', (20, 20), 'red').save('图.png')
print(len(document.paragraphs), '段，', len(pptx.Presentation('/files/lecture.pptx').slides), '页，',
      book.active.max_row, '行，', lxml.etree.parse('a.xml').getroot().text)
"""
        const val NETWORK = """
import urllib.request
print(urllib.request.urlopen('https://pypi.org/simple/six/', timeout=20).status)
"""
        const val INSTALLED = """
import markdown, numpy
print(markdown.markdown('# 期末'), numpy.linalg.inv(numpy.array([[2.0, 0], [0, 4]])).tolist())
"""
    }
}

class SandboxService : Service() {
    override fun onBind(intent: Intent): IBinder = Messenger(Handler(Looper.getMainLooper()) { message ->
        val reply = message.replyTo
        val request = message.data.apply { classLoader = ParcelFileDescriptor::class.java.classLoader }
        thread {
            @Suppress("DEPRECATION")
            fun handle(name: String) = request.getParcelable<ParcelFileDescriptor>(name)!!.detachFd()
            val code = Native.python(handle("channel"), handle("output"), request.getStringArray("arguments")!!)
            reply.send(Message.obtain().apply {
                data = Bundle().apply {
                    putInt("code", code)
                    putInt("memory", (Debug.getPss() / 1024).toInt())
                }
            })
        }
        true
    }).binder

    override fun onDestroy() = Process.killProcess(Process.myPid())
}
