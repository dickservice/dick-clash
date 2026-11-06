@file:OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)

package host

import android.os.Handler
import android.os.Looper
import com.follow.clash.ServiceController
import com.follow.clash.plugins.ServicePlugin
import io.flutter.embedding.engine.plugins.FlutterPlugin.FlutterPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestCoroutineScheduler
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain

private class Reply : MethodChannel.Result {
    val values = mutableListOf<Any?>()
    val threads = mutableListOf<Thread>()

    override fun success(result: Any?) {
        values.add(result)
        threads.add(Thread.currentThread())
    }

    override fun error(code: String, message: String?, details: Any?) {
        error("Unexpected error: $code $message")
    }

    override fun notImplemented() = error("Unexpected notImplemented")
}

private class Engine(val plugin: ServicePlugin = ServicePlugin()) {
    val binding = FlutterPluginBinding(object : BinaryMessenger {})
    val channel: MethodChannel

    init {
        plugin.onAttachedToEngine(binding)
        channel = MethodChannel.created.last()
        check(channel.handler === plugin)
    }

    fun initialize() {
        val reply = Reply()
        plugin.onMethodCall(MethodCall("init", null), reply)
        check(reply.values == listOf(""))
    }

    fun detach() = plugin.onDetachedFromEngine(binding)
}

private fun scopeOf(plugin: ServicePlugin): CoroutineScope {
    val field = ServicePlugin::class.java.getDeclaredField("scope")
    field.isAccessible = true
    return field.get(plugin) as CoroutineScope
}

private fun CountDownLatch.awaitBounded() {
    check(await(5, TimeUnit.SECONDS)) { "Timed out waiting for deterministic barrier" }
}

private fun Thread.joinBounded() {
    join(5_000)
    check(!isAlive) { "Fixture worker failed to finish: $name" }
}

private fun assertValues(channel: MethodChannel, vararg values: String?) {
    check(channel.sent.map { it.method } == List(values.size) { "event" })
    check(channel.sent.map { it.arguments } == values.toList()) {
        "Expected ${values.toList()}, got ${channel.sent.map { it.arguments }}"
    }
    check(channel.sent.all { it.thread === Looper.getMainLooper().thread })
}

