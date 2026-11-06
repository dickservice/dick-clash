package io.flutter.plugin.common

interface BinaryMessenger

class MethodCall(val method: String, val arguments: Any?)

class MethodChannel(val messenger: BinaryMessenger, val name: String) {
    interface MethodCallHandler {
        fun onMethodCall(call: MethodCall, rawResult: Result)
    }

    interface Result {
        fun success(result: Any?)
        fun error(code: String, message: String?, details: Any?)
        fun notImplemented()
    }

    data class Invocation(val method: String, val arguments: Any?, val thread: Thread)

    var handler: MethodCallHandler? = null
        private set
    var beforeSend: (() -> Unit)? = null
    val sent = mutableListOf<Invocation>()

    init {
        created.add(this)
    }

    fun setMethodCallHandler(value: MethodCallHandler?) {
        handler = value
    }

    fun invokeMethod(method: String, arguments: Any?) {
        beforeSend?.invoke()
        sent.add(Invocation(method, arguments, Thread.currentThread()))
    }

    companion object {
        val created = mutableListOf<MethodChannel>()
    }
}
