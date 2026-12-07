package com.follow.clash

import com.follow.clash.common.AccessControlMode
import com.follow.clash.models.SetupParams
import com.follow.clash.models.SharedState
import com.follow.clash.service.models.AccessControlProps
import com.follow.clash.service.models.NotificationParams
import com.follow.clash.service.models.VpnOptions
import com.google.gson.Gson
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

private fun vpnOptions(enable: Boolean = true) = VpnOptions(
    enable = enable,
    port = 7890,
    ipv6 = false,
    dnsHijacking = false,
    accessControlProps = AccessControlProps(
        enable = false,
        mode = AccessControlMode.ACCEPT_SELECTED,
        acceptList = emptyList(),
        rejectList = emptyList(),
    ),
    allowBypass = false,
    systemProxy = true,
    bypassDomain = emptyList(),
    stack = "gvisor",
    routeAddress = emptyList(),
)

private fun configuredState(enable: Boolean = true) = SharedState(
    vpnOptions = vpnOptions(enable),
    setupParams = SetupParams(testUrl = "http://127.0.0.1", selectedMap = emptyMap()),
)

private class FakeTile : TileGateway {
    var startCount = 0
    var stopCount = 0

    override fun handleStart() {
        startCount++
    }

    override fun handleStop() {
        stopCount++
    }
}

private class FakeApp(
    private val notificationGranted: Boolean = true,
    private val vpnGranted: Boolean = true,
    private val holdVpnPreparation: Boolean = false,
) : AppGateway {
    var beforeVpnPrepared: (() -> Unit)? = null
    var cancelledPreparations = 0

    private var heldCallback: ((Boolean) -> Unit)? = null

    override fun requestNotificationPermission(callback: (Boolean) -> Unit) =
        callback(notificationGranted)

    override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
        beforeVpnPrepared?.invoke()
        if (holdVpnPreparation) {
            heldCallback = callback
            return
        }
        callback(vpnGranted)
    }

    override fun cancelVpnPreparation(callback: (Boolean) -> Unit) {
        cancelledPreparations++
        if (heldCallback === callback) {
            heldCallback = null
        }
    }
}

private class FakeHost(override val scope: CoroutineScope) : ServiceStateHost {
    var storedSharedState = configuredState()
    var setupResult: Result<String> = Result.success("")
    var startResult = 1_700_000_000_000L
    var vpnPermissionGranted = true
    var vpnServiceActive = true
    var tile: TileGateway? = null
    var app: AppGateway? = null
    var beforeStartService: (suspend () -> Unit)? = null
    var beforeStopService: (suspend () -> Unit)? = null
    var beforeVpnServiceActive: (suspend () -> Unit)? = null

    override var runTimeMillis = 0L
    override val homeDirPath = "/data/user/0/com.follow.clash/files"
    override val sdkInt = 34

    val toasts = mutableListOf<String>()
    val logs = mutableListOf<String>()
    val notificationParams = mutableListOf<NotificationParams>()
    val crashlytics = mutableListOf<Boolean>()
    var setupCalls = 0
    var startCalls = 0
    var stopCalls = 0
    var lastInitParams: String? = null
    var lastSetupParams: String? = null

    override fun log(message: String) {
        logs += message
    }

    override fun showToast(message: String) {
        toasts += message
    }

    override fun setCrashlytics(enabled: Boolean) {
        crashlytics += enabled
    }

    override fun updateNotificationParams(params: NotificationParams) {
        notificationParams += params
    }

    override fun loadSharedState(): SharedState = storedSharedState

    override fun isVpnPermissionGranted(): Boolean = vpnPermissionGranted

    override fun tile(): TileGateway? = tile

    override fun app(): AppGateway? = app

    override suspend fun quickSetup(initParams: String, setupParams: String): Result<String> {
        setupCalls++
        lastInitParams = initParams
        lastSetupParams = setupParams
        return setupResult
    }

    override suspend fun startService(options: VpnOptions): Long {
        startCalls++
        beforeStartService?.invoke()
        runTimeMillis = startResult
        return startResult
    }

    override suspend fun stopService() {
        stopCalls++
        beforeStopService?.invoke()
        runTimeMillis = 0L
    }

    override suspend fun isVpnServiceActive(): Boolean {
        beforeVpnServiceActive?.invoke()
        return vpnServiceActive
    }
}

@OptIn(ExperimentalCoroutinesApi::class)
class ServiceStateMachineTest {

    @Test
    fun `initParams spells the keys the Go wrapper expects`() {
        val json = ServiceStateMachine.initParams("/files", 34)

        assertEquals("""{"home-dir":"/files","version":34}""", json)
    }

    @Test
    fun `notification params come straight off the shared state`() {
        val params = ServiceStateMachine.notificationParams(
            SharedState(
                currentProfileName = "Work",
                stopText = "Disconnect",
                onlyStatisticsProxy = true,
            ),
        )

        assertEquals(NotificationParams("Work", "Disconnect", true), params)
    }

    @Test
    fun `notification params carry the stop action switch`() {
        val params = ServiceStateMachine.notificationParams(
            SharedState(showStopAction = false),
        )

        assertEquals(false, params.showStopAction)
    }

