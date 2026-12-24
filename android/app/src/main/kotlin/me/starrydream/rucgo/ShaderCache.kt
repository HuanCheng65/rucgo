package me.starrydream.rucgo

import android.content.Context
import android.util.Log
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.concurrent.thread

/**
 * 让编译好的着色器在更新应用以后还能用。
 *
 * Flutter（Impeller 的 Vulkan 后端）把显卡驱动编译好的着色器存在 code_cache 里，安卓每次
 * 更新应用都清空这个目录。更新后第一次打开就要全部重新编译，画面停住几秒。这里在离开
 * App 时另存一份到不会被清的目录，下次启动、Flutter 引擎创建之前，缺了就放回去。
 *
 * 放回去的旧缓存不会画错：驱动按着色器内容查找，改过的着色器查不到，照常编译；换了显卡
 * 驱动或系统，引擎比对文件头里的驱动版本与设备编号，对不上就整份不用
 * （引擎源码 pipeline_cache_data_vk.cc）。引擎不查文件是否完整，由 [ShaderCacheFiles] 查。
 *
 * 用 OpenGL 的手机没有这个文件，什么也不做。
 */
object ShaderCache {
    private var restored = false
    private val lock = Any()

    /** 在 `super.onCreate` 之前调用：引擎一创建就会读缓存。一个进程只做一次。 */
    fun restore(context: Context) = synchronized(lock) {
        if (restored) return@synchronized
        restored = true
        attempt { files(context).restore() }
    }

    /** 界面退到后台时调用。没有变化时只比一下文件大小与时间。 */
    fun save(context: Context) {
        val files = files(context)
        thread(name = "shader-cache") { synchronized(lock) { attempt { files.save() } } }
    }

    private fun files(context: Context) =
        ShaderCacheFiles(context.codeCacheDir, File(context.noBackupFilesDir, "shader_cache"))

    /** 存不下、放不回时，结果只是重新编译一次，不影响使用。 */
    private fun attempt(work: () -> Unit) {
        try {
            work()
        } catch (e: IOException) {
            Log.w("ShaderCache", "着色器缓存没有存下或放回", e)
        }
    }
}

/** [ShaderCache] 的文件操作。[live] 是引擎读写的目录，[kept] 是另存的目录。 */
internal class ShaderCacheFiles(live: File, private val kept: File) {
    private val current = File(live, NAME)
    private val copy = File(kept, NAME)

    /** 放回去以后、用户正常离开 App 之前一直在。 */
    private val trial = File(kept, "trial")

    fun restore() {
        // 上次放回缓存以后没能正常离开：可能是驱动读了它以后崩溃。两份都丢掉，重新编译。
        if (trial.exists()) {
            current.delete()
            copy.delete()
            trial.delete()
            return
        }
        if (current.exists() || !copy.exists()) return
        if (!intact(copy)) {
            copy.delete()
            return
        }
        trial.createNewFile()
        replace(copy, current)
    }

    fun save() {
        trial.delete()
        if (!current.exists()) return
        if (current.length() == copy.length() && current.lastModified() == copy.lastModified()) return
        if (!intact(current)) return
        kept.mkdirs()
        replace(current, copy)
    }

    /** 先写到旁边再改名：中途被杀，留下的也是完整的旧文件。 */
    private fun replace(from: File, to: File) {
        val time = from.lastModified()
        val partial = File(to.path + ".partial")
        from.copyTo(partial, overwrite = true)
        if (!intact(partial) || !partial.renameTo(to)) {
            partial.delete()
            throw IOException("写不进 ${to.path}")
        }
        to.setLastModified(time)
    }

    /**
     * 文件头是引擎的，而且后面的数据一个字节不少。引擎按头里写的长度直接读，文件短了会
     * 读越界。引擎以后改了格式，这里认不出，就不存也不放回。
     */
    private fun intact(file: File): Boolean {
        val length = file.length()
        if (length <= HEADER || length > MAX) return false
        val header = ByteArray(HEADER)
        RandomAccessFile(file, "r").use { it.readFully(header) }
        val fields = ByteBuffer.wrap(header).order(ByteOrder.LITTLE_ENDIAN)
        return fields.getInt(0) == MAGIC && fields.getLong(SIZE_AT) == length - HEADER
    }

    private companion object {
        const val NAME = "flutter.impeller.vkcache"

        // 引擎里的 PipelineCacheHeaderVK：开头 4 字节标记，第 40 字节起 8 字节是数据长度。
        const val MAGIC = 0xC0DEF00D.toInt()
        const val SIZE_AT = 40
        const val HEADER = 48

        // 跨版本一直留着，旧着色器会越积越多。超过这个大小就不再续存，下次更新后重新攒。
        const val MAX = 32L * 1024 * 1024
    }
}
