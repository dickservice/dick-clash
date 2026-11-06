package android.os

import java.util.concurrent.ConcurrentLinkedQueue

class Looper private constructor(val thread: Thread) {
    companion object {
        private val main = Looper(Thread.currentThread())

        fun getMainLooper(): Looper = main
        fun myLooper(): Looper? = if (Thread.currentThread() === main.thread) main else null
    }
}

class Handler(private val looper: Looper) {
    fun post(block: () -> Unit): Boolean {
        pending.add(block)
        return true
    }

    companion object {
        private val pending = ConcurrentLinkedQueue<() -> Unit>()

        fun drain() {
            check(Looper.myLooper() === Looper.getMainLooper())
            while (true) (pending.poll() ?: return).invoke()
        }

        fun pendingCount(): Int = pending.size
    }
}
