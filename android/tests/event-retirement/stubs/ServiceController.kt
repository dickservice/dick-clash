package com.follow.clash

import com.follow.clash.models.SharedState
import java.util.concurrent.locks.ReentrantReadWriteLock
import kotlin.concurrent.read
import kotlin.concurrent.write

object ServiceController {
    private val listenerLock = ReentrantReadWriteLock()
    private var listener: ((String?) -> Unit)? = null
    var beforeListenerCall: (() -> Unit)? = null
    var onRetireAttempt: (() -> Unit)? = null
    var pendingResponse: ((String) -> Unit)? = null
    val registrations = mutableListOf<((String?) -> Unit)?>()

    fun setEventListener(callback: ((String?) -> Unit)?): Result<Unit> = runCatching {
        if (callback == null) onRetireAttempt?.invoke()
        listenerLock.write {
            listener = callback
            registrations.add(callback)
        }
    }

    fun emit(value: String?) = listenerLock.read {
        listener?.let {
            beforeListenerCall?.invoke()
            it(value)
        }
    }

    fun captureForConditionalProbe(): ((String?) -> Unit)? = listenerLock.read { listener }

    fun invokeMethod(data: String, callback: (String) -> Unit): Result<Unit> = runCatching {
        pendingResponse = callback
    }

    suspend fun unbind() = Unit

    fun reset() {
        listenerLock.write { listener = null }
        registrations.clear()
        beforeListenerCall = null
        onRetireAttempt = null
        pendingResponse = null
    }
}

object ServiceState {
    fun refresh(): Long = 0L
    fun syncSharedState(state: SharedState) = Unit
    fun requestStart() = Unit
    fun requestStop() = Unit
}
