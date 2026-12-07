package com.follow.clash.core
import java.net.InetSocketAddress
object Core {
    fun forceGC() {}
    fun startTun(fd: Int, protect: (Int) -> Boolean, resolveUid: (Int, InetSocketAddress, InetSocketAddress) -> Int, resolvePackage: (Int) -> String, stack: String, address: String, dns: String, options: String): Boolean {
        host.Fixture.starts.add(fd)
        host.Fixture.active?.let { host.Fixture.close(it) }
        host.Fixture.active = fd
        if (host.Fixture.failNative) return false
        return true
    }
    fun stopTun() {
        host.Fixture.active?.let { host.Fixture.close(it) }
        host.Fixture.active = null
    }
}
