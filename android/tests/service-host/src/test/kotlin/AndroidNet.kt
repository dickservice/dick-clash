package android.net
import android.content.Intent
import android.os.IBinder
import android.os.ParcelFileDescriptor
import java.net.InetAddress
import java.net.InetSocketAddress
class ConnectivityManager { fun getConnectionOwnerUid(p: Int, s: InetSocketAddress, t: InetSocketAddress) = -1 }
class ProxyInfo { companion object { fun buildDirectProxy(h: String, p: Int, b: List<String>) = ProxyInfo() } }
open class VpnService {
    val packageManager = android.content.pm.PackageManager()
    val packageName = "host.test"
    open fun onDestroy() {}
    open fun onLowMemory() {}
    open fun onTrimMemory(level: Int) {}
    open fun onBind(intent: Intent): IBinder? = null
    open fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int = 0
    open fun onRevoke() {}
    fun stopSelf() { host.Fixture.stopSelf.incrementAndGet() }
    fun protect(fd: Int) = true
    fun getString(id: Int) = "host"
    inner class Builder {
        fun addAddress(a: InetAddress, p: Int) = this
        fun addRoute(a: InetAddress, p: Int) = this
        fun addRoute(a: String, p: Int) = this
        fun addDnsServer(a: String) = this
        fun setMtu(n: Int) = this
        fun setSession(s: String) = this
        fun setBlocking(b: Boolean) = this
        fun setMetered(b: Boolean) = this
        fun allowBypass() = this
        fun setHttpProxy(p: ProxyInfo) = this
        fun addAllowedApplication(n: String) = this
        fun addDisallowedApplication(n: String) = this
        fun establish(): ParcelFileDescriptor? {
            if (host.Fixture.rejectEstablish) return null
            return ParcelFileDescriptor(host.Fixture.allocate())
        }
    }
    companion object { const val SERVICE_INTERFACE = "android.net.VpnService" }
}
