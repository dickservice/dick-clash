package com.follow.clash.service
import com.follow.clash.service.models.VpnOptions
interface ManagedService { fun start(); fun stop() }
object ServiceConfig { var vpnOptions: VpnOptions? = null }
object R { object drawable { const val ic_service = 1 } }
fun VpnService.notifyVpnStartRequested() {}
fun VpnService.notifyVpnRevoked() { host.Fixture.revoked.incrementAndGet() }

fun VpnService.lowCoreMemory() {}
fun VpnService.trimCoreMemory(level: Int) {}
