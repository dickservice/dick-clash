package host

import com.follow.clash.common.AccessControlMode
import com.follow.clash.service.ServiceConfig
import com.follow.clash.service.VpnService
import com.follow.clash.service.models.AccessControlProps
import com.follow.clash.service.models.VpnOptions
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

object Fixture {
    val next = AtomicInteger(100)
    val closes = ConcurrentHashMap<Int, Int>()
    val starts = CopyOnWriteArrayList<Int>()
    val stopSelf = AtomicInteger()
    val revoked = AtomicInteger()
    @Volatile var modules = false
    @Volatile var active: Int? = null
    @Volatile var rejectEstablish = false
    @Volatile var failNative = false
    @Volatile var gate: Gate? = null
    class Gate {
        val arrived = CountDownLatch(1)
        val resume = CountDownLatch(1)
    }
    fun allocate(): Int = next.incrementAndGet().also { closes[it] = 0 }
    fun close(fd: Int) { closes.compute(fd) { _, n -> (n ?: error("unknown fd")) + 1 } }
    fun pause() {
        val current = gate ?: return
        gate = null
        current.arrived.countDown()
        check(current.resume.await(5, TimeUnit.SECONDS)) { "pause timed out" }
    }
}

/** Compiles the real production VpnService.kt, not a second lifecycle state machine.
 * Android, modules, Core and fd accounting are host boundary doubles, not device evidence. */
class VpnServiceLifecycleTest {
    @Before fun setup() {
        Fixture.closes.clear(); Fixture.starts.clear(); Fixture.active = null
        Fixture.modules = false; Fixture.rejectEstablish = false; Fixture.failNative = false
        Fixture.gate = null; Fixture.stopSelf.set(0); Fixture.revoked.set(0)
        ServiceConfig.vpnOptions = VpnOptions(true, 0, false, false,
            AccessControlProps(false, AccessControlMode.ACCEPT_SELECTED, emptyList(), emptyList()),
            false, false, emptyList(), "system", listOf("198.18.0.0/30"))
    }
    private fun paused(service: VpnService, action: () -> Unit) {
        val gate = Fixture.Gate()
        Fixture.gate = gate
        val failure = AtomicReference<Throwable?>()
        val worker = Thread { try { service.start() } catch (t: Throwable) { failure.set(t) } }
        worker.start()
        try {
            assertTrue("start reached detached fd", gate.arrived.await(5, TimeUnit.SECONDS))
            action()
        } finally {
            gate.resume.countDown()
            worker.join(5000)
        }
        assertFalse("worker completed", worker.isAlive)
        assertTrue("stale start rejected", failure.get() is IllegalStateException)
    }
    private fun assertClean() {
        assertNull(Fixture.active)
        assertFalse(Fixture.modules)
        assertTrue(Fixture.closes.isNotEmpty())
        Fixture.closes.values.forEach { assertEquals("each owned fd closed once", 1, it) }
    }
    @Test fun stopCancelsDetachedStartAndPermitsExplicitRestart() {
        val service = VpnService()
        paused(service) { service.stop(); assertFalse(Fixture.modules); assertNull(Fixture.active) }
        assertTrue(Fixture.starts.isEmpty()); assertClean()
        service.start(); assertEquals(1, Fixture.starts.size); assertTrue(Fixture.modules)
        service.stop(); service.stop(); assertClean()
    }
    @Test fun revokeCancelsDetachedStartAndIsTerminal() {
        val service = VpnService()
        paused(service) { service.onRevoke() }
        assertTrue(Fixture.starts.isEmpty()); assertClean()
        assertEquals(1, Fixture.revoked.get())
        assertThrows(IllegalStateException::class.java) { service.start() }
        assertClean()
    }
    @Test fun destroyCancelsDetachedStartAndIsTerminal() {
        val service = VpnService()
        paused(service) { service.onDestroy() }
        assertTrue(Fixture.starts.isEmpty()); assertClean()
        assertThrows(IllegalStateException::class.java) { service.start() }
        assertClean()
    }
    @Test fun terminalCallbacksCancelReplacementAndClosePreviousTun() {
        listOf<(VpnService) -> Unit>({ it.stop() }, { it.onRevoke() }, { it.onDestroy() }).forEach { end ->
            setup()
            val service = VpnService(); service.start()
            paused(service) { end(service) }
            assertEquals(1, Fixture.starts.size); assertClean()
        }
    }
    @Test fun staleStartCannotTearDownNewerRestart() {
        val service = VpnService()
        paused(service) { service.stop(); service.start() }
        assertEquals(1, Fixture.starts.size)
        assertTrue(Fixture.modules); assertNotNull(Fixture.active)
        assertEquals("stale failure must not stop replacement", 1, Fixture.stopSelf.get())
        service.stop(); assertClean()
    }
    @Test fun newerStartSupersedesPausedReplacement() {
        val service = VpnService(); service.start()
        paused(service) { service.start() }
        assertEquals(2, Fixture.starts.size)
        assertTrue(Fixture.modules); assertNotNull(Fixture.active)
        assertEquals(0, Fixture.stopSelf.get())
        service.stop(); assertClean()
    }
    @Test fun deniedEstablishAndNativeFailureCleanModules() {
        val service = VpnService()
        Fixture.rejectEstablish = true
        assertThrows(IllegalStateException::class.java) { service.start() }
        assertFalse(Fixture.modules); assertTrue(Fixture.starts.isEmpty())
        Fixture.rejectEstablish = false; Fixture.failNative = true
        assertThrows(IllegalStateException::class.java) { service.start() }
        assertClean()
    }
}
