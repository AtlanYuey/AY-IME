// Everything that does not need Android: what the keyboard thinks, and how devices talk to each other.
// Its tests run on any computer, with the same cases as the other editions.
plugins {
    alias(libs.plugins.kotlin.jvm)
    alias(libs.plugins.kotlin.serialization)
}

kotlin {
    jvmToolchain(21)
    compilerOptions { allWarningsAsErrors = false }
}

dependencies {
    api(libs.kotlinx.serialization)
    api(libs.coroutines.core)
    testImplementation(libs.junit)
}

tasks.test {
    useJUnit()
    systemProperty("repo", rootDir.parentFile.path)
    testLogging { events("failed"); exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL }
}
