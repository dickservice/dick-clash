package com.follow.clash.service.modules
class ServiceModules(service: Any) {
    @Synchronized fun start() { host.Fixture.modules = true }
    @Synchronized fun stop() { host.Fixture.modules = false }
}
