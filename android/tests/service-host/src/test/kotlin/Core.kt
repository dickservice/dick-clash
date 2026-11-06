package com.follow.clash.core
import java.net.InetSocketAddress
object Core {
    fun forceGC() {}
    fun startTun(fd: Int, protect: (Int) -> Boolean, resolverProcess: (Int, InetSocketAddress, InetSocketAddress, Int) -> String, stack: String, address: String, dns: String) {
        host.Fixture.starts.add(fd)
        host.Fixture.active?.let { host.Fixture.close(it) }
        host.Fixture.active = fd
        if (host.Fixture.failNative) throw IllegalStateException("injected native failure")
    }
    fun stopTun() {
        host.Fixture.active?.let { host.Fixture.close(it) }
        host.Fixture.active = null
    }
}