private val cases: List<Pair<String, (TestCoroutineScheduler) -> Unit>> = listOf(
    "event is queued on Main with unchanged nullable payload" to { scheduler ->
        val engine = Engine()
        engine.initialize()
        ServiceController.emit("{\"type\":\"loaded\"}")
        ServiceController.emit(null)
        assertValues(engine.channel)
        scheduler.runCurrent()
        assertValues(engine.channel, "{\"type\":\"loaded\"}", null)
        engine.detach()
    },
    "detach before queued body cancels delivery" to { scheduler ->
        val engine = Engine()
        engine.initialize()
        val oldScope = scopeOf(engine.plugin)
        ServiceController.emit("queued")
        check(oldScope.coroutineContext[Job]!!.children.count() == 1)
        engine.detach()
        check(oldScope.coroutineContext[Job]!!.isCancelled)
        check(engine.channel.handler == null)
        scheduler.runCurrent()
        check(oldScope.coroutineContext[Job]!!.children.none())
        assertValues(engine.channel)
        check(ServiceController.captureForConditionalProbe() == null)
    },
    "retained callback after cancellation before reattach is dropped" to { scheduler ->
        val engine = Engine()
        engine.initialize()
        val callback = ServiceController.captureForConditionalProbe()!!
        engine.detach()
        callback("late")
        scheduler.runCurrent()
        assertValues(engine.channel)
    },
    "already-started non-suspending send cannot be rolled back" to { scheduler ->
        val engine = Engine()
        engine.initialize()
        var started = 0
        engine.channel.beforeSend = {
            started++
            engine.detach()
            check(scopeOf(engine.plugin).coroutineContext[Job]!!.isCancelled)
        }
        ServiceController.emit("started")
        scheduler.runCurrent()
        check(started == 1)
        assertValues(engine.channel, "started")
    },
    "same instance reattach does not revive old queued scope" to { scheduler ->
        val first = Engine()
        first.initialize()
        val oldScope = scopeOf(first.plugin)
        ServiceController.emit("old queued")
        first.detach()
        val second = Engine(first.plugin)
        second.initialize()
        check(scopeOf(second.plugin) !== oldScope)
        check(oldScope.coroutineContext[Job]!!.isCancelled)
        check(first.channel !== second.channel)
        ServiceController.emit("new")
        scheduler.runCurrent()
        assertValues(first.channel)
        assertValues(second.channel, "new")
        second.detach()
    },
    "retired listener of a different plugin cannot cross engines" to { scheduler ->
        val first = Engine()
        first.initialize()
        val oldCallback = ServiceController.captureForConditionalProbe()!!
        first.detach()
        val second = Engine()
        second.initialize()
        oldCallback("obsolete callback")
        ServiceController.emit("new")
        scheduler.runCurrent()
        assertValues(first.channel)
        assertValues(second.channel, "new")
        second.detach()
    },
    "in-flight native-shaped read lease drains while detach retires listener" to { scheduler ->
        val engine = Engine()
        engine.initialize()
        val selected = CountDownLatch(1)
        val release = CountDownLatch(1)
        val retiring = CountDownLatch(1)
        val detached = CountDownLatch(1)
        val failure = AtomicReference<Throwable?>()
        ServiceController.beforeListenerCall = {
            selected.countDown()
            release.awaitBounded()
        }
        ServiceController.onRetireAttempt = { retiring.countDown() }
        val native = thread(name = "host-native-shaped-callback") {
            try {
                ServiceController.emit("selected before retire")
            } catch (error: Throwable) {
                failure.set(error)
            }
        }
        selected.awaitBounded()
        val retirement = thread(name = "host-retirement") {
            try {
                engine.detach()
            } catch (error: Throwable) {
                failure.set(error)
            } finally {
                detached.countDown()
            }
        }
        try {
            retiring.awaitBounded()
            check(scopeOf(engine.plugin).coroutineContext[Job]!!.isCancelled)
            check(detached.count == 1L)
        } finally {
            release.countDown()
            native.joinBounded()
            retirement.joinBounded()
        }
        failure.get()?.let { throw it }
        check(ServiceController.captureForConditionalProbe() == null)
        scheduler.runCurrent()
        assertValues(engine.channel)
        val next = Engine(engine.plugin)
        next.initialize()
        ServiceController.emit("next listener")
        scheduler.runCurrent()
        assertValues(engine.channel)
        assertValues(next.channel, "next listener")
        next.detach()
    },
    "conditional retained same-instance callback resolves new mutable fields" to { scheduler ->
        val first = Engine()
        first.initialize()
        val retainedOutsideNativeLifetime = ServiceController.captureForConditionalProbe()!!
        first.detach()
        val second = Engine(first.plugin)
        second.initialize()
        retainedOutsideNativeLifetime("conditional retained callback")
        scheduler.runCurrent()
        assertValues(first.channel)
        assertValues(second.channel, "conditional retained callback")
        second.detach()
    },
    "event not selected until after replacement uses current listener" to { scheduler ->
        val first = Engine()
        first.initialize()
        val queuedNativeData = "queued before listener replacement"
        first.detach()
        val second = Engine(first.plugin)
        second.initialize()
        ServiceController.emit(queuedNativeData)
        scheduler.runCurrent()
        assertValues(first.channel)
        assertValues(second.channel, queuedNativeData)
        second.detach()
    },
    "listener retirement before new init leaves event path absent" to { scheduler ->
        val first = Engine()
        first.initialize()
        first.detach()
        val second = Engine(first.plugin)
        check(ServiceController.captureForConditionalProbe() == null)
        ServiceController.emit("no listener")
        scheduler.runCurrent()
        assertValues(first.channel)
        assertValues(second.channel)
        second.initialize()
        ServiceController.emit("initialized")
        scheduler.runCurrent()
        assertValues(second.channel, "initialized")
        second.detach()
    },
    "method callback after cancellation preserves result and old channel ownership" to { scheduler ->
        val first = Engine()
        first.initialize()
        val oldReply = Reply()
        val oldScope = scopeOf(first.plugin)
        val responseRegistered = CountDownLatch(1)
        first.plugin.onMethodCall(MethodCall("invokeMethod", "{}"), oldReply)
        val registration = thread(name = "host-wait-for-method-worker") {
            kotlinx.coroutines.runBlocking {
                oldScope.coroutineContext[Job]!!.children.toList().forEach { it.join() }
            }
            responseRegistered.countDown()
        }
        responseRegistered.awaitBounded()
        registration.joinBounded()
        val pending = checkNotNull(ServiceController.pendingResponse)
        first.detach()
        val second = Engine(first.plugin)
        second.initialize()
        val worker = thread(name = "host-late-method-response") { pending("response") }
        worker.joinBounded()
        check(oldReply.values.isEmpty())
        check(Handler.pendingCount() == 1)
        Handler.drain()
        scheduler.runCurrent()
        check(oldReply.values == listOf("response"))
        check(oldReply.threads.single() === Looper.getMainLooper().thread)
        assertValues(first.channel)
        assertValues(second.channel)
        second.detach()
    },
)

fun main(args: Array<String>) {
    Looper.getMainLooper()
    val repetitions = args.firstOrNull()?.toInt() ?: 1
    var passed = 0
    repeat(repetitions) { repetition ->
        for ((name, body) in cases) {
            val scheduler = TestCoroutineScheduler()
            Dispatchers.setMain(StandardTestDispatcher(scheduler))
            try {
                ServiceController.reset()
                MethodChannel.created.clear()
                body(scheduler)
                check(Handler.pendingCount() == 0)
                passed++
                println("PASS ${repetition + 1}: $name")
            } finally {
                ServiceController.reset()
                Dispatchers.resetMain()
            }
        }
    }
    println("RESULT cases=${cases.size} repetitions=$repetitions passed=$passed failed=0")
}
