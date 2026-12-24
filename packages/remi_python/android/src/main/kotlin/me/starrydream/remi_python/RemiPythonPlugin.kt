package me.starrydream.remi_python

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Process
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.zip.ZipInputStream
import kotlin.concurrent.thread

class RemiPythonPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var context: Context
    private lateinit var channel: MethodChannel
    private val running = ConcurrentHashMap<String, PythonRun>()

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "rucgo/python").also { it.setMethodCallHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        running.values.forEach { it.stop(PythonRun.STOPPED) }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "supported" -> result.success(Build.SUPPORTED_ABIS.first() == "arm64-v8a" && Process.is64Bit())
            "unpack" -> answer(result) { unpack(File(call.argument<String>("zip")!!), File(call.argument<String>("to")!!)) }
            "run" -> {
                val run = PythonRun(context, call)
                running[run.id] = run
                answer(result) {
                    try {
                        run.start()
                    } finally {
                        running.remove(run.id)
                    }
                }
            }
            "stop" -> {
                running[call.argument<String>("id")!!]?.stop(PythonRun.STOPPED)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun answer(result: MethodChannel.Result, work: () -> Any?) {
        thread(name = "remi-python") {
            val outcome = runCatching(work)
            Handler(Looper.getMainLooper()).post {
                outcome.fold({ result.success(it) }, { result.error("python", it.toString(), null) })
            }
        }
    }

    private fun unpack(zip: File, to: File): Any? {
        ZipInputStream(zip.inputStream().buffered()).use { entries ->
            generateSequence { entries.nextEntry }.filter { !it.isDirectory }.forEach { entry ->
                val file = File(to, entry.name)
                file.parentFile!!.mkdirs()
                file.outputStream().use { entries.copyTo(it) }
            }
        }
        return null
    }
}
