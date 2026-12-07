package com.follow.clash.common

import java.util.concurrent.CyclicBarrier
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class RunIntentArbiterTest {
    @Test
    fun `starts stopped by default`() {
        val arbiter = RunIntentArbiter()

        assertFalse(arbiter.isRunningRequested)
        assertFalse(arbiter.current().running)
    }

    @Test
    fun `request publishes the new intent`() {
        val arbiter = RunIntentArbiter()

        val token = arbiter.request(running = true)

        assertTrue(arbiter.isRunningRequested)
        assertTrue(arbiter.isCurrent(token))
        assertSame(token, arbiter.current())
    }

    @Test
    fun `each request mints a distinct token`() {
        val arbiter = RunIntentArbiter()

        val first = arbiter.request(running = true)
        val second = arbiter.request(running = true)

        assertNotSame(first, second)
        assertFalse(arbiter.isCurrent(first))
        assertTrue(arbiter.isCurrent(second))
    }

    @Test
    fun `a newer request supersedes work started for an older token`() {
        val arbiter = RunIntentArbiter()
        val start = arbiter.request(running = true)

        val stop = arbiter.request(running = false)

        assertFalse(arbiter.isCurrent(start))
        assertTrue(arbiter.isCurrent(stop))
        assertFalse(arbiter.isRunningRequested)
    }

    @Test
    fun `resetToStopped rolls back the current token`() {
        val arbiter = RunIntentArbiter()
        val token = arbiter.request(running = true)

        assertTrue(arbiter.resetToStopped(token))

        assertFalse(arbiter.isRunningRequested)
        assertFalse(arbiter.isCurrent(token))
    }

    @Test
    fun `resetToStopped does not clobber a newer intent`() {
        val arbiter = RunIntentArbiter()
        val stale = arbiter.request(running = true)
        val latest = arbiter.request(running = true)

        assertFalse(arbiter.resetToStopped(stale))

        assertTrue(arbiter.isRunningRequested)
        assertTrue(arbiter.isCurrent(latest))
    }

    @Test
    fun `returning to the same running value does not revive retired tokens`() {
        for (initialRunning in listOf(false, true)) {
            val arbiter = RunIntentArbiter(initialRunning = initialRunning)
            val original = arbiter.current()
            val opposite = arbiter.request(running = !initialRunning)
            val returned = arbiter.request(running = initialRunning)

            // An ABA value cycle is still three distinct intent generations.
            assertNotSame(original, returned)
            assertEquals(original.running, returned.running)
            for (stale in listOf(original, opposite)) {
                assertFalse(arbiter.isCurrent(stale))
                assertFalse(arbiter.resetToStopped(stale))
                assertSame(returned, arbiter.current())
                assertEquals(initialRunning, arbiter.isRunningRequested)
            }

            // The current generation remains usable after both stale rollbacks.
            assertTrue(arbiter.resetToStopped(returned))
            assertFalse(arbiter.isRunningRequested)
            assertFalse(arbiter.isCurrent(returned))
        }
    }

    @Test
    fun `tokens from another arbiter cannot settle this instance`() {
        for (running in listOf(false, true)) {
            val first = RunIntentArbiter(initialRunning = running)
            val second = RunIntentArbiter(initialRunning = running)
            val firstToken = first.current()
            val secondToken = second.current()

            // Equal requested values do not confer cross-instance ownership.
            assertNotSame(firstToken, secondToken)
            assertFalse(first.isCurrent(secondToken))
            assertFalse(second.isCurrent(firstToken))
            assertFalse(first.resetToStopped(secondToken))
            assertFalse(second.resetToStopped(firstToken))
            assertSame(firstToken, first.current())
            assertSame(secondToken, second.current())
            assertEquals(running, first.isRunningRequested)
            assertEquals(running, second.isRunningRequested)

            // Retiring one owner's token must leave the other owner usable.
            assertTrue(first.resetToStopped(firstToken))
            assertSame(secondToken, second.current())
            assertFalse(second.resetToStopped(first.current()))
            assertSame(secondToken, second.current())
            assertTrue(second.resetToStopped(secondToken))
            assertFalse(first.isRunningRequested)
            assertFalse(second.isRunningRequested)
        }
    }

    @Test
    fun `resetToStopped is not idempotent for the same token`() {
        val arbiter = RunIntentArbiter()
        val token = arbiter.request(running = true)

        assertTrue(arbiter.resetToStopped(token))
        assertFalse(arbiter.resetToStopped(token))
    }

    @Test
    fun `a start racing ahead of a service-lost callback keeps its intent`() {
        val arbiter = RunIntentArbiter()
        val observed = arbiter.request(running = true)

        // The service-loss callback captured `observed`, but a new start won the race first.
        val restart = arbiter.request(running = true)
        val settled = arbiter.resetToStopped(observed)

        assertFalse(settled)
        assertTrue(arbiter.isRunningRequested)
        assertTrue(arbiter.isCurrent(restart))
    }

    @Test
    fun `a newer request racing rollback always remains the winning intent`() {
        val arbiter = RunIntentArbiter()
        val executor = Executors.newFixedThreadPool(2)

        try {
            repeat(100) { iteration ->
                // Cover start/stop in both positions, including a newer stop whose
                // value equals the rollback result but whose identity must survive.
                val staleRunning = iteration % 4 < 2
                val newerRunning = iteration % 2 == 0
                val stale = arbiter.request(running = staleRunning)
                val barrier = CyclicBarrier(2)
                val rollback = executor.submit<Boolean> {
                    barrier.await(5, TimeUnit.SECONDS)
                    arbiter.resetToStopped(stale)
                }
                val newerRequest = executor.submit<RunIntentArbiter.Token> {
                    barrier.await(5, TimeUnit.SECONDS)
                    arbiter.request(running = newerRunning)
                }

                rollback.get(5, TimeUnit.SECONDS)
                val newer = newerRequest.get(5, TimeUnit.SECONDS)

                // Whichever operation linearizes first, the later request must win.
                assertFalse(arbiter.isCurrent(stale))
                assertTrue(arbiter.isCurrent(newer))
                assertSame(newer, arbiter.current())
                assertEquals(newerRunning, arbiter.isRunningRequested)
                // A late duplicate cannot replace even a same-valued stop token.
                assertFalse(arbiter.resetToStopped(stale))
                assertSame(newer, arbiter.current())
            }
        } finally {
            executor.shutdownNow()
        }
    }

    @Test
    fun `concurrent rollbacks retire the same token exactly once`() {
        val arbiter = RunIntentArbiter()
        val threads = 8
        val executor = Executors.newFixedThreadPool(threads)

        try {
            repeat(25) {
                val token = arbiter.request(running = true)
                val barrier = CyclicBarrier(threads)
                val outcomes = (0 until threads).map {
                    executor.submit<Boolean> {
                        barrier.await(5, TimeUnit.SECONDS)
                        arbiter.resetToStopped(token)
                    }
                }.map { it.get(5, TimeUnit.SECONDS) }

                assertEquals(1, outcomes.count { it })
                assertFalse(arbiter.isRunningRequested)
                assertFalse(arbiter.isCurrent(token))
                val stopped = arbiter.current()
                assertFalse(stopped.running)
                assertFalse(arbiter.resetToStopped(token))
                assertSame(stopped, arbiter.current())

                // Retiring one generation must not poison a subsequent request.
                val restart = arbiter.request(running = true)
                assertFalse(arbiter.resetToStopped(token))
                assertTrue(arbiter.isCurrent(restart))
                assertTrue(arbiter.isRunningRequested)
            }
        } finally {
            executor.shutdownNow()
        }
    }

    @Test
    fun `foreign rollback racing owner callbacks cannot consume either owners token`() {
        val executor = Executors.newFixedThreadPool(3)

        try {
            repeat(40) { iteration ->
                val running = iteration % 2 == 0
                val owner = RunIntentArbiter(initialRunning = running)
                val foreignOwner = RunIntentArbiter(initialRunning = running)
                val token = owner.current()
                val foreignToken = foreignOwner.current()
                val barrier = CyclicBarrier(3)
                val ownerCallbacks = (0 until 2).map {
                    executor.submit<Boolean> {
                        barrier.await(5, TimeUnit.SECONDS)
                        owner.resetToStopped(token)
                    }
                }
                val foreignCallback = executor.submit<Boolean> {
                    barrier.await(5, TimeUnit.SECONDS)
                    owner.resetToStopped(foreignToken)
                }

                assertFalse(foreignCallback.get(5, TimeUnit.SECONDS))
                assertEquals(1, ownerCallbacks.count { it.get(5, TimeUnit.SECONDS) })
                val settled = owner.current()
                assertNotSame(token, settled)
                assertFalse(settled.running)
                assertFalse(owner.isCurrent(token))
                assertFalse(owner.resetToStopped(foreignToken))
                assertSame(settled, owner.current())

                // Rejection by another instance must not retire the actual owner's token.
                assertSame(foreignToken, foreignOwner.current())
                assertEquals(running, foreignOwner.isRunningRequested)
                assertTrue(foreignOwner.resetToStopped(foreignToken))
                assertFalse(foreignOwner.isRunningRequested)
            }
        } finally {
            executor.shutdownNow()
        }
    }

    @Test
    fun `initialRunning seeds the first intent`() {
        val arbiter = RunIntentArbiter(initialRunning = true)

        assertTrue(arbiter.isRunningRequested)
    }

    @Test
    fun `concurrent requests leave exactly one winning token`() {
        val arbiter = RunIntentArbiter()
        val threads = 8
        val executor = Executors.newFixedThreadPool(threads)
        val barrier = CyclicBarrier(threads)

        try {
            val tokens = (0 until threads).map { index ->
                executor.submit<RunIntentArbiter.Token> {
                    barrier.await(5, TimeUnit.SECONDS)
                    arbiter.request(running = index % 2 == 0)
                }
            }.map { it.get(5, TimeUnit.SECONDS) }

            val winners = tokens.filter(arbiter::isCurrent)
            assertEquals(1, winners.size)
            assertEquals(winners.single().running, arbiter.isRunningRequested)

            tokens.filterNot(arbiter::isCurrent).forEach { stale ->
                assertFalse(arbiter.resetToStopped(stale))
            }
            assertTrue(arbiter.isCurrent(winners.single()))
        } finally {
            executor.shutdownNow()
        }
    }
}
