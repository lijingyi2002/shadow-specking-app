plugins {
    kotlin("multiplatform") version "2.5.0"
}

group = "com.lizhenbang.shadowreading"
version = "0.1.0"

kotlin {
    iosArm64()
    iosSimulatorArm64()
    macosArm64()

    targets.withType<org.jetbrains.kotlin.gradle.plugin.mpp.KotlinNativeTarget>().configureEach {
        binaries.framework {
            baseName = "SRTCore"
            isStatic = true
        }
    }

    sourceSets {
        commonTest.dependencies {
            implementation(kotlin("test"))
        }
    }
}
