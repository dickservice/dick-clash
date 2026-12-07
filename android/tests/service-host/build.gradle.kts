buildscript {
    configurations.classpath {
        resolutionStrategy.force("com.google.errorprone:error_prone_annotations:2.38.0")
    }
}
plugins { kotlin("jvm") version "2.2.20" }
repositories { google(); mavenCentral() }
kotlin { jvmToolchain(17) }
sourceSets.test {
    kotlin.srcDir("../../service/src/main/java")
    kotlin.exclude("com/follow/clash/service/modules/**", "com/follow/clash/service/MitmPressure.kt", "com/follow/clash/service/NetworkObserver.kt", "com/follow/clash/service/SpeedTextReader.kt", "com/follow/clash/service/models/NotificationParams.kt", "com/follow/clash/service/models/Traffic.kt", "com/follow/clash/service/ServiceConfig.kt", "com/follow/clash/service/ManagedService.kt", "com/follow/clash/service/ProxyService.kt")
}
dependencies { testImplementation("junit:junit:4.13.2"); testImplementation("com.google.code.gson:gson:2.13.1") }
tasks.test { maxParallelForks = 1 }
