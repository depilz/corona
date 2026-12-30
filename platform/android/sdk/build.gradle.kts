plugins {
    id("com.android.library")
}

android {
    namespace = "com.ansca.corona"
    ndkVersion = "18.1.5063045"
    compileSdk = 37

    defaultConfig {
        minSdk = 15
        version = 1
        // Projects and plugins that use Corona.aar may compile against any SDK.
        aarMetadata {
            minCompileSdk = 1
        }
    }
    // NDK 18 starts at API 16. Keep minSdk 15: the NDK's own toolchain builds for 16, as before.
    experimentalProperties["android.ndk.suppressMinSdkVersionError"] = 16
    // AGP 9 compiles for Java 11 unless told otherwise; Corona.aar keeps the Java 8 class files it always had.
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_1_8
        targetCompatibility = JavaVersion.VERSION_1_8
    }
    sourceSets["main"].manifest.srcFile(file("AndroidManifest-New.xml"))
    sourceSets["main"].java.srcDirs(file("src"), file("../../../external/JNLua/src/main"), file("../../../plugins/network/android/src"))
    sourceSets["main"].res.srcDirs(file("res-new"))

    externalNativeBuild {
        cmake {
            path = file("../sdk/CMakeLists.txt")
        }
    }
    useLibrary("org.apache.http.legacy")

}

dependencies {
    // Only for compiling FoldStateMonitor. Apps link the library themselves when build.settings sets
    // android.supportsFoldables = true; without it the monitor reports an unknown fold state.
    compileOnly("androidx.window:window-java:1.5.1")
    compileOnly("androidx.core:core:1.8.0") // androidx.core.util.Consumer, a runtime dependency of androidx.window
}

// JNLua's javax.script classes need an API that Android does not have.
tasks.withType<JavaCompile>().configureEach {
    exclude("**/script/**")
}

// A copy into the folder that the Android plugin gives a generated source directory.
abstract class GeneratedCopy : Copy() {
    @get:OutputDirectory
    abstract val outputDir: DirectoryProperty

    init {
        into(outputDir)
    }
}

val widgetResources = tasks.register<GeneratedCopy>("updateWidgetResources") {
    group = "Corona"
    from("../../../subrepos/widget/") {
        include("*.png")
        into("raw")
    }
    rename { "corona_asset_$it".replace("@", "_").lowercase() }
}

val networkHelper = tasks.register<GeneratedCopy>("generateNetworkHelper") {
    from("../../../plugins/network/android/src/")
    include("**/LuaHelper.java.template")
    rename { it.removeSuffix(".template") }

    val networkLua = file("../../../plugins/network/shared/network.lua")
    val luaCode = networkLua.readText()
            .replace("lib.", "network.")
            .replace("\\", "\\\\")
            .replace("\"", "\\\"")
            .lines()
            .joinToString("\\n\" +\n\"","\"", "\";")
    this.inputs.file(networkLua)
    expand(mutableMapOf("luaCode" to luaCode))
}

androidComponents {
    onVariants { variant ->
        variant.sources.res?.addGeneratedSourceDirectory(widgetResources) { it.outputDir }
        variant.sources.java?.addGeneratedSourceDirectory(networkHelper) { it.outputDir }
    }
}
