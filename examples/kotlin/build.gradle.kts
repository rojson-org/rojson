plugins {
    kotlin("jvm") version "2.5.0"
    id("io.ktor.plugin") version "3.6.3"
}

repositories {
    mavenCentral()
}

dependencies {
    implementation("io.ktor:ktor-server-netty")
    implementation("io.ktor:ktor-server-body-limit")
    implementation("io.ktor:ktor-server-content-negotiation")
    implementation("io.ktor:ktor-serialization-jackson")
    implementation("org.rojson:rojson:0.5.0")
    runtimeOnly("ch.qos.logback:logback-classic:1.6.10")
}

kotlin {
    jvmToolchain(25)
}

application {
    mainClass = "shop.ServerKt"
}

tasks.register<JavaExec>("client") {
    classpath = sourceSets.main.get().runtimeClasspath
    mainClass = "shop.ClientKt"
}