    @Test
    fun `refresh reports STARTED only while the service has a run time`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)

        assertEquals(0L, machine.refresh())
        assertEquals(RunState.STOPPED, machine.runState.value)

        host.runTimeMillis = 42L
        assertEquals(42L, machine.refresh())
        assertEquals(RunState.STARTED, machine.runState.value)
    }

    @Test
    fun `a start request drives the service to STARTED`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())

        assertTrue(machine.requestStart().await())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(1, host.startCalls)
    }

    @Test
    fun `a queued start superseded before execution skips vpn preparation`() = runTest {
        val host = FakeHost(backgroundScope)
        val app = FakeApp()
        var preparations = 0
        app.beforeVpnPrepared = { preparations++ }
        host.app = app
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())

        val obsoleteStart = machine.requestStart()
        val currentStart = machine.requestStart()
        val currentToken = machine.captureRequestToken()
        assertFalse(obsoleteStart.isCompleted)
        assertFalse(currentStart.isCompleted)
        assertEquals(0, preparations)

        assertFalse(obsoleteStart.await())
        assertTrue(currentStart.await())
        assertEquals(1, preparations)
        assertEquals(1, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertEquals(currentToken, machine.captureRequestToken())
        assertTrue(currentToken.running)
        assertEquals(host.startResult, host.runTimeMillis)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertTrue(host.logs.isEmpty())

        assertTrue(machine.requestStop().await())
        assertEquals(1, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
    }

    @Test
    fun `a start that the service refuses settles back to STOPPED`() = runTest {
        val host = FakeHost(backgroundScope)
        host.startResult = 0L
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())

        assertFalse(machine.requestStart().await())
        assertEquals(RunState.STOPPED, machine.runState.value)
    }

    @Test
    fun `a start without stored vpn options never reaches the service`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)

        assertFalse(machine.requestStart().await())
        assertEquals(0, host.startCalls)
    }

    @Test
    fun `a denied notification permission cancels the start`() = runTest {
        val host = FakeHost(backgroundScope)
        host.app = FakeApp(notificationGranted = false)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())

        assertFalse(machine.requestStart().await())
        assertEquals(0, host.startCalls)
        assertEquals(RunState.STOPPED, machine.runState.value)
    }

    @Test
    fun `a notification permission request that throws retires the start and allows retry`() = runTest {
        val host = FakeHost(backgroundScope)
        var permissionRequests = 0
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) {
                permissionRequests++
                if (permissionRequests == 1) {
                    throw IllegalStateException("notification permission bridge unavailable")
                }
                callback(true)
            }

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) = callback(true)

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) = Unit
        }
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())

        assertFalse(machine.requestStart().await())
        val failedToken = machine.captureRequestToken()
        assertFalse(failedToken.running)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(0, host.startCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(
            1,
            host.logs.count { it.contains("notification permission bridge unavailable") },
        )

        assertTrue(machine.requestStart().await())
        assertEquals(2, permissionRequests)
        assertEquals(1, host.startCalls)
        assertEquals(host.startResult, host.runTimeMillis)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertTrue(machine.captureRequestToken().running)
        assertFalse(failedToken === machine.captureRequestToken())
        assertTrue(machine.requestStop().await())
    }

    @Test
    fun `a reentrant successor survives the obsolete notification bridge throwing`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val callbacks = mutableListOf<(Boolean) -> Unit>()
        var successor: kotlinx.coroutines.Deferred<Boolean>? = null
        var vpnPreparations = 0
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) {
                callbacks += callback
                if (callbacks.size == 1) {
                    // A platform bridge can reenter before its outer invocation fails.
                    successor = machine.requestStart()
                    throw IllegalStateException("obsolete reentrant permission failure")
                }
            }

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                vpnPreparations++
                callback(true)
            }

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) = Unit
        }

        val obsolete = machine.requestStart()
        assertFalse(obsolete.await())
        val current = successor ?: error("Bridge did not enqueue successor")
        val token = machine.captureRequestToken()
        assertTrue(token.running)
        assertFalse(current.isCompleted)
        assertEquals(2, callbacks.size)
        callbacks.first()(true)
        callbacks.first()(false)
        testScheduler.runCurrent()
        assertFalse(current.isCompleted)
        assertEquals(token, machine.captureRequestToken())
        assertEquals(0, vpnPreparations)
        assertEquals(0, host.startCalls)
        assertEquals(0, host.stopCalls)

        callbacks.last()(true)
        assertTrue(current.await())
        assertFalse(obsolete.await())
        assertEquals(token, machine.captureRequestToken())
        assertEquals(1, vpnPreparations)
        assertEquals(1, host.startCalls)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("obsolete reentrant permission failure"))
        assertTrue(machine.requestStop().await())
        assertEquals(1, host.stopCalls)
        assertEquals(0L, machine.refresh())
    }

    @Test
    fun `callbacks retained by a failed permission bridge cannot affect a pending successor`() = runTest {
        val host = FakeHost(backgroundScope)
        val callbacks = mutableListOf<(Boolean) -> Unit>()
        var vpnPreparations = 0
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) {
                callbacks += callback
                if (callbacks.size == 1) {
                    throw IllegalStateException("bridge failed after retaining callback")
                }
            }

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                vpnPreparations++
                callback(true)
            }

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) = Unit
        }
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())

        assertFalse(machine.requestStart().await())
        val successor = machine.requestStart()
        val successorToken = machine.captureRequestToken()
        assertTrue(successorToken.running)
        assertEquals(2, callbacks.size)

        // The bridge may retain a callback even though its synchronous call failed.
        // Neither a late grant nor denial owns the newer pending request.
        callbacks.first()(true)
        callbacks.first()(false)
        testScheduler.runCurrent()
        assertFalse(successor.isCompleted)
        assertEquals(successorToken, machine.captureRequestToken())
        assertEquals(0, vpnPreparations)
        assertEquals(0, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertEquals(RunState.STOPPED, machine.runState.value)

        callbacks.last()(true)
        assertTrue(successor.await())
        assertEquals(successorToken, machine.captureRequestToken())
        assertEquals(1, vpnPreparations)
        assertEquals(1, host.startCalls)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("bridge failed after retaining callback"))
        assertTrue(machine.requestStop().await())
        assertEquals(1, host.stopCalls)
        assertEquals(0L, machine.refresh())
    }

    @Test
    fun `a denied notification callback cannot be reversed by a duplicate grant or bridge throw`() = runTest {
        val host = FakeHost(backgroundScope)
        val callbacks = mutableListOf<(Boolean) -> Unit>()
        var vpnPreparations = 0
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) {
                callbacks += callback
                if (callbacks.size == 1) {
                    callback(false)
                    callback(true)
                    throw IllegalStateException("bridge throw after denial")
                }
            }

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                vpnPreparations++
                callback(true)
            }

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) = Unit
        }
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())

        val denied = machine.requestStart()
        assertFalse(denied.await())
        val retiredToken = machine.captureRequestToken()
        assertFalse(retiredToken.running)
        testScheduler.runCurrent()
        assertEquals(0, vpnPreparations)
        assertEquals(0, host.startCalls)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertTrue(host.logs.isEmpty())

        val successor = machine.requestStart()
        val successorToken = machine.captureRequestToken()
        callbacks.first()(true)
        callbacks.first()(false)
        testScheduler.runCurrent()
        assertFalse(successor.isCompleted)
        assertEquals(successorToken, machine.captureRequestToken())
        assertEquals(0, vpnPreparations)
        assertEquals(0, host.startCalls)
        assertEquals(0, host.stopCalls)

        callbacks.last()(true)
        assertTrue(successor.await())
        assertFalse(denied.await())
        assertEquals(successorToken, machine.captureRequestToken())
        assertEquals(1, vpnPreparations)
        assertEquals(1, host.startCalls)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertTrue(host.logs.isEmpty())
        assertTrue(machine.requestStop().await())
        assertEquals(1, host.stopCalls)
        assertEquals(0L, machine.refresh())
    }

    @Test
    fun `a notification callback invoked before a bridge throw wins only once`() = runTest {
        val host = FakeHost(backgroundScope)
        val callbacks = mutableListOf<(Boolean) -> Unit>()
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) {
                callbacks += callback
                callback(true)
                throw IllegalStateException("late bridge throw")
            }

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) = callback(true)

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) = Unit
        }
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())

        assertTrue(machine.requestStart().await())
        assertEquals(1, host.startCalls)
        assertEquals(host.startResult, host.runTimeMillis)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertTrue(machine.captureRequestToken().running)
        assertTrue(host.logs.none { it.contains("late bridge throw") })

        callbacks.single()(false)
        testScheduler.runCurrent()
        assertEquals(1, host.startCalls)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertTrue(machine.captureRequestToken().running)
        assertTrue(machine.requestStop().await())
    }

    @Test
    fun `concurrent notification grant and denial settle one consistent decision`() = runTest {
        val host = FakeHost(backgroundScope)
        var notificationCallback: ((Boolean) -> Unit)? = null
        var vpnPreparations = 0
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) {
                notificationCallback = callback
            }

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                vpnPreparations++
                callback(true)
            }

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) = Unit
        }
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val start = machine.requestStart()
        val token = machine.captureRequestToken()
        val deliver = notificationCallback ?: error("Notification callback was not retained")
        val ready = java.util.concurrent.CountDownLatch(2)
        val release = java.util.concurrent.CountDownLatch(1)
        val workers = java.util.concurrent.Executors.newFixedThreadPool(2)
        try {
            // Exercise the real atomic claim from separate JVM threads, not two
            // sequential callbacks on the coroutine test scheduler.
            val deliveries = listOf(true, false).map { granted ->
                workers.submit {
                    ready.countDown()
                    check(release.await(5, java.util.concurrent.TimeUnit.SECONDS))
                    deliver(granted)
                }
            }
            assertTrue(ready.await(5, java.util.concurrent.TimeUnit.SECONDS))
            release.countDown()
            deliveries.forEach { it.get(5, java.util.concurrent.TimeUnit.SECONDS) }
        } finally {
            release.countDown()
            workers.shutdownNow()
            assertTrue(workers.awaitTermination(5, java.util.concurrent.TimeUnit.SECONDS))
        }

        val granted = start.await()
        testScheduler.runCurrent()
        assertEquals(if (granted) 1 else 0, vpnPreparations)
        assertEquals(if (granted) 1 else 0, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertEquals(granted, machine.captureRequestToken().running)
        assertEquals(if (granted) RunState.STARTED else RunState.STOPPED, machine.runState.value)
        assertEquals(if (granted) host.startResult else 0L, host.runTimeMillis)
        if (granted) assertEquals(token, machine.captureRequestToken())
        val settledToken = machine.captureRequestToken()

        // Duplicate results after settlement must not reverse the concurrently claimed decision.
        deliver(!granted)
        deliver(granted)
        testScheduler.runCurrent()
        assertEquals(settledToken, machine.captureRequestToken())
        assertEquals(granted, start.await())
        assertEquals(if (granted) 1 else 0, vpnPreparations)
        assertEquals(if (granted) 1 else 0, host.startCalls)
        assertTrue(host.logs.isEmpty())
        assertTrue(machine.requestStop().await())
        assertEquals(if (granted) 1 else 0, host.stopCalls)
        assertEquals(0L, machine.refresh())
    }

    @Test
    fun `cancelling the notification observer does not cancel the granted host start`() = runTest {
        val host = FakeHost(backgroundScope)
        var notificationCallback: ((Boolean) -> Unit)? = null
        var vpnPreparations = 0
        val bindEntered = CompletableDeferred<Unit>()
        val releaseBind = CompletableDeferred<Unit>()
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) {
                notificationCallback = callback
            }

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                vpnPreparations++
                callback(true)
            }

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) = Unit
        }
        host.beforeStartService = {
            bindEntered.complete(Unit)
            releaseBind.await()
        }
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())

        val observer = machine.requestStart()
        val runningToken = machine.captureRequestToken()
        observer.cancel()
        testScheduler.runCurrent()
        assertTrue(observer.isCancelled)
        assertEquals(runningToken, machine.captureRequestToken())
        assertTrue(runningToken.running)
        assertEquals(0, vpnPreparations)
        assertEquals(0, host.startCalls)

        // The Deferred is only an observer; host.scope still owns the start.
        notificationCallback!!(true)
        bindEntered.await()
        assertEquals(RunState.STARTING, machine.runState.value)
        assertEquals(1, vpnPreparations)
        notificationCallback!!(false)
        notificationCallback!!(true)
        testScheduler.runCurrent()
        assertEquals(runningToken, machine.captureRequestToken())
        assertEquals(1, vpnPreparations)
        assertEquals(1, host.startCalls)
        assertEquals(0, host.stopCalls)

        releaseBind.complete(Unit)
        testScheduler.runCurrent()
        assertTrue(observer.isCancelled)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(host.startResult, host.runTimeMillis)
        assertEquals(runningToken, machine.captureRequestToken())
        assertTrue(host.logs.isEmpty())
        assertTrue(machine.requestStop().await())
        assertEquals(1, host.stopCalls)
        assertEquals(0L, machine.refresh())
    }

    @Test
    fun `a late notification grant cannot revive a stopped request`() = runTest {
        val host = FakeHost(backgroundScope)
        var notificationCallback: ((Boolean) -> Unit)? = null
        var vpnPreparations = 0
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) {
                notificationCallback = callback
            }

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                vpnPreparations++
                callback(true)
            }

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) = Unit
        }
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())

        val start = machine.requestStart()
        testScheduler.runCurrent()
        assertFalse(start.isCompleted)
        assertTrue(machine.captureRequestToken().running)

        assertTrue(machine.requestStop().await())
        notificationCallback!!(true)

        assertFalse(start.await())
        assertEquals(0, vpnPreparations)
        assertEquals(0, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
    }

    @Test
    fun `a stale notification denial cannot reset a newer running request`() = runTest {
        val host = FakeHost(backgroundScope)
        val callbacks = mutableListOf<(Boolean) -> Unit>()
        var vpnPreparations = 0
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) {
                callbacks += callback
            }

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                vpnPreparations++
                callback(true)
            }

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) = Unit
        }
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())

        val obsoleteStart = machine.requestStart()
        val currentStart = machine.requestStart()
        assertEquals(2, callbacks.size)
        assertFalse(obsoleteStart.isCompleted)
        val currentToken = machine.captureRequestToken()

        callbacks[1](true)
        assertTrue(currentStart.await())
        callbacks[0](false)
        assertFalse(obsoleteStart.await())
        testScheduler.runCurrent()

        assertEquals(currentToken, machine.captureRequestToken())
        assertTrue(machine.captureRequestToken().running)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(host.startResult, host.runTimeMillis)
        assertEquals(1, vpnPreparations)
        assertEquals(1, host.startCalls)
        assertEquals(0, host.stopCalls)
    }

    @Test
    fun `a denied vpn permission cancels the start`() = runTest {
        val host = FakeHost(backgroundScope)
        host.app = FakeApp(vpnGranted = false)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())

        assertFalse(machine.requestStart().await())
        assertEquals(0, host.startCalls)
    }

    /**
     * Without a foreground app there is nobody to show the system consent dialog, so the machine
     * has to explain the refusal itself.
     */
    @Test
    fun `a missing vpn permission is reported when no app is attached`() = runTest {
        val host = FakeHost(backgroundScope)
        host.vpnPermissionGranted = false
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())

        assertFalse(machine.requestStart().await())
        assertTrue(host.toasts.contains(VPN_PERMISSION_MESSAGE))
    }

    @Test
    fun `a proxy-only start does not need the vpn permission`() = runTest {
        val host = FakeHost(backgroundScope)
        host.vpnPermissionGranted = false
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState(enable = false))

        assertTrue(machine.requestStart().await())
        assertEquals(1, host.startCalls)
    }

    @Test
    fun `a stop request drives the service to STOPPED`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        machine.requestStart().await()

        assertTrue(machine.requestStop().await())
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(1, host.stopCalls)
    }

    @Test
    fun `stopping an already stopped service touches nothing`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)

        assertTrue(machine.requestStop().await())
        assertEquals(0, host.stopCalls)
    }

    @Test
    fun `refresh reconciles a service that disappeared outside the state machine`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        assertEquals(RunState.STARTED, machine.runState.value)

        host.runTimeMillis = 0L
        assertEquals(0L, machine.refresh())

        assertEquals(RunState.STOPPED, machine.runState.value)
        assertTrue(machine.captureRequestToken().running)
        assertEquals(0, host.stopCalls)
    }

    @Test
    fun `a stop that lands mid-preparation keeps the service stopped`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val app = FakeApp()
        host.app = app
        app.beforeVpnPrepared = { machine.requestStop() }

        assertFalse(machine.requestStart().await())
        assertEquals(0, host.startCalls)
        assertEquals(RunState.STOPPED, machine.runState.value)
    }

    @Test
    fun `a start reports failure when a stop overtakes the service call`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        host.beforeStartService = { machine.requestStop() }

        assertFalse(machine.requestStart().await())
    }

    @Test
    fun `handleServiceLost clears the state for the token that observed the loss`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        machine.requestStart().await()

        val token = machine.captureRequestToken()
        host.runTimeMillis = 0L
        machine.handleServiceLost(token)

        assertEquals(RunState.STOPPED, machine.runState.value)
    }

    @Test
    fun `handleServiceLost keeps the intent of a start that raced ahead of it`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val staleToken = machine.captureRequestToken()

        machine.requestStart().await()
        host.runTimeMillis = 0L
        machine.handleServiceLost(staleToken)

        assertEquals(RunState.STARTED, machine.runState.value)
    }

    @Test
    fun `service loss tokens cannot settle another machine with missing runtime`() = runTest {
        val firstHost = FakeHost(backgroundScope)
        val secondHost = FakeHost(backgroundScope)
        val first = ServiceStateMachine(firstHost)
        val second = ServiceStateMachine(secondHost)
        first.syncSharedState(configuredState())
        second.syncSharedState(configuredState())
        assertTrue(first.requestStart().await())
        assertTrue(second.requestStart().await())
        val firstToken = first.captureRequestToken()
        val secondToken = second.captureRequestToken()
        firstHost.runTimeMillis = 0L
        secondHost.runTimeMillis = 0L

        // Both tokens request running and both runtimes disappeared. Identity,
        // not an equal requested state, determines which loss callback may settle.
        first.handleServiceLost(secondToken)
        second.handleServiceLost(firstToken)
        assertTrue(first.captureRequestToken() === firstToken)
        assertTrue(second.captureRequestToken() === secondToken)
        assertEquals(RunState.STARTED, first.runState.value)
        assertEquals(RunState.STARTED, second.runState.value)

        first.handleServiceLost(firstToken)
        assertFalse(first.captureRequestToken().running)
        assertEquals(RunState.STOPPED, first.runState.value)
        assertTrue(second.captureRequestToken() === secondToken)
        assertEquals(RunState.STARTED, second.runState.value)
        second.handleServiceLost(secondToken)
        assertFalse(second.captureRequestToken().running)
        assertEquals(RunState.STOPPED, second.runState.value)

        // Rejected foreign losses must not poison either machine's next start.
        assertTrue(first.requestStart().await())
        assertTrue(second.requestStart().await())
        assertEquals(2, firstHost.startCalls)
        assertEquals(2, secondHost.startCalls)
        assertEquals(0, firstHost.stopCalls)
        assertEquals(0, secondHost.stopCalls)
        assertTrue(firstHost.logs.isEmpty())
        assertTrue(secondHost.logs.isEmpty())
        assertTrue(first.requestStop().await())
        assertTrue(second.requestStop().await())
        assertEquals(1, firstHost.stopCalls)
        assertEquals(1, secondHost.stopCalls)
        assertEquals(0L, firstHost.runTimeMillis)
        assertEquals(0L, secondHost.runTimeMillis)
    }

    @Test
    fun `handleServiceLost ignores a stale loss after a stop request`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())

        val observedBeforeStop = machine.captureRequestToken()
        assertTrue(machine.requestStop().await())
        assertEquals(RunState.STOPPED, machine.runState.value)

        host.runTimeMillis = 0L
        machine.handleServiceLost(observedBeforeStop)

        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
        assertEquals(1, host.stopCalls)
    }

    @Test
    fun `handleServiceLost ignores a service that is running again`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        machine.requestStart().await()

        machine.handleServiceLost(machine.captureRequestToken())

        assertEquals(RunState.STARTED, machine.runState.value)
    }

    @Test
    fun `handleServiceLost waits for an in flight start and preserves the recovered service`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val startEntered = CompletableDeferred<Unit>()
        val releaseStart = CompletableDeferred<Unit>()
        host.beforeStartService = {
            startEntered.complete(Unit)
            releaseStart.await()
        }

        val start = machine.requestStart()
        startEntered.await()
        val observedToken = machine.captureRequestToken()
        assertEquals(0L, host.runTimeMillis)
        val loss = async { machine.handleServiceLost(observedToken) }
        testScheduler.runCurrent()

        assertFalse(loss.isCompleted)
        assertFalse(start.isCompleted)
        assertEquals(RunState.STARTING, machine.runState.value)
        assertEquals(observedToken, machine.captureRequestToken())

        releaseStart.complete(Unit)
        assertTrue(start.await())
        loss.await()
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(host.startResult, host.runTimeMillis)
        assertEquals(observedToken, machine.captureRequestToken())
        assertTrue(observedToken.running)
        assertEquals(1, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertTrue(host.logs.isEmpty())
        assertTrue(machine.requestStop().await())
    }

    @Test
    fun `a loss queued during stop preserves a newer start awaiting vpn consent`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val stopEntered = CompletableDeferred<Unit>()
        val releaseStop = CompletableDeferred<Unit>()
        host.beforeStopService = {
            stopEntered.complete(Unit)
            releaseStop.await()
        }

        val stop = machine.requestStop()
        stopEntered.await()
        val lossToken = machine.captureRequestToken()
        val loss = async { machine.handleServiceLost(lossToken) }
        testScheduler.runCurrent()
        assertFalse(loss.isCompleted)
        assertEquals(RunState.STOPPING, machine.runState.value)

        val consent = CompletableDeferred<(Boolean) -> Unit>()
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) = callback(true)

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                consent.complete(callback)
            }

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) {
                error("The queued loss must not cancel the newer VPN preparation")
            }
        }
        val restart = machine.requestStart()
        val currentToken = machine.captureRequestToken()
        val grant = consent.await()
        assertTrue(currentToken.running)
        assertFalse(restart.isCompleted)

        releaseStop.complete(Unit)
        assertFalse(stop.await())
        loss.await()
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(currentToken, machine.captureRequestToken())
        assertFalse(restart.isCompleted)
        assertEquals(1, host.startCalls)
        assertEquals(1, host.stopCalls)

        grant(true)
        assertTrue(restart.await())
        assertEquals(currentToken, machine.captureRequestToken())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(host.startResult, host.runTimeMillis)
        assertEquals(2, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertTrue(host.logs.isEmpty())
        host.beforeStopService = null
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.stopCalls)
    }

    @Test
    fun `handleStartAction hands the start to the tile when one is attached`() = runTest {
        val host = FakeHost(backgroundScope)
        val tile = FakeTile()
        host.tile = tile
        val machine = ServiceStateMachine(host)

        machine.handleStartAction()

        assertEquals(1, tile.startCount)
        assertEquals(0, host.setupCalls)
    }

    @Test
    fun `handleStartAction is a no-op while a run is already requested`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        machine.requestStart().await()
        val startsBefore = host.startCalls

        machine.handleStartAction()

        assertEquals(startsBefore, host.startCalls)
        assertEquals(0, host.setupCalls)
    }

    @Test
    fun `handleStartAction reports a missing configuration`() = runTest {
        val host = FakeHost(backgroundScope)
        host.storedSharedState = SharedState()
        val machine = ServiceStateMachine(host)

        machine.handleStartAction()

        assertEquals(listOf(MISSING_CONFIG_MESSAGE), host.toasts)
        assertEquals(0, host.setupCalls)
    }

    @Test
    fun `handleStartAction loads the stored configuration and sets the core up`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)

        machine.handleStartAction()

        assertEquals(1, host.setupCalls)
        assertEquals(1, host.startCalls)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(
            ServiceStateMachine.initParams(host.homeDirPath, host.sdkInt),
            host.lastInitParams,
        )
        assertEquals(Gson().toJson(host.storedSharedState.setupParams), host.lastSetupParams)
    }

    @Test
    fun `a core that rejects the configuration reports its own message`() = runTest {
        val host = FakeHost(backgroundScope)
        host.setupResult = Result.success("proxy group not found")
        val machine = ServiceStateMachine(host)

        machine.handleStartAction()

        assertTrue(host.toasts.contains("proxy group not found"))
        assertEquals(0, host.startCalls)
    }

    @Test
    fun `a core setup that throws without a message falls back to the generic one`() = runTest {
        val host = FakeHost(backgroundScope)
        host.setupResult = Result.failure(RuntimeException("   "))
        val machine = ServiceStateMachine(host)

        machine.handleStartAction()

        assertTrue(host.toasts.contains(INVALID_CONFIG_MESSAGE))
        assertEquals(0, host.startCalls)
    }

    @Test
    fun `a service that refuses the start after a good setup is reported`() = runTest {
        val host = FakeHost(backgroundScope)
        host.startResult = 0L
        val machine = ServiceStateMachine(host)

        machine.handleStartAction()

        assertTrue(host.toasts.contains(START_FAILED_MESSAGE))
    }

    @Test
    fun `handleStopAction hands the stop to the tile when one is attached`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        machine.requestStart().await()
        val tile = FakeTile()
        host.tile = tile

        machine.handleStopAction()

        assertEquals(1, tile.stopCount)
        assertEquals(0, host.stopCalls)
    }

    @Test
    fun `handleStopAction is a no-op while nothing is running`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)

        machine.handleStopAction()

        assertEquals(0, host.stopCalls)
        assertTrue(host.toasts.isEmpty())
    }

    @Test
    fun `handleStopAction announces itself before stopping`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState().copy(stopTip = "Stopping..."))
        machine.requestStart().await()

        machine.handleStopAction()

        assertEquals(listOf("Stopping..."), host.toasts)
        assertEquals(1, host.stopCalls)
    }

    @Test
    fun `handleToggleAction starts when stopped and stops when started`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)

        machine.handleToggleAction()
        assertEquals(1, host.startCalls)

        machine.handleToggleAction()
        assertEquals(1, host.stopCalls)
    }

    @Test
    fun `a revoke is ignored while no vpn service is active`() = runTest {
        val host = FakeHost(backgroundScope)
        host.vpnServiceActive = false
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        machine.requestStart().await()

        machine.handleVpnRevokeAction()

        assertEquals(0, host.stopCalls)
    }

    @Test
    fun `a revoke stops the active vpn service`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        machine.requestStart().await()

        machine.handleVpnRevokeAction()

        assertEquals(1, host.stopCalls)
    }

    @Test
    fun `an active revoke delegates to the tile until its stop request arrives`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState().copy(stopTip = "Stopping..."))
        assertTrue(machine.requestStart().await())
        val runningToken = machine.captureRequestToken()
        val tile = FakeTile()
        host.tile = tile

        machine.handleVpnRevokeAction()

        assertEquals(1, tile.stopCount)
        assertEquals(0, tile.startCount)
        assertEquals(0, host.stopCalls)
        assertTrue(host.toasts.isEmpty())
        assertEquals(runningToken, machine.captureRequestToken())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(host.startResult, host.runTimeMillis)

        // The tile forwards an explicit request; delegation alone must not retire intent.
        assertTrue(machine.requestStop().await())
        val stoppedToken = machine.captureRequestToken()
        assertFalse(stoppedToken.running)
        assertEquals(1, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)

        machine.handleVpnRevokeAction()
        assertEquals(1, tile.stopCount)
        assertEquals(1, host.stopCalls)
        assertEquals(stoppedToken, machine.captureRequestToken())
    }

    @Test
    fun `a revoke that loses a stop race does not shut down twice`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val probeEntered = CompletableDeferred<Unit>()
        val releaseProbe = CompletableDeferred<Unit>()
        host.beforeVpnServiceActive = {
            probeEntered.complete(Unit)
            releaseProbe.await()
        }

        val revoke = async { machine.handleVpnRevokeAction() }
        probeEntered.await()
        assertTrue(machine.requestStop().await())
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(1, host.stopCalls)

        // The active probe began before the explicit stop, but handleStopAction
        // must re-check the running intent after the probe returns.
        releaseProbe.complete(Unit)
        revoke.await()
        assertEquals(1, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
    }

    @Test
    fun `cancelling a suspended revoke probe preserves the service and permits a later revoke`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val runningToken = machine.captureRequestToken()
        val probeEntered = CompletableDeferred<Unit>()
        val releaseProbe = CompletableDeferred<Unit>()
        host.beforeVpnServiceActive = {
            probeEntered.complete(Unit)
            releaseProbe.await()
        }

        val revoke = launch { machine.handleVpnRevokeAction() }
        probeEntered.await()
        revoke.cancel()
        revoke.join()
        // Cancellation before the active-service check returns must not become a stop.
        assertTrue(revoke.isCancelled)
        assertEquals(runningToken, machine.captureRequestToken())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(host.startResult, machine.refresh())
        assertEquals(1, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertTrue(host.toasts.isEmpty())
        assertTrue(host.logs.isEmpty())

        // The abandoned probe must not leave either transition path locked.
        host.beforeVpnServiceActive = null
        machine.handleVpnRevokeAction()
        assertEquals(1, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
        assertTrue(host.logs.isEmpty())
    }

    @Test
    fun `a failed revoke shutdown retires intent and requires an explicit stop retry`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState().copy(stopTip = "Stopping..."))
        assertTrue(machine.requestStart().await())
        host.beforeStopService = { error("revoke shutdown failed") }

        machine.handleVpnRevokeAction()

        val stoppedToken = machine.captureRequestToken()
        assertFalse(stoppedToken.running)
        assertEquals(RunState.STOPPING, machine.runState.value)
        assertEquals(host.startResult, host.runTimeMillis)
        assertEquals(1, host.stopCalls)
        assertEquals(listOf("Stopping..."), host.toasts)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("revoke shutdown failed"))

        // The runtime still exists, but the retired intent gates repeated revoke callbacks.
        machine.handleVpnRevokeAction()
        assertEquals(stoppedToken, machine.captureRequestToken())
        assertEquals(1, host.stopCalls)
        assertEquals(1, host.toasts.size)
        assertEquals(1, host.logs.size)

        // Only a new explicit stop request retries the failed host shutdown.
        host.beforeStopService = null
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
    }

    @Test
    fun `a revoke probe failure propagates without retiring intent and allows retry`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState().copy(stopTip = "Stopping..."))
        assertTrue(machine.requestStart().await())
        val runningToken = machine.captureRequestToken()
        val failure = IllegalStateException("revoke mode probe failed")
        host.beforeVpnServiceActive = { throw failure }

        // The probe is outside requestStop's failure handler: preserve its exception identity.
        val observed = runCatching { machine.handleVpnRevokeAction() }.exceptionOrNull()
        assertTrue(observed === failure)
        assertEquals(runningToken, machine.captureRequestToken())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(host.startResult, machine.refresh())
        assertEquals(1, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertTrue(host.toasts.isEmpty())
        assertTrue(host.logs.isEmpty())

        // A failed observation is not a stop request and cannot poison the next revoke.
        host.beforeVpnServiceActive = null
        machine.handleVpnRevokeAction()
        assertEquals(1, host.stopCalls)
        assertEquals(listOf("Stopping..."), host.toasts)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
        assertTrue(host.logs.isEmpty())
    }

    @Test
    fun `syncSharedState pushes crashlytics and the notification straight through`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)

        machine.syncSharedState(
            SharedState(
                crashlytics = false,
                currentProfileName = "Work",
                stopText = "Disconnect",
                onlyStatisticsProxy = true,
            ),
        )

        assertEquals(listOf(false), host.crashlytics)
        assertEquals(listOf(NotificationParams("Work", "Disconnect", true)), host.notificationParams)
    }

    @Test
    fun `a start that a stop overtakes never announces STARTED`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val states = mutableListOf<RunState>()
        backgroundScope.launch(UnconfinedTestDispatcher(testScheduler)) {
            machine.runState.toList(states)
        }
        host.beforeStartService = { machine.requestStop() }

        assertFalse(machine.requestStart().await())
        testScheduler.runCurrent()

        assertFalse(states.contains(RunState.STARTED))
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(0L, host.runTimeMillis)
    }

    @Test
    fun `a start rolled back after the service came up stops it again`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        host.beforeStartService = {
            host.app = FakeApp(vpnGranted = false)
            machine.requestStart()
        }

        assertFalse(machine.requestStart().await())
        testScheduler.runCurrent()

        assertEquals(1, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
    }

    @Test
    fun `a start that overtakes another inside the binding window adopts the running service`() =
        runTest {
            val host = FakeHost(backgroundScope)
            val machine = ServiceStateMachine(host)
            machine.syncSharedState(configuredState())
            host.beforeStartService = {
                host.beforeStartService = null
                machine.requestStart()
            }

            machine.requestStart().await()
            testScheduler.runCurrent()

            assertEquals(1, host.startCalls)
            assertEquals(0, host.stopCalls)
            assertEquals(RunState.STARTED, machine.runState.value)
            assertTrue(machine.captureRequestToken().running)
        }

    @Test
    fun `a start rebinds when the running service is not the one the options ask for`() = runTest {
        val host = FakeHost(backgroundScope)
        host.vpnServiceActive = false
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        host.beforeStartService = {
            host.beforeStartService = null
            machine.requestStart()
        }

        machine.requestStart().await()
        testScheduler.runCurrent()

        assertEquals(2, host.startCalls)
        assertEquals(RunState.STARTED, machine.runState.value)
    }

    @Test
    fun `a stop releases a start that is waiting on the vpn consent`() = runTest {
        val host = FakeHost(backgroundScope)
        val app = FakeApp(holdVpnPreparation = true)
        host.app = app
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())

        val start = machine.requestStart()
        testScheduler.runCurrent()
        assertEquals(0, host.startCalls)

        assertTrue(machine.requestStop().await())
        assertFalse(start.await())
        assertEquals(0, host.startCalls)
        assertEquals(1, app.cancelledPreparations)
        assertEquals(RunState.STOPPED, machine.runState.value)
    }

    @Test
    fun `a late vpn grant after cancellation cannot revive a stopped request`() = runTest {
        val host = FakeHost(backgroundScope)
        var heldCallback: ((Boolean) -> Unit)? = null
        var cancelledPreparations = 0
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) = callback(true)

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                heldCallback = callback
            }

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) {
                assertTrue(heldCallback === callback)
                cancelledPreparations++
                // Retain the callback to model an already queued platform permission result.
            }
        }
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val states = mutableListOf<RunState>()
        backgroundScope.launch(UnconfinedTestDispatcher(testScheduler)) {
            machine.runState.toList(states)
        }

        val start = machine.requestStart()
        testScheduler.runCurrent()
        assertFalse(start.isCompleted)
        assertTrue(machine.requestStop().await())
        assertFalse(start.await())
        val stoppedToken = machine.captureRequestToken()

        heldCallback!!(true)
        testScheduler.runCurrent()

        assertEquals(1, cancelledPreparations)
        assertEquals(0, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(stoppedToken, machine.captureRequestToken())
        assertFalse(machine.captureRequestToken().running)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(states.contains(RunState.STARTED))
    }

    @Test
    fun `a grant delivered synchronously by vpn cancellation cannot revive the stopped start`() = runTest {
        val host = FakeHost(backgroundScope)
        val callbacks = mutableListOf<(Boolean) -> Unit>()
        val cancelled = mutableListOf<(Boolean) -> Unit>()
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) = callback(true)

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                callbacks += callback
            }

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) {
                cancelled += callback
                // A bridge can flush its queued result while being detached. This
                // reenters the callback before abandonVpnPreparation sends false.
                callback(true)
                callback(false)
            }
        }
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val obsoleteStart = machine.requestStart()
        testScheduler.runCurrent()
        assertEquals(1, callbacks.size)
        assertFalse(obsoleteStart.isCompleted)

        val stop = machine.requestStop()
        val stoppedToken = machine.captureRequestToken()
        assertTrue(stop.await())
        assertFalse(obsoleteStart.await())
        assertEquals(listOf(callbacks[0]), cancelled)
        assertEquals(stoppedToken, machine.captureRequestToken())
        assertFalse(stoppedToken.running)
        assertEquals(0, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)

        val successor = machine.requestStart()
        val successorToken = machine.captureRequestToken()
        testScheduler.runCurrent()
        assertEquals(2, callbacks.size)
        callbacks[0](true)
        testScheduler.runCurrent()
        assertFalse(successor.isCompleted)
        assertEquals(successorToken, machine.captureRequestToken())
        callbacks[1](true)
        assertTrue(successor.await())
        assertEquals(1, host.startCalls)
        assertEquals(host.startResult, machine.refresh())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertTrue(machine.requestStop().await())
        assertEquals(1, host.stopCalls)
        assertEquals(1, cancelled.size)
        assertEquals(0L, machine.refresh())
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertTrue(host.logs.isEmpty())
    }

    @Test
    fun `a throwing vpn cancellation still releases preparation for the next start`() = runTest {
        val host = FakeHost(backgroundScope)
        val callbacks = mutableListOf<(Boolean) -> Unit>()
        var cancellations = 0
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) = callback(true)

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                callbacks += callback
            }

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) {
                cancellations++
                throw IllegalStateException("permission detach failed")
            }
        }
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val obsoleteStart = machine.requestStart()
        testScheduler.runCurrent()
        assertEquals(1, callbacks.size)
        assertFalse(obsoleteStart.isCompleted)

        // The bridge error remains observable, but cannot strand the suspended
        // start while it owns startPreparationLock.
        assertFalse(machine.requestStop().await())
        testScheduler.runCurrent()
        assertTrue(obsoleteStart.isCompleted)
        assertFalse(obsoleteStart.await())
        assertEquals(1, cancellations)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("permission detach failed"))
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
        assertEquals(0, host.startCalls)

        val successor = machine.requestStart()
        val successorToken = machine.captureRequestToken()
        testScheduler.runCurrent()
        assertEquals(2, callbacks.size)
        callbacks[0](true)
        testScheduler.runCurrent()
        assertFalse(successor.isCompleted)
        assertEquals(successorToken, machine.captureRequestToken())
        callbacks[1](true)
        assertTrue(successor.await())
        assertEquals(1, host.startCalls)
        assertEquals(host.startResult, machine.refresh())
        assertTrue(machine.requestStop().await())
        assertEquals(1, host.stopCalls)
        assertEquals(1, cancellations)
        assertEquals(0L, machine.refresh())
        assertEquals(RunState.STOPPED, machine.runState.value)
    }

    @Test
    fun `a throwing vpn cancellation still cleans up a previously running service`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val callbacks = mutableListOf<(Boolean) -> Unit>()
        var cancellations = 0
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) = callback(true)

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                callbacks += callback
            }

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) {
                cancellations++
                throw IllegalStateException("detach failed with existing runtime")
            }
        }
        val cleanupStates = mutableListOf<RunState>()
        host.beforeStopService = { cleanupStates += machine.runState.value }
        val replacement = machine.requestStart()
        testScheduler.runCurrent()
        assertEquals(1, callbacks.size)
        assertFalse(replacement.isCompleted)
        assertEquals(host.startResult, host.runTimeMillis)

        // The explicit stop reports the bridge error. The released start still
        // owns reconciliation and must retire the already running service.
        assertFalse(machine.requestStop().await())
        assertFalse(replacement.await())
        assertEquals(1, cancellations)
        assertEquals(1, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertEquals(listOf(RunState.STOPPING), cleanupStates)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        val stoppedToken = machine.captureRequestToken()
        assertFalse(stoppedToken.running)
        callbacks.single()(true)
        testScheduler.runCurrent()
        assertEquals(stoppedToken, machine.captureRequestToken())
        assertEquals(1, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("detach failed with existing runtime"))

        // Retrying stop is idempotent and does not revisit the failed bridge.
        assertTrue(machine.requestStop().await())
        assertEquals(1, cancellations)
        assertEquals(1, host.stopCalls)
        assertEquals(0L, machine.refresh())
    }

    @Test
    fun `a start enqueued by throwing vpn cancellation survives the stale stop failure`() = runTest {
        val host = FakeHost(backgroundScope)
        val callbacks = mutableListOf<(Boolean) -> Unit>()
        lateinit var machine: ServiceStateMachine
        var successor: kotlinx.coroutines.Deferred<Boolean>? = null
        var cancellations = 0
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) = callback(true)

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                callbacks += callback
            }

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) {
                cancellations++
                // A bridge can reenter before throwing. The stop's error handling
                // must not retire this newer intent or strand it behind the old start.
                successor = machine.requestStart()
                throw IllegalStateException("detach failed after successor enqueue")
            }
        }
        machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val obsoleteStart = machine.requestStart()
        testScheduler.runCurrent()
        assertEquals(1, callbacks.size)

        val obsoleteStop = machine.requestStop()
        val stopToken = machine.captureRequestToken()
        assertFalse(obsoleteStop.await())
        testScheduler.runCurrent()
        assertFalse(obsoleteStart.await())
        val currentStart = successor ?: error("Cancellation did not enqueue successor")
        val currentToken = machine.captureRequestToken()
        assertTrue(currentToken.running)
        assertFalse(stopToken == currentToken)
        assertFalse(currentStart.isCompleted)
        assertEquals(2, callbacks.size)
        assertEquals(1, cancellations)
        assertEquals(0, host.startCalls)

        callbacks[0](true)
        testScheduler.runCurrent()
        assertFalse(currentStart.isCompleted)
        assertEquals(currentToken, machine.captureRequestToken())
        callbacks[1](true)
        assertTrue(currentStart.await())
        assertEquals(currentToken, machine.captureRequestToken())
        assertEquals(1, host.startCalls)
        assertEquals(host.startResult, machine.refresh())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("detach failed after successor enqueue"))

        assertTrue(machine.requestStop().await())
        assertEquals(1, cancellations)
        assertEquals(1, host.stopCalls)
        assertEquals(0L, machine.refresh())
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
    }

    @Test
    fun `a stale vpn callback cannot detach a newer pending preparation`() = runTest {
        val host = FakeHost(backgroundScope)
        val callbacks = mutableListOf<(Boolean) -> Unit>()
        val cancelled = mutableListOf<(Boolean) -> Unit>()
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) = callback(true)

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                callbacks += callback
            }

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) {
                cancelled += callback
            }
        }
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())

        val first = machine.requestStart()
        testScheduler.runCurrent()
        assertTrue(machine.requestStop().await())
        assertFalse(first.await())
        val second = machine.requestStart()
        testScheduler.runCurrent()
        assertEquals(2, callbacks.size)
        assertFalse(second.isCompleted)

        callbacks[0](true)
        testScheduler.runCurrent()
        assertFalse(second.isCompleted)
        assertTrue(machine.requestStop().await())
        testScheduler.runCurrent()

        assertTrue(second.isCompleted)
        assertFalse(second.await())
        assertEquals(2, cancelled.size)
        assertTrue(cancelled[0] === callbacks[0])
        assertTrue(cancelled[1] === callbacks[1])
        callbacks[1](true)
        testScheduler.runCurrent()
        assertEquals(0, host.startCalls)
        assertEquals(0L, host.runTimeMillis)
        assertFalse(machine.captureRequestToken().running)
        assertEquals(RunState.STOPPED, machine.runState.value)
    }

    @Test
    fun `a superseded vpn denial releases preparation for the newer start`() = runTest {
        val host = FakeHost(backgroundScope)
        val callbacks = mutableListOf<(Boolean) -> Unit>()
        var cancellations = 0
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) = callback(true)

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                callbacks += callback
            }

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) {
                cancellations++
            }
        }
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val obsoleteStart = machine.requestStart()
        testScheduler.runCurrent()
        assertEquals(1, callbacks.size)

        val currentStart = machine.requestStart()
        val currentToken = machine.captureRequestToken()
        testScheduler.runCurrent()
        assertEquals(1, callbacks.size)
        assertFalse(currentStart.isCompleted)

        callbacks[0](false)
        assertFalse(obsoleteStart.await())
        testScheduler.runCurrent()
        assertEquals(2, callbacks.size)
        assertEquals(currentToken, machine.captureRequestToken())
        assertTrue(currentToken.running)
        assertFalse(currentStart.isCompleted)
        assertEquals(0, host.startCalls)
        assertEquals(0, host.stopCalls)

        callbacks[1](true)
        assertTrue(currentStart.await())
        assertEquals(currentToken, machine.captureRequestToken())
        assertEquals(1, host.startCalls)
        assertEquals(host.startResult, host.runTimeMillis)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertTrue(host.logs.isEmpty())
        assertTrue(host.toasts.isEmpty())
        assertEquals(0, cancellations)
        assertTrue(machine.requestStop().await())
        assertEquals(1, host.stopCalls)
        assertEquals(0, cancellations)
        assertEquals(RunState.STOPPED, machine.runState.value)
    }

    @Test
    fun `a vpn preparation exception releases the lock for a successful retry`() = runTest {
        val host = FakeHost(backgroundScope)
        var preparationCalls = 0
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) = callback(true)

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                preparationCalls++
                if (preparationCalls == 1) {
                    throw IllegalStateException("permission activity unavailable")
                }
                callback(true)
            }

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) = Unit
        }
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())

        assertFalse(machine.requestStart().await())
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
        assertEquals(0, host.startCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(1, host.logs.count { it.contains("permission activity unavailable") })
        val failedToken = machine.captureRequestToken()

        assertTrue(machine.requestStart().await())

        assertEquals(2, preparationCalls)
        assertEquals(1, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertEquals(host.startResult, host.runTimeMillis)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertTrue(machine.captureRequestToken().running)
        assertFalse(failedToken == machine.captureRequestToken())
    }

    @Test
    fun `a vpn callback followed by a bridge exception retires the failed start and allows retry`() = runTest {
        val host = FakeHost(backgroundScope)
        var preparationCalls = 0
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) = callback(true)

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                preparationCalls++
                if (preparationCalls == 1) {
                    callback(true)
                    throw IllegalStateException("permission bridge failed after result")
                }
                callback(true)
            }

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) = Unit
        }
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())

        assertFalse(machine.requestStart().await())
        val failedToken = machine.captureRequestToken()
        assertFalse(failedToken.running)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(0, host.startCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(
            1,
            host.logs.count { it.contains("permission bridge failed after result") },
        )

        assertTrue(machine.requestStart().await())
        assertEquals(2, preparationCalls)
        assertEquals(1, host.startCalls)
        assertEquals(host.startResult, host.runTimeMillis)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertTrue(machine.captureRequestToken().running)
        assertFalse(failedToken == machine.captureRequestToken())
        assertTrue(machine.requestStop().await())
        assertEquals(0L, machine.refresh())
        assertTrue(host.logs.single().contains("permission bridge failed after result"))
    }

    @Test
    fun `a failed vpn preparation cancels once and ignores a late grant`() = runTest {
        val host = FakeHost(backgroundScope)
        var retainedCallback: ((Boolean) -> Unit)? = null
        var cancellations = 0
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) = callback(true)

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                retainedCallback = callback
                throw IllegalStateException("permission launch failed")
            }

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) {
                cancellations++
            }
        }
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())

        assertFalse(machine.requestStart().await())
        assertTrue(machine.requestStop().await())
        // Cancellation unwinding owns the one cleanup; a later stop must not cancel it again.
        assertEquals(1, cancellations)
        val stoppedToken = machine.captureRequestToken()

        retainedCallback!!(true)
        testScheduler.runCurrent()

        assertEquals(stoppedToken, machine.captureRequestToken())
        assertFalse(stoppedToken.running)
        assertEquals(0, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(1, host.logs.count { it.contains("permission launch failed") })
    }

    @Test
    fun `a repeated vpn permission result cannot replace the first decision`() = runTest {
        // Model a duplicated platform result before the suspended start gets to resume.
        for (firstGranted in listOf(false, true)) {
            val host = FakeHost(backgroundScope)
            var retainedCallback: ((Boolean) -> Unit)? = null
            var cancellations = 0
            host.app = object : AppGateway {
                override fun requestNotificationPermission(callback: (Boolean) -> Unit) = callback(true)

                override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                    retainedCallback = callback
                }

                override fun cancelVpnPreparation(callback: (Boolean) -> Unit) {
                    cancellations++
                }
            }
            val machine = ServiceStateMachine(host)
            machine.syncSharedState(configuredState())
            val start = machine.requestStart()
            testScheduler.runCurrent()
            assertFalse(start.isCompleted)

            val deliverVpnResult = retainedCallback
                ?: error("VPN preparation callback was not retained")
            deliverVpnResult(firstGranted)
            deliverVpnResult(!firstGranted)
            testScheduler.runCurrent()

            assertEquals(firstGranted, start.await())
            assertEquals(if (firstGranted) 1 else 0, host.startCalls)
            assertEquals(firstGranted, machine.captureRequestToken().running)
            assertEquals(
                if (firstGranted) RunState.STARTED else RunState.STOPPED,
                machine.runState.value,
            )
            assertEquals(if (firstGranted) host.startResult else 0L, host.runTimeMillis)
            assertTrue(host.logs.isEmpty())

            // A completed decision must also have released its cancellation ownership.
            assertTrue(machine.requestStop().await())
            assertEquals(0, cancellations)
            assertEquals(if (firstGranted) 1 else 0, host.stopCalls)
            assertEquals(RunState.STOPPED, machine.runState.value)
        }
    }

    @Test
    fun `concurrent vpn permission results resume one start decision`() = runTest {
        val host = FakeHost(backgroundScope)
        var retainedCallback: ((Boolean) -> Unit)? = null
        var cancellations = 0
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) = callback(true)

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                retainedCallback = callback
            }

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) {
                cancellations++
            }
        }
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val start = machine.requestStart()
        testScheduler.runCurrent()
        assertFalse(start.isCompleted)
        val deliver = retainedCallback ?: error("VPN preparation callback was not retained")
        val ready = java.util.concurrent.CountDownLatch(2)
        val release = java.util.concurrent.CountDownLatch(1)
        val workers = java.util.concurrent.Executors.newFixedThreadPool(2)
        try {
            val deliveries = listOf(true, false).map { granted ->
                workers.submit {
                    ready.countDown()
                    check(release.await(5, java.util.concurrent.TimeUnit.SECONDS))
                    deliver(granted)
                }
            }
            assertTrue(ready.await(5, java.util.concurrent.TimeUnit.SECONDS))
            release.countDown()
            deliveries.forEach { it.get(5, java.util.concurrent.TimeUnit.SECONDS) }
        } finally {
            release.countDown()
            workers.shutdownNow()
            assertTrue(workers.awaitTermination(5, java.util.concurrent.TimeUnit.SECONDS))
        }

        val granted = start.await()
        testScheduler.runCurrent()
        assertEquals(if (granted) 1 else 0, host.startCalls)
        assertEquals(granted, machine.captureRequestToken().running)
        assertEquals(if (granted) RunState.STARTED else RunState.STOPPED, machine.runState.value)
        assertEquals(if (granted) host.startResult else 0L, host.runTimeMillis)
        assertEquals(0, cancellations)
        assertTrue(host.logs.isEmpty())
        assertTrue(machine.requestStop().await())
        assertEquals(if (granted) 1 else 0, host.stopCalls)
    }

    @Test
    fun `a stop supersedes a granted vpn result before start resumes`() = runTest {
        val host = FakeHost(backgroundScope)
        var retainedCallback: ((Boolean) -> Unit)? = null
        var cancellations = 0
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) = callback(true)

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                retainedCallback = callback
            }

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) {
                cancellations++
            }
        }
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val start = machine.requestStart()
        testScheduler.runCurrent()
        assertFalse(start.isCompleted)

        // The result resumes the continuation, but the newer stop token wins before it runs.
        val deliverVpnResult = retainedCallback
            ?: error("VPN preparation callback was not retained")
        deliverVpnResult(true)
        assertFalse(start.isCompleted)
        val stop = machine.requestStop()
        val stoppedToken = machine.captureRequestToken()
        testScheduler.runCurrent()

        assertFalse(start.await())
        assertTrue(stop.await())
        assertEquals(stoppedToken, machine.captureRequestToken())
        assertFalse(stoppedToken.running)
        assertEquals(0, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertEquals(0, cancellations)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertTrue(host.logs.isEmpty())
    }

    @Test
    fun `refresh waits for an in flight start before observing runtime`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val startEntered = CompletableDeferred<Unit>()
        val releaseStart = CompletableDeferred<Unit>()
        host.beforeStartService = {
            startEntered.complete(Unit)
            releaseStart.await()
        }

        val start = machine.requestStart()
        startEntered.await()
        val startedToken = machine.captureRequestToken()
        assertEquals(RunState.STARTING, machine.runState.value)
        assertEquals(0L, host.runTimeMillis)

        val refresh = async { machine.refresh() }
        testScheduler.runCurrent()
        assertFalse(start.isCompleted)
        assertFalse(refresh.isCompleted)
        assertEquals(RunState.STARTING, machine.runState.value)
        assertEquals(startedToken, machine.captureRequestToken())

        releaseStart.complete(Unit)
        assertTrue(start.await())
        assertEquals(host.startResult, refresh.await())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(host.startResult, host.runTimeMillis)
        assertEquals(startedToken, machine.captureRequestToken())
        assertTrue(startedToken.running)
        assertEquals(1, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertTrue(host.logs.isEmpty())
        assertTrue(machine.requestStop().await())
    }

    @Test
    fun `cancelling a queued refresh does not cancel the active start or block later observers`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val startEntered = CompletableDeferred<Unit>()
        val releaseStart = CompletableDeferred<Unit>()
        host.beforeStartService = {
            startEntered.complete(Unit)
            releaseStart.await()
        }

        val start = machine.requestStart()
        startEntered.await()
        val token = machine.captureRequestToken()
        val cancelledRefresh = async { machine.refresh() }
        testScheduler.runCurrent()
        assertFalse(cancelledRefresh.isCompleted)
        cancelledRefresh.cancel()
        cancelledRefresh.join()
        assertTrue(cancelledRefresh.isCancelled)
        assertFalse(start.isCompleted)
        assertEquals(RunState.STARTING, machine.runState.value)
        assertEquals(token, machine.captureRequestToken())

        val survivingRefresh = async { machine.refresh() }
        testScheduler.runCurrent()
        assertFalse(survivingRefresh.isCompleted)
        releaseStart.complete(Unit)
        assertTrue(start.await())
        assertEquals(host.startResult, survivingRefresh.await())
        assertEquals(host.startResult, machine.refresh())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(token, machine.captureRequestToken())
        assertEquals(1, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertTrue(host.logs.isEmpty())
        assertTrue(machine.requestStop().await())
        assertEquals(0L, machine.refresh())
        assertEquals(1, host.stopCalls)
    }

    @Test
    fun `cancelling a queued service loss leaves the active start and later loss handling intact`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val startEntered = CompletableDeferred<Unit>()
        val releaseStart = CompletableDeferred<Unit>()
        host.beforeStartService = {
            startEntered.complete(Unit)
            releaseStart.await()
        }

        val start = machine.requestStart()
        startEntered.await()
        val token = machine.captureRequestToken()
        val cancelledLoss = launch { machine.handleServiceLost(token) }
        testScheduler.runCurrent()
        assertFalse(cancelledLoss.isCompleted)
        cancelledLoss.cancel()
        cancelledLoss.join()
        assertTrue(cancelledLoss.isCancelled)
        assertFalse(start.isCompleted)
        assertEquals(RunState.STARTING, machine.runState.value)
        assertEquals(token, machine.captureRequestToken())

        releaseStart.complete(Unit)
        assertTrue(start.await())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(token, machine.captureRequestToken())
        assertEquals(host.startResult, machine.refresh())

        // A later genuine service loss must still acquire the lock and retire this intent.
        host.runTimeMillis = 0L
        machine.handleServiceLost(token)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
        assertEquals(1, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertTrue(machine.requestStart().await())
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertTrue(host.logs.isEmpty())
    }

    @Test
    fun `cancelling the start result does not cancel the host owned transition`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val startEntered = CompletableDeferred<Unit>()
        val releaseStart = CompletableDeferred<Unit>()
        host.beforeStartService = {
            startEntered.complete(Unit)
            releaseStart.await()
        }

        val result = machine.requestStart()
        startEntered.await()
        val token = machine.captureRequestToken()
        result.cancel()
        result.join()
        assertTrue(result.isCancelled)
        assertEquals(RunState.STARTING, machine.runState.value)
        assertEquals(token, machine.captureRequestToken())
        assertTrue(token.running)

        // The returned result is not the Job launched in host.scope. Cancelling
        // that observation handle must not silently become a stop request.
        releaseStart.complete(Unit)
        testScheduler.runCurrent()
        assertTrue(result.isCancelled)
        assertEquals(host.startResult, machine.refresh())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(token, machine.captureRequestToken())
        assertEquals(1, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertTrue(host.logs.isEmpty())
        assertTrue(machine.requestStop().await())
        assertEquals(0L, machine.refresh())
        assertEquals(1, host.stopCalls)
    }

    @Test
    fun `cancelling a start result leaves vpn consent owned by the host until explicit stop`() = runTest {
        val host = FakeHost(backgroundScope)
        var consent: ((Boolean) -> Unit)? = null
        var cancellations = 0
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) = callback(true)
            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
                consent = callback
            }
            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) {
                assertTrue(consent === callback)
                cancellations++
            }
        }
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val start = machine.requestStart()
        val runningToken = machine.captureRequestToken()
        testScheduler.runCurrent()
        val lateGrant = consent ?: error("VPN consent was not requested")
        assertFalse(start.isCompleted)

        start.cancel()
        testScheduler.runCurrent()
        assertTrue(start.isCancelled)
        assertEquals(0, cancellations)
        assertEquals(runningToken, machine.captureRequestToken())
        assertTrue(runningToken.running)
        assertEquals(0, host.startCalls)

        // Cancelling the observation handle is not an implicit stop. The explicit stop
        // must still find and release the pending host-owned preparation exactly once.
        assertTrue(machine.requestStop().await())
        testScheduler.runCurrent()
        val stoppedToken = machine.captureRequestToken()
        assertFalse(stoppedToken.running)
        assertEquals(1, cancellations)
        assertEquals(RunState.STOPPED, machine.runState.value)
        lateGrant(true)
        testScheduler.runCurrent()
        assertEquals(stoppedToken, machine.captureRequestToken())
        assertEquals(0, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertTrue(start.isCancelled)
        assertTrue(host.logs.isEmpty())
        assertTrue(host.toasts.isEmpty())

        // The abandoned consent must also release the preparation lock for a retry.
        host.app = null
        assertTrue(machine.requestStart().await())
        assertEquals(1, host.startCalls)
        assertTrue(machine.requestStop().await())
        assertEquals(1, host.stopCalls)
    }

    @Test
    fun `cancelling the stop result does not abandon the host owned shutdown`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val startedAt = host.runTimeMillis
        val stopEntered = CompletableDeferred<Unit>()
        val releaseStop = CompletableDeferred<Unit>()
        host.beforeStopService = {
            stopEntered.complete(Unit)
            releaseStop.await()
        }

        val result = machine.requestStop()
        stopEntered.await()
        val token = machine.captureRequestToken()
        result.cancel()
        result.join()
        assertTrue(result.isCancelled)
        assertFalse(token.running)
        assertEquals(token, machine.captureRequestToken())
        assertEquals(RunState.STOPPING, machine.runState.value)
        assertEquals(startedAt, host.runTimeMillis)

        // The observation handle does not own the shutdown coroutine. Losing
        // its waiter must not leave the service running or the lock occupied.
        releaseStop.complete(Unit)
        testScheduler.runCurrent()
        assertTrue(result.isCancelled)
        assertEquals(0L, machine.refresh())
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(token, machine.captureRequestToken())
        assertEquals(1, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertTrue(host.logs.isEmpty())

        host.beforeStopService = null
        assertTrue(machine.requestStart().await())
        assertEquals(host.startResult, machine.refresh())
        assertTrue(machine.requestStop().await())
        assertEquals(0L, machine.refresh())
        assertEquals(2, host.startCalls)
        assertEquals(2, host.stopCalls)
        assertTrue(host.logs.isEmpty())
    }

    @Test
    fun `refresh waits for an in flight stop before observing runtime`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val startedAt = host.runTimeMillis
        val stopEntered = CompletableDeferred<Unit>()
        val releaseStop = CompletableDeferred<Unit>()
        host.beforeStopService = {
            stopEntered.complete(Unit)
            releaseStop.await()
        }

        val stop = machine.requestStop()
        stopEntered.await()
        val stoppedToken = machine.captureRequestToken()
        assertEquals(RunState.STOPPING, machine.runState.value)
        assertEquals(startedAt, host.runTimeMillis)

        val refresh = async { machine.refresh() }
        testScheduler.runCurrent()
        assertFalse(stop.isCompleted)
        assertFalse(refresh.isCompleted)
        assertEquals(RunState.STOPPING, machine.runState.value)
        assertEquals(stoppedToken, machine.captureRequestToken())

        releaseStop.complete(Unit)
        assertTrue(stop.await())
        assertEquals(0L, refresh.await())
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(stoppedToken, machine.captureRequestToken())
        assertFalse(stoppedToken.running)
        assertEquals(1, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertTrue(host.logs.isEmpty())
    }

    @Test
    fun `cancelling a queued refresh leaves a failed shutdown retryable`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val startedAt = host.runTimeMillis
        val shutdownEntered = CompletableDeferred<Unit>()
        val releaseFailure = CompletableDeferred<Unit>()
        host.beforeStopService = {
            shutdownEntered.complete(Unit)
            releaseFailure.await()
            throw IllegalStateException("shutdown failed after observer cancellation")
        }

        val stop = machine.requestStop()
        shutdownEntered.await()
        val stoppedToken = machine.captureRequestToken()
        val refresh = async { machine.refresh() }
        testScheduler.runCurrent()
        assertFalse(refresh.isCompleted)
        refresh.cancel()
        refresh.join()
        assertTrue(refresh.isCancelled)
        assertFalse(stop.isCompleted)
        assertEquals(RunState.STOPPING, machine.runState.value)
        assertEquals(startedAt, host.runTimeMillis)
        assertEquals(stoppedToken, machine.captureRequestToken())

        releaseFailure.complete(Unit)
        assertFalse(stop.await())
        // A cancelled observer must not run its queued state publication after unlock.
        testScheduler.runCurrent()
        assertEquals(RunState.STOPPING, machine.runState.value)
        assertEquals(startedAt, host.runTimeMillis)
        assertEquals(stoppedToken, machine.captureRequestToken())
        assertFalse(stoppedToken.running)
        assertEquals(1, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("shutdown failed after observer cancellation"))

        // The cancelled mutex waiter must not obstruct the next host-owned transition.
        host.beforeStopService = null
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.stopCalls)
        assertEquals(0L, machine.refresh())
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(1, host.logs.size)
    }

    @Test
    fun `a queued refresh observes surviving runtime after shutdown fails`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val startedAt = host.runTimeMillis
        val shutdownEntered = CompletableDeferred<Unit>()
        val releaseFailure = CompletableDeferred<Unit>()
        host.beforeStopService = {
            shutdownEntered.complete(Unit)
            releaseFailure.await()
            throw IllegalStateException("shutdown failed with a queued observer")
        }

        val stop = machine.requestStop()
        shutdownEntered.await()
        val stoppedToken = machine.captureRequestToken()
        val refresh = async { machine.refresh() }
        testScheduler.runCurrent()
        assertFalse(refresh.isCompleted)
        assertEquals(RunState.STOPPING, machine.runState.value)
        assertEquals(1, host.stopCalls)

        releaseFailure.complete(Unit)
        assertFalse(stop.await())
        // Refresh observes actual runtime, not requested intent, and does not retry shutdown.
        assertEquals(startedAt, refresh.await())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(startedAt, host.runTimeMillis)
        assertEquals(stoppedToken, machine.captureRequestToken())
        assertFalse(stoppedToken.running)
        assertEquals(1, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("shutdown failed with a queued observer"))

        // The observed STARTED state must not prevent an explicit stop retry.
        host.beforeStopService = null
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.stopCalls)
        assertEquals(0L, machine.refresh())
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
        assertEquals(1, host.logs.size)
    }

    @Test
    fun `a failed stop releases the transition lock for a successful retry`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val startedAt = host.runTimeMillis
        host.beforeStopService = { throw IllegalStateException("stop binder died") }

        val failedStop = machine.requestStop()
        val failedToken = machine.captureRequestToken()
        assertFalse(failedStop.await())
        assertFalse(failedToken.running)
        assertEquals(failedToken, machine.captureRequestToken())
        assertEquals(startedAt, host.runTimeMillis)
        assertEquals(RunState.STOPPING, machine.runState.value)
        assertEquals(1, host.stopCalls)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("stop binder died"))

        host.beforeStopService = null
        val retry = machine.requestStop()
        val retryToken = machine.captureRequestToken()
        assertTrue(retry.await())
        assertFalse(retryToken.running)
        assertFalse(failedToken == retryToken)
        assertEquals(retryToken, machine.captureRequestToken())
        assertEquals(2, host.stopCalls)
        assertEquals(1, host.startCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(1, host.logs.size)
    }

    @Test
    fun `refresh settles a failed stop that already removed runtime without another shutdown`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        host.beforeStopService = {
            host.runTimeMillis = 0L
            throw IllegalStateException("shutdown acknowledgement lost")
        }

        val stop = machine.requestStop()
        val stoppedToken = machine.captureRequestToken()
        assertFalse(stop.await())
        assertFalse(stoppedToken.running)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPING, machine.runState.value)
        assertEquals(1, host.stopCalls)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("shutdown acknowledgement lost"))

        // Observation reconciles state without retrying a shutdown that already took effect.
        assertEquals(0L, machine.refresh())
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(stoppedToken, machine.captureRequestToken())
        assertTrue(machine.requestStop().await())
        assertEquals(1, host.stopCalls)

        host.beforeStopService = null
        assertTrue(machine.requestStart().await())
        assertEquals(2, host.startCalls)
        assertEquals(host.startResult, machine.refresh())
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(1, host.logs.size)
    }

    @Test
    fun `a queued service loss settles shutdown that removes runtime before failing`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val shutdownEntered = CompletableDeferred<Unit>()
        val releaseFailure = CompletableDeferred<Unit>()
        host.beforeStopService = {
            shutdownEntered.complete(Unit)
            releaseFailure.await()
            host.runTimeMillis = 0L
            throw IllegalStateException("shutdown acknowledgement failed after removal")
        }

        val stop = machine.requestStop()
        shutdownEntered.await()
        val stoppedToken = machine.captureRequestToken()
        val loss = launch { machine.handleServiceLost(stoppedToken) }
        testScheduler.runCurrent()
        assertFalse(loss.isCompleted)
        assertFalse(stop.isCompleted)
        assertEquals(RunState.STOPPING, machine.runState.value)
        assertEquals(host.startResult, host.runTimeMillis)

        releaseFailure.complete(Unit)
        assertFalse(stop.await())
        loss.join()
        // Unlike refresh, loss reconciliation must validate its captured request token.
        // It settles the failed stop without performing another host shutdown.
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(0L, host.runTimeMillis)
        assertFalse(machine.captureRequestToken().running)
        assertEquals(1, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("shutdown acknowledgement failed after removal"))

        host.beforeStopService = null
        assertTrue(machine.requestStart().await())
        assertEquals(host.startResult, machine.refresh())
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.startCalls)
        assertEquals(2, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(1, host.logs.size)
    }

    @Test
    fun `cancelling queued service loss requires fresh reconciliation after partial shutdown failure`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val shutdownEntered = CompletableDeferred<Unit>()
        val releaseFailure = CompletableDeferred<Unit>()
        host.beforeStopService = {
            shutdownEntered.complete(Unit)
            releaseFailure.await()
            host.runTimeMillis = 0L
            throw IllegalStateException("shutdown acknowledgement lost after cancelled loss")
        }

        val stop = machine.requestStop()
        shutdownEntered.await()
        val stoppedToken = machine.captureRequestToken()
        val loss = launch { machine.handleServiceLost(stoppedToken) }
        testScheduler.runCurrent()
        assertFalse(loss.isCompleted)
        loss.cancel()
        loss.join()
        assertTrue(loss.isCancelled)
        assertFalse(stop.isCompleted)
        assertEquals(RunState.STOPPING, machine.runState.value)
        assertEquals(host.startResult, host.runTimeMillis)

        releaseFailure.complete(Unit)
        assertFalse(stop.await())
        testScheduler.runCurrent()
        // Cancellation removes this mutex waiter: it must not settle state after unlock.
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPING, machine.runState.value)
        assertEquals(stoppedToken, machine.captureRequestToken())
        assertEquals(1, host.stopCalls)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("shutdown acknowledgement lost after cancelled loss"))

        // A fresh token-checked loss can still acquire the lock without another shutdown.
        machine.handleServiceLost(stoppedToken)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
        assertEquals(1, host.stopCalls)
        host.beforeStopService = null
        assertTrue(machine.requestStart().await())
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.startCalls)
        assertEquals(2, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(1, host.logs.size)
    }

    @Test
    fun `a queued stale service loss preserves a newer start awaiting notification consent`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val shutdownEntered = CompletableDeferred<Unit>()
        val releaseFailure = CompletableDeferred<Unit>()
        host.beforeStopService = {
            shutdownEntered.complete(Unit)
            releaseFailure.await()
            host.runTimeMillis = 0L
            throw IllegalStateException("old shutdown failed after removal")
        }

        val stop = machine.requestStop()
        shutdownEntered.await()
        val stoppedToken = machine.captureRequestToken()
        val loss = launch { machine.handleServiceLost(stoppedToken) }
        testScheduler.runCurrent()
        assertFalse(loss.isCompleted)

        var notificationConsent: ((Boolean) -> Unit)? = null
        host.app = object : AppGateway {
            override fun requestNotificationPermission(callback: (Boolean) -> Unit) {
                notificationConsent = callback
            }

            override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) = callback(true)

            override fun cancelVpnPreparation(callback: (Boolean) -> Unit) = Unit
        }
        val restart = machine.requestStart()
        val restartToken = machine.captureRequestToken()
        assertTrue(restartToken.running)
        assertFalse(stoppedToken == restartToken)
        assertFalse(restart.isCompleted)

        releaseFailure.complete(Unit)
        assertFalse(stop.await())
        loss.join()
        // Runtime is absent, so only token validation protects the unlaunched start.
        assertEquals(0L, host.runTimeMillis)
        assertEquals(restartToken, machine.captureRequestToken())
        assertEquals(RunState.STOPPING, machine.runState.value)
        assertFalse(restart.isCompleted)
        assertEquals(1, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("old shutdown failed after removal"))

        val grant = notificationConsent ?: error("Notification consent was not retained")
        grant(true)
        assertTrue(restart.await())
        assertEquals(restartToken, machine.captureRequestToken())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(host.startResult, host.runTimeMillis)
        assertEquals(2, host.startCalls)
        host.beforeStopService = null
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(1, host.logs.size)
    }

    @Test
    fun `service loss settles a failed shutdown only after runtime disappears`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        host.beforeStopService = { throw IllegalStateException("shutdown acknowledgement lost") }

        assertFalse(machine.requestStop().await())
        val stoppedToken = machine.captureRequestToken()
        assertFalse(stoppedToken.running)
        assertEquals(RunState.STOPPING, machine.runState.value)
        assertEquals(host.startResult, host.runTimeMillis)

        // A loss notification is not sufficient while the host still reports runtime.
        machine.handleServiceLost(stoppedToken)
        assertEquals(RunState.STOPPING, machine.runState.value)
        assertEquals(stoppedToken, machine.captureRequestToken())
        assertEquals(1, host.stopCalls)

        // Once the service actually disappears, loss handling settles the failed stop
        // without retrying the failing shutdown operation or needing refresh().
        host.runTimeMillis = 0L
        machine.handleServiceLost(stoppedToken)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
        assertEquals(1, host.stopCalls)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("shutdown acknowledgement lost"))

        host.beforeStopService = null
        assertTrue(machine.requestStart().await())
        assertEquals(2, host.startCalls)
        assertEquals(host.startResult, machine.refresh())
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(1, host.logs.size)
    }

    @Test
    fun `a queued stop superseded before execution never touches the running service`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val startedAt = host.runTimeMillis

        val obsoleteStop = machine.requestStop()
        val obsoleteToken = machine.captureRequestToken()
        val latestStart = machine.requestStart()
        val latestToken = machine.captureRequestToken()

        assertFalse(obsoleteToken.running)
        assertTrue(latestToken.running)
        assertFalse(obsoleteToken == latestToken)
        assertFalse(obsoleteStop.await())
        assertTrue(latestStart.await())
        assertEquals(latestToken, machine.captureRequestToken())
        assertEquals(1, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertEquals(startedAt, host.runTimeMillis)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertTrue(host.logs.isEmpty())

        assertTrue(machine.requestStop().await())
        assertEquals(1, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
    }

    @Test
    fun `a newer stop during shutdown shares cleanup without reviving the stale result`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val shutdownEntered = CompletableDeferred<Unit>()
        val releaseShutdown = CompletableDeferred<Unit>()
        host.beforeStopService = {
            shutdownEntered.complete(Unit)
            releaseShutdown.await()
        }

        val obsoleteStop = machine.requestStop()
        shutdownEntered.await()
        val obsoleteToken = machine.captureRequestToken()
        assertEquals(RunState.STOPPING, machine.runState.value)
        assertEquals(1, host.stopCalls)

        val currentStop = machine.requestStop()
        val currentToken = machine.captureRequestToken()
        testScheduler.runCurrent()
        assertFalse(currentStop.isCompleted)
        assertFalse(obsoleteStop.isCompleted)
        assertFalse(obsoleteToken == currentToken)
        assertFalse(currentToken.running)
        assertEquals(1, host.stopCalls)

        releaseShutdown.complete(Unit)
        assertFalse(obsoleteStop.await())
        assertTrue(currentStop.await())
        assertEquals(currentToken, machine.captureRequestToken())
        assertEquals(1, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertTrue(host.logs.isEmpty())

        // The serialized no-op stop must also release the lock for a later start.
        assertTrue(machine.requestStart().await())
        assertEquals(2, host.startCalls)
        assertEquals(RunState.STARTED, machine.runState.value)
        host.beforeStopService = null
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.stopCalls)
        assertEquals(RunState.STOPPED, machine.runState.value)
    }

    @Test
    fun `a queued newer stop retries shutdown after the stale stop fails`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val shutdownEntered = CompletableDeferred<Unit>()
        val releaseFailure = CompletableDeferred<Unit>()
        val shutdownStates = mutableListOf<RunState>()
        host.beforeStopService = {
            shutdownStates += machine.runState.value
            if (host.stopCalls == 1) {
                shutdownEntered.complete(Unit)
                releaseFailure.await()
                throw IllegalStateException("obsolete shutdown failed before runtime removal")
            }
        }

        val obsoleteStop = machine.requestStop()
        shutdownEntered.await()
        val obsoleteToken = machine.captureRequestToken()
        val currentStop = machine.requestStop()
        val currentToken = machine.captureRequestToken()
        testScheduler.runCurrent()
        assertFalse(obsoleteStop.isCompleted)
        assertFalse(currentStop.isCompleted)
        assertFalse(obsoleteToken == currentToken)
        assertFalse(currentToken.running)
        assertEquals(1, host.stopCalls)
        assertEquals(host.startResult, host.runTimeMillis)

        releaseFailure.complete(Unit)
        assertFalse(obsoleteStop.await())
        assertTrue(currentStop.await())
        assertEquals(currentToken, machine.captureRequestToken())
        assertEquals(listOf(RunState.STOPPING, RunState.STOPPING), shutdownStates)
        assertEquals(2, host.stopCalls)
        assertEquals(1, host.startCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("obsolete shutdown failed before runtime removal"))

        host.beforeStopService = null
        assertTrue(machine.requestStart().await())
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.startCalls)
        assertEquals(3, host.stopCalls)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(1, host.logs.size)
    }

    @Test
    fun `cancelling a queued stop result still retries a failed older shutdown`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val shutdownEntered = CompletableDeferred<Unit>()
        val releaseFailure = CompletableDeferred<Unit>()
        host.beforeStopService = {
            if (host.stopCalls == 1) {
                shutdownEntered.complete(Unit)
                releaseFailure.await()
                throw IllegalStateException("older shutdown failed with cancelled successor observer")
            }
        }

        val olderStop = machine.requestStop()
        shutdownEntered.await()
        val queuedStop = machine.requestStop()
        val queuedToken = machine.captureRequestToken()
        testScheduler.runCurrent()
        assertFalse(queuedStop.isCompleted)
        assertEquals(1, host.stopCalls)
        queuedStop.cancel()
        queuedStop.join()
        assertTrue(queuedStop.isCancelled)
        assertEquals(queuedToken, machine.captureRequestToken())
        assertFalse(queuedToken.running)

        // Cancelling the observer while its transition waits for the mutex
        // must not remove the newest stop intent or suppress its cleanup retry.
        releaseFailure.complete(Unit)
        assertFalse(olderStop.await())
        testScheduler.runCurrent()
        assertTrue(queuedStop.isCancelled)
        assertEquals(2, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(queuedToken, machine.captureRequestToken())
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("older shutdown failed with cancelled successor observer"))

        host.beforeStopService = null
        assertTrue(machine.requestStart().await())
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.startCalls)
        assertEquals(3, host.stopCalls)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(1, host.logs.size)
    }

    @Test
    fun `a newer start overtakes a stop inside the service call`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        var restart: kotlinx.coroutines.Deferred<Boolean>? = null
        host.beforeStopService = {
            host.beforeStopService = null
            restart = machine.requestStart()
        }

        // The old stop may finish its service call, but cannot claim the newer intent.
        assertFalse(machine.requestStop().await())
        val newerStart = restart ?: error("Stop did not enqueue the newer start")
        val runningToken = machine.captureRequestToken()
        assertTrue(runningToken.running)
        assertTrue(newerStart.await())
        assertEquals(runningToken, machine.captureRequestToken())
        assertEquals(2, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertEquals(host.startResult, host.runTimeMillis)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertTrue(host.logs.isEmpty())

        // Both transition directions must remain usable after the overtaken stop.
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
    }

    @Test
    fun `a stale stop failure lets the newer start adopt the surviving service`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val startedAt = host.runTimeMillis
        var restart: kotlinx.coroutines.Deferred<Boolean>? = null
        host.beforeStopService = {
            host.beforeStopService = null
            restart = machine.requestStart()
            throw IllegalStateException("obsolete stop failed")
        }

        val obsoleteStop = machine.requestStop()
        val obsoleteToken = machine.captureRequestToken()
        assertFalse(obsoleteStop.await())
        val currentStart = restart ?: error("Failed stop did not enqueue its successor")
        val currentToken = machine.captureRequestToken()
        assertFalse(obsoleteToken.running)
        assertTrue(currentToken.running)
        assertTrue(currentStart.await())
        assertEquals(currentToken, machine.captureRequestToken())
        // The failed stop never cleared the service run time. Adoption must not bind again.
        assertEquals(1, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertEquals(startedAt, host.runTimeMillis)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("obsolete stop failed"))

        assertTrue(machine.requestStop().await())
        assertEquals(2, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
    }

    @Test
    fun `a stale stop failure after runtime removal lets the newer start rebind`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        var restart: kotlinx.coroutines.Deferred<Boolean>? = null
        host.beforeStopService = {
            host.beforeStopService = null
            // Shutdown can remove the service before its remaining work throws.
            host.runTimeMillis = 0L
            restart = machine.requestStart()
            throw IllegalStateException("stop failed after runtime removal")
        }

        val obsoleteStop = machine.requestStop()
        val obsoleteToken = machine.captureRequestToken()
        assertFalse(obsoleteStop.await())
        val currentStart = restart ?: error("Failed shutdown did not enqueue its successor")
        val currentToken = machine.captureRequestToken()
        assertFalse(obsoleteToken.running)
        assertTrue(currentToken.running)
        assertTrue(currentStart.await())
        assertEquals(currentToken, machine.captureRequestToken())
        // Unlike a surviving runtime, a removed one must be bound again.
        assertEquals(2, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertEquals(host.startResult, machine.refresh())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("stop failed after runtime removal"))

        assertTrue(machine.requestStop().await())
        assertEquals(2, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
        assertEquals(1, host.logs.size)
    }

    @Test
    fun `a failed service start releases both locks for a successful retry`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        host.beforeStartService = { throw IllegalStateException("first bind failed") }

        val failedStart = machine.requestStart()
        val failedToken = machine.captureRequestToken()
        assertFalse(failedStart.await())
        assertTrue(failedToken.running)
        assertFalse(machine.captureRequestToken().running)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(1, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("first bind failed"))

        host.beforeStartService = null
        val retry = machine.requestStart()
        val retryToken = machine.captureRequestToken()
        assertTrue(retryToken.running)
        assertFalse(failedToken == retryToken)
        assertTrue(retry.await())
        assertEquals(retryToken, machine.captureRequestToken())
        assertEquals(2, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertEquals(host.startResult, host.runTimeMillis)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(1, host.logs.size)

        assertTrue(machine.requestStop().await())
        assertEquals(1, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
    }

    @Test
    fun `a stale start failure preserves a newer start and releases both locks`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        var restart: kotlinx.coroutines.Deferred<Boolean>? = null
        host.beforeStartService = {
            host.beforeStartService = null
            restart = machine.requestStart()
            throw IllegalStateException("obsolete bind failed")
        }

        val obsoleteStart = machine.requestStart()
        val obsoleteToken = machine.captureRequestToken()
        assertFalse(obsoleteStart.await())
        val currentStart = restart ?: error("Failed start did not enqueue its successor")
        val currentToken = machine.captureRequestToken()
        assertFalse(obsoleteToken == currentToken)
        assertTrue(currentToken.running)
        assertTrue(currentStart.await())
        assertEquals(currentToken, machine.captureRequestToken())
        assertEquals(2, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertEquals(host.startResult, host.runTimeMillis)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("obsolete bind failed"))

        assertTrue(machine.requestStop().await())
        assertEquals(1, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
    }

    @Test
    fun `a stale bind failure after publication preserves runtime for its newer start`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        var restart: kotlinx.coroutines.Deferred<Boolean>? = null
        host.beforeStartService = {
            host.beforeStartService = null
            host.runTimeMillis = host.startResult
            restart = machine.requestStart()
            throw IllegalStateException("obsolete bind failed after publication")
        }

        val obsoleteStart = machine.requestStart()
        val obsoleteToken = machine.captureRequestToken()
        assertFalse(obsoleteStart.await())
        val currentStart = restart ?: error("Partial bind did not enqueue its successor")
        val currentToken = machine.captureRequestToken()
        assertFalse(obsoleteToken == currentToken)
        assertTrue(currentToken.running)
        assertTrue(currentStart.await())
        assertEquals(currentToken, machine.captureRequestToken())
        // Unlike a current failed bind, a stale failure must not tear down the runtime
        // that the newer request can adopt, nor bind the same service a second time.
        assertEquals(1, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertEquals(host.startResult, machine.refresh())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("obsolete bind failed after publication"))

        assertTrue(machine.requestStop().await())
        assertEquals(1, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
        assertEquals(1, host.logs.size)
    }

    @Test
    fun `a start failure after runtime publication cleans up the partial service`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        host.beforeStartService = {
            // Simulate a bind that makes the service visible before reporting failure.
            host.runTimeMillis = host.startResult
            throw IllegalStateException("bind failed after publication")
        }
        val stopStates = mutableListOf<RunState>()
        host.beforeStopService = { stopStates += machine.runState.value }

        assertFalse(machine.requestStart().await())
        assertEquals(1, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertEquals(listOf(RunState.STOPPING), stopStates)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("bind failed after publication"))

        // The failure path must release both preparation and transition locks.
        host.beforeStartService = null
        assertTrue(machine.requestStart().await())
        assertEquals(2, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertEquals(host.startResult, machine.refresh())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.stopCalls)
        assertEquals(listOf(RunState.STOPPING, RunState.STOPPING), stopStates)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(1, host.logs.size)
    }

    @Test
    fun `cancelling a failed start result does not abandon partial runtime cleanup`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val cleanupEntered = CompletableDeferred<Unit>()
        val finishCleanup = CompletableDeferred<Unit>()
        val cleanupFinished = CompletableDeferred<Unit>()
        host.beforeStartService = {
            host.runTimeMillis = host.startResult
            throw IllegalStateException("partial bind requires cleanup")
        }
        host.beforeStopService = {
            assertEquals(RunState.STOPPING, machine.runState.value)
            cleanupEntered.complete(Unit)
            finishCleanup.await()
            host.runTimeMillis = 0L
            cleanupFinished.complete(Unit)
        }

        val result = machine.requestStart()
        cleanupEntered.await()
        val retiredToken = machine.captureRequestToken()
        assertFalse(retiredToken.running)
        assertFalse(result.isCompleted)
        result.cancel()
        assertTrue(result.isCancelled)
        assertEquals(host.startResult, host.runTimeMillis)
        assertEquals(1, host.startCalls)
        assertEquals(1, host.stopCalls)

        finishCleanup.complete(Unit)
        cleanupFinished.await()
        // refresh waits for the cleanup's transition lock to be released.
        assertEquals(0L, machine.refresh())
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(retiredToken, machine.captureRequestToken())
        assertTrue(result.isCancelled)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("partial bind requires cleanup"))

        host.beforeStartService = null
        host.beforeStopService = null
        assertTrue(machine.requestStart().await())
        assertEquals(2, host.startCalls)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(1, host.logs.size)
    }

    @Test
    fun `a stop queued during a suspended runtime mode probe prevents stale adoption`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        assertEquals(1, host.startCalls)

        val probeEntered = CompletableDeferred<Unit>()
        val releaseProbe = CompletableDeferred<Unit>()
        host.beforeVpnServiceActive = {
            host.beforeVpnServiceActive = null
            probeEntered.complete(Unit)
            releaseProbe.await()
        }
        val staleStart = machine.requestStart()
        probeEntered.await()
        val stop = machine.requestStop()
        testScheduler.runCurrent()
        val stopToken = machine.captureRequestToken()
        assertFalse(stopToken.running)
        assertFalse(staleStart.isCompleted)
        assertFalse(stop.isCompleted)
        assertEquals(1, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertEquals(host.startResult, host.runTimeMillis)

        releaseProbe.complete(Unit)
        assertFalse(staleStart.await())
        assertTrue(stop.await())
        assertEquals(stopToken, machine.captureRequestToken())
        assertEquals(1, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertTrue(host.logs.isEmpty())

        host.beforeVpnServiceActive = null
        assertTrue(machine.requestStart().await())
        assertEquals(2, host.startCalls)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
    }

    @Test
    fun `a stop during a mismatched mode probe prevents an obsolete rebind`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        // Request a different mode so the unguarded path would bind again,
        // rather than merely adopting the existing service.
        machine.syncSharedState(configuredState(enable = false))
        val probeEntered = CompletableDeferred<Unit>()
        val releaseProbe = CompletableDeferred<Unit>()
        host.beforeVpnServiceActive = {
            host.beforeVpnServiceActive = null
            probeEntered.complete(Unit)
            releaseProbe.await()
        }
        val obsoleteStart = machine.requestStart()
        probeEntered.await()
        val stop = machine.requestStop()
        val stopToken = machine.captureRequestToken()
        testScheduler.runCurrent()
        assertFalse(obsoleteStart.isCompleted)
        assertFalse(stop.isCompleted)
        assertFalse(stopToken.running)
        assertEquals(1, host.startCalls)
        assertEquals(0, host.stopCalls)

        releaseProbe.complete(Unit)
        assertFalse(obsoleteStart.await())
        assertTrue(stop.await())
        assertEquals(stopToken, machine.captureRequestToken())
        assertEquals(1, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertTrue(host.logs.isEmpty())

        host.vpnServiceActive = false
        assertTrue(machine.requestStart().await())
        assertEquals(2, host.startCalls)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.stopCalls)
        assertEquals(0L, machine.refresh())
    }

    @Test
    fun `a newer start supersedes a suspended successful mode probe without discarding runtime`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val probeEntered = CompletableDeferred<Unit>()
        val finishProbe = CompletableDeferred<Unit>()
        var probes = 0
        host.beforeVpnServiceActive = {
            probes++
            host.beforeVpnServiceActive = null
            probeEntered.complete(Unit)
            finishProbe.await()
        }

        val obsoleteStart = machine.requestStart()
        val obsoleteToken = machine.captureRequestToken()
        probeEntered.await()
        val successor = machine.requestStart()
        val successorToken = machine.captureRequestToken()
        testScheduler.runCurrent()
        assertFalse(obsoleteToken == successorToken)
        assertTrue(successorToken.running)
        assertFalse(obsoleteStart.isCompleted)
        assertFalse(successor.isCompleted)
        assertEquals(1, host.startCalls)
        assertEquals(0, host.stopCalls)

        finishProbe.complete(Unit)
        assertFalse(obsoleteStart.await())
        assertTrue(successor.await())
        assertEquals(successorToken, machine.captureRequestToken())
        assertEquals(1, probes)
        // A newer running intent preserves the existing runtime through stale
        // reconciliation, then adopts it without another bind or shutdown.
        assertEquals(1, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertEquals(host.startResult, machine.refresh())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertTrue(host.logs.isEmpty())

        assertTrue(machine.requestStop().await())
        assertEquals(1, host.stopCalls)
        assertEquals(0L, machine.refresh())
        assertEquals(RunState.STOPPED, machine.runState.value)
    }

    @Test
    fun `cancelling a suspended mode probe result still cleans up a failed probe`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val probeEntered = CompletableDeferred<Unit>()
        val finishProbe = CompletableDeferred<Unit>()
        val cleanupEntered = CompletableDeferred<Unit>()
        val finishCleanup = CompletableDeferred<Unit>()
        host.beforeVpnServiceActive = {
            host.beforeVpnServiceActive = null
            probeEntered.complete(Unit)
            finishProbe.await()
            throw IllegalStateException("cancelled observer mode probe failed")
        }
        host.beforeStopService = {
            cleanupEntered.complete(Unit)
            finishCleanup.await()
        }

        val result = machine.requestStart()
        val probingToken = machine.captureRequestToken()
        probeEntered.await()
        result.cancel()
        testScheduler.runCurrent()
        assertTrue(result.isCancelled)
        assertEquals(probingToken, machine.captureRequestToken())
        assertEquals(host.startResult, host.runTimeMillis)
        assertEquals(0, host.stopCalls)

        // The returned Deferred is only an observer. Its cancellation must not
        // cancel the host-owned probe or its exception-triggered cleanup.
        finishProbe.complete(Unit)
        cleanupEntered.await()
        assertEquals(RunState.STOPPING, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
        assertFalse(probingToken == machine.captureRequestToken())
        assertEquals(1, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertEquals(host.startResult, host.runTimeMillis)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("cancelled observer mode probe failed"))

        finishCleanup.complete(Unit)
        testScheduler.runCurrent()
        assertTrue(result.isCancelled)
        assertEquals(0L, machine.refresh())
        assertEquals(RunState.STOPPED, machine.runState.value)
        host.beforeStopService = null
        assertTrue(machine.requestStart().await())
        assertEquals(2, host.startCalls)
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.stopCalls)
        assertEquals(0L, machine.refresh())
        assertEquals(1, host.logs.size)
    }

    @Test
    fun `runtime lost during a suspended matching mode probe is rebound instead of adopted`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val probeEntered = CompletableDeferred<Unit>()
        val finishProbe = CompletableDeferred<Unit>()
        host.beforeVpnServiceActive = {
            host.beforeVpnServiceActive = null
            probeEntered.complete(Unit)
            finishProbe.await()
        }
        val bindStates = mutableListOf<RunState>()
        host.beforeStartService = { bindStates += machine.runState.value }

        val restart = machine.requestStart()
        val restartToken = machine.captureRequestToken()
        probeEntered.await()
        // Bound-service loss can update the host runtime independently of the
        // transition mutex. A matching mode alone is not evidence of liveness.
        host.runTimeMillis = 0L
        testScheduler.runCurrent()
        assertFalse(restart.isCompleted)
        assertEquals(1, host.startCalls)
        finishProbe.complete(Unit)

        assertTrue(restart.await())
        assertEquals(restartToken, machine.captureRequestToken())
        assertEquals(2, host.startCalls)
        assertEquals(listOf(RunState.STARTING), bindStates)
        assertEquals(0, host.stopCalls)
        assertEquals(host.startResult, machine.refresh())
        assertEquals(RunState.STARTED, machine.runState.value)
        // A delayed loss notification from the vanished runtime cannot settle
        // the replacement while its live runtime is observable.
        machine.handleServiceLost(restartToken)
        assertEquals(restartToken, machine.captureRequestToken())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertTrue(machine.requestStop().await())
        assertEquals(1, host.stopCalls)
        assertEquals(0L, machine.refresh())
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertTrue(host.logs.isEmpty())
    }

    @Test
    fun `a loss notification queued during replacement bind preserves the new runtime`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val probeEntered = CompletableDeferred<Unit>()
        val finishProbe = CompletableDeferred<Unit>()
        host.beforeVpnServiceActive = {
            host.beforeVpnServiceActive = null
            probeEntered.complete(Unit)
            finishProbe.await()
        }
        val replacement = machine.requestStart()
        val replacementToken = machine.captureRequestToken()
        probeEntered.await()
        host.runTimeMillis = 0L
        val bindEntered = CompletableDeferred<Unit>()
        val finishBind = CompletableDeferred<Unit>()
        host.beforeStartService = {
            host.beforeStartService = null
            bindEntered.complete(Unit)
            finishBind.await()
        }
        finishProbe.complete(Unit)
        bindEntered.await()
        assertEquals(RunState.STARTING, machine.runState.value)
        assertEquals(0L, host.runTimeMillis)
        // Observe loss while runtime really is absent, but deliver it only after
        // the in-flight replacement releases the transition mutex.
        val loss = backgroundScope.async { machine.handleServiceLost(replacementToken) }
        testScheduler.runCurrent()
        assertFalse(loss.isCompleted)
        assertFalse(replacement.isCompleted)
        assertEquals(2, host.startCalls)
        assertEquals(0, host.stopCalls)

        finishBind.complete(Unit)
        assertTrue(replacement.await())
        loss.await()
        assertEquals(replacementToken, machine.captureRequestToken())
        assertTrue(replacementToken.running)
        assertEquals(host.startResult, host.runTimeMillis)
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(0, host.stopCalls)
        assertTrue(machine.requestStop().await())
        assertEquals(1, host.stopCalls)
        assertEquals(0L, machine.refresh())
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertTrue(host.logs.isEmpty())
    }

    @Test
    fun `a queued loss cannot retire intent twice after replacement is refused`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val successfulStartTime = host.startResult
        val probeEntered = CompletableDeferred<Unit>()
        val finishProbe = CompletableDeferred<Unit>()
        host.beforeVpnServiceActive = {
            host.beforeVpnServiceActive = null
            probeEntered.complete(Unit)
            finishProbe.await()
        }
        val replacement = machine.requestStart()
        val replacementToken = machine.captureRequestToken()
        probeEntered.await()
        host.runTimeMillis = 0L
        host.startResult = 0L
        val bindEntered = CompletableDeferred<Unit>()
        val finishBind = CompletableDeferred<Unit>()
        host.beforeStartService = {
            host.beforeStartService = null
            bindEntered.complete(Unit)
            finishBind.await()
        }
        finishProbe.complete(Unit)
        bindEntered.await()
        assertEquals(RunState.STARTING, machine.runState.value)
        val lossFinished = CompletableDeferred<Unit>()
        var tokenAfterLoss: RunRequest? = null
        val loss = backgroundScope.launch {
            machine.handleServiceLost(replacementToken)
            // The failed bind retires the request under the transition lock;
            // this delayed loss must leave that retirement intact.
            tokenAfterLoss = machine.captureRequestToken()
            lossFinished.complete(Unit)
        }
        testScheduler.runCurrent()
        assertFalse(loss.isCompleted)
        assertFalse(replacement.isCompleted)
        finishBind.complete(Unit)
        assertFalse(replacement.await())
        lossFinished.await()
        loss.join()
        val stoppedToken = machine.captureRequestToken()
        assertEquals(stoppedToken, tokenAfterLoss)
        assertFalse(stoppedToken.running)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(2, host.startCalls)
        assertEquals(0, host.stopCalls)
        machine.handleServiceLost(replacementToken)
        assertEquals(stoppedToken, machine.captureRequestToken())

        host.startResult = successfulStartTime
        assertTrue(machine.requestStart().await())
        assertEquals(3, host.startCalls)
        assertTrue(machine.requestStop().await())
        assertEquals(1, host.stopCalls)
        assertEquals(0L, machine.refresh())
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertTrue(host.logs.isEmpty())
    }

    @Test
    fun `a refused rebind after runtime loss retires intent and permits a fresh start`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val successfulStartTime = host.startResult
        val probeEntered = CompletableDeferred<Unit>()
        val finishProbe = CompletableDeferred<Unit>()
        host.beforeVpnServiceActive = {
            host.beforeVpnServiceActive = null
            probeEntered.complete(Unit)
            finishProbe.await()
        }
        val restart = machine.requestStart()
        val restartToken = machine.captureRequestToken()
        probeEntered.await()
        host.runTimeMillis = 0L
        host.startResult = 0L
        testScheduler.runCurrent()
        assertFalse(restart.isCompleted)
        finishProbe.complete(Unit)

        // A matching mode cannot adopt the vanished runtime, and a refused
        // replacement cannot leave the running intent or STARTED state behind.
        assertFalse(restart.await())
        assertEquals(2, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        val retiredToken = machine.captureRequestToken()
        assertFalse(retiredToken.running)
        assertFalse(restartToken == retiredToken)
        machine.handleServiceLost(restartToken)
        assertEquals(retiredToken, machine.captureRequestToken())

        host.startResult = successfulStartTime
        assertTrue(machine.requestStart().await())
        val freshToken = machine.captureRequestToken()
        assertTrue(freshToken.running)
        assertFalse(freshToken == restartToken)
        assertEquals(3, host.startCalls)
        assertEquals(successfulStartTime, machine.refresh())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertTrue(machine.requestStop().await())
        assertEquals(1, host.stopCalls)
        assertEquals(0L, machine.refresh())
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertTrue(host.logs.isEmpty())
    }

    @Test
    fun `a failed runtime mode probe retires the request and cleans up the existing service`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        val originalToken = machine.captureRequestToken()
        var probes = 0
        host.beforeVpnServiceActive = {
            probes++
            throw IllegalStateException("runtime mode unavailable")
        }
        val cleanupStates = mutableListOf<RunState>()
        host.beforeStopService = { cleanupStates += machine.runState.value }

        // The failure happens while considering adoption of an existing runtime,
        // before startService is called or STARTING is published for this request.
        assertFalse(machine.requestStart().await())
        assertEquals(1, probes)
        assertEquals(1, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertEquals(listOf(RunState.STOPPING), cleanupStates)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
        assertFalse(originalToken == machine.captureRequestToken())
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("runtime mode unavailable"))

        host.beforeVpnServiceActive = null
        assertTrue(machine.requestStart().await())
        assertEquals(2, host.startCalls)
        assertEquals(host.startResult, machine.refresh())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(1, host.logs.size)
    }

    @Test
    fun `a superseded mode probe failure preserves runtime for the newer start`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        assertTrue(machine.requestStart().await())
        var successor: kotlinx.coroutines.Deferred<Boolean>? = null
        var probes = 0
        host.beforeVpnServiceActive = {
            probes++
            host.beforeVpnServiceActive = null
            successor = machine.requestStart()
            throw IllegalStateException("obsolete runtime mode probe failed")
        }

        val obsoleteStart = machine.requestStart()
        val obsoleteToken = machine.captureRequestToken()
        assertFalse(obsoleteStart.await())
        val currentStart = successor ?: error("Mode probe did not enqueue its successor")
        val currentToken = machine.captureRequestToken()
        assertFalse(obsoleteToken == currentToken)
        assertTrue(currentToken.running)
        assertTrue(currentStart.await())
        assertEquals(currentToken, machine.captureRequestToken())
        assertEquals(1, probes)
        // Unlike a current probe failure, the stale failure must neither stop the
        // adoptable runtime nor force the successor to bind it again.
        assertEquals(1, host.startCalls)
        assertEquals(0, host.stopCalls)
        assertEquals(host.startResult, machine.refresh())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("obsolete runtime mode probe failed"))

        assertTrue(machine.requestStop().await())
        assertEquals(1, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertFalse(machine.captureRequestToken().running)
        assertEquals(1, host.logs.size)
    }

    @Test
    fun `a newer start waits for failed bind cleanup before rebinding`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val cleanupEntered = CompletableDeferred<Unit>()
        val finishCleanup = CompletableDeferred<Unit>()
        host.beforeStartService = {
            host.beforeStartService = null
            host.runTimeMillis = host.startResult
            throw IllegalStateException("partial bind failed before successor")
        }
        host.beforeStopService = {
            assertEquals(RunState.STOPPING, machine.runState.value)
            cleanupEntered.complete(Unit)
            finishCleanup.await()
        }

        val failedStart = machine.requestStart()
        cleanupEntered.await()
        val successor = machine.requestStart()
        val successorToken = machine.captureRequestToken()
        testScheduler.runCurrent()
        assertTrue(successorToken.running)
        assertFalse(successor.isCompleted)
        assertFalse(failedStart.isCompleted)
        assertEquals(1, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertEquals(host.startResult, host.runTimeMillis)

        finishCleanup.complete(Unit)
        assertFalse(failedStart.await())
        assertTrue(successor.await())
        assertEquals(successorToken, machine.captureRequestToken())
        assertEquals(2, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertEquals(host.startResult, machine.refresh())
        assertEquals(RunState.STARTED, machine.runState.value)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("partial bind failed before successor"))

        host.beforeStopService = null
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
    }

    @Test
    fun `an explicit stop queued during failed bind cleanup shares that cleanup`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        val cleanupEntered = CompletableDeferred<Unit>()
        val finishCleanup = CompletableDeferred<Unit>()
        host.beforeStartService = {
            host.runTimeMillis = host.startResult
            throw IllegalStateException("partial bind before explicit stop")
        }
        host.beforeStopService = {
            assertEquals(RunState.STOPPING, machine.runState.value)
            cleanupEntered.complete(Unit)
            finishCleanup.await()
        }

        val failedStart = machine.requestStart()
        cleanupEntered.await()
        val explicitStop = machine.requestStop()
        val stopToken = machine.captureRequestToken()
        testScheduler.runCurrent()
        assertFalse(stopToken.running)
        assertFalse(explicitStop.isCompleted)
        assertFalse(failedStart.isCompleted)
        assertEquals(1, host.startCalls)
        assertEquals(1, host.stopCalls)
        assertEquals(host.startResult, host.runTimeMillis)

        finishCleanup.complete(Unit)
        assertFalse(failedStart.await())
        assertTrue(explicitStop.await())
        assertEquals(stopToken, machine.captureRequestToken())
        assertEquals(1, host.stopCalls)
        assertEquals(0L, machine.refresh())
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(1, host.logs.size)
        assertTrue(host.logs.single().contains("partial bind before explicit stop"))

        host.beforeStartService = null
        host.beforeStopService = null
        assertTrue(machine.requestStart().await())
        assertEquals(2, host.startCalls)
        assertTrue(machine.requestStop().await())
        assertEquals(2, host.stopCalls)
        assertEquals(0L, host.runTimeMillis)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(1, host.logs.size)
    }

    @Test
    fun `a start request that throws is logged and rolled back`() = runTest {
        val host = FakeHost(backgroundScope)
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(configuredState())
        host.beforeStartService = { throw IllegalStateException("binder died") }

        assertFalse(machine.requestStart().await())
        assertTrue(host.logs.any { it.contains("binder died") })
        assertFalse(machine.captureRequestToken().running)
    }
}
