package android.os

import java.io.File

interface IBinder
open class Binder : IBinder
object Build { object VERSION { const val SDK_INT = 29 }; object VERSION_CODES { const val Q = 29 } }
class CancellationSignal
class ParcelFileDescriptor(private val fd: Int, private val document: Boolean = false) : AutoCloseable {
    private var detached = false
    fun detachFd(): Int { detached = true; host.Fixture.pause(); return fd }
    override fun close() { if (!detached && !document) host.Fixture.close(fd) }
    companion object {
        val documentOpens = mutableListOf<Pair<File, Int>>()
        fun adoptFd(fd: Int) = ParcelFileDescriptor(fd)
        fun parseMode(mode: String): Int = when (mode) {
            "r" -> 0x10000000
            "w", "wt" -> 0x2c000000
            "wa" -> 0x2a000000
            "rw" -> 0x38000000
            "rwt" -> 0x3c000000
            else -> throw IllegalArgumentException("Invalid mode: $mode")
        }
        fun open(file: File, mode: Int): ParcelFileDescriptor {
            documentOpens.add(file to mode)
            return ParcelFileDescriptor(-1, document = true)
        }
    }
}
