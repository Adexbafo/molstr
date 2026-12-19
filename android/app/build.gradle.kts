import java.io.File
import java.util.Properties
import org.gradle.api.DefaultTask
import org.gradle.api.file.DirectoryProperty
import org.gradle.api.file.RegularFileProperty
import org.gradle.api.provider.Property
import org.gradle.api.tasks.Input
import org.gradle.api.tasks.Internal
import org.gradle.api.tasks.TaskAction

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}


val releaseProperties = Properties()
val releasePropertiesFile = rootProject.file("key.properties")
if (releasePropertiesFile.isFile) {
    releasePropertiesFile.inputStream().use { releaseProperties.load(it) }
}
val releaseKeys = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
val hasReleaseSigning = releaseKeys.all { !releaseProperties.getProperty(it).isNullOrBlank() } &&
    file(releaseProperties.getProperty("storeFile") ?: "").isFile

// Never silently produce an unsigned or debug-signed release APK/AAB.
// This task executes even on configuration-cache hits, unlike a task-graph
// callback. It checks the configuration and re-reads the local file at use.
abstract class VerifyReleaseSigning : DefaultTask() {
    @get:Internal
    abstract val propertiesFile: RegularFileProperty

    @get:Internal
    abstract val signingBaseDirectory: DirectoryProperty

    @get:Input
    abstract val signingWasConfigured: Property<Boolean>

    @TaskAction
    fun verify() {
        val current = Properties()
        val settings = propertiesFile.get().asFile
        if (settings.isFile) {
            settings.inputStream().use { current.load(it) }
        }
        val required = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
        val currentStore = current.getProperty("storeFile")
        val currentStoreFile = currentStore?.takeIf { it.isNotBlank() }?.let {
            val location = File(it)
            if (location.isAbsolute) location else File(signingBaseDirectory.get().asFile, it)
        }
        if (!signingWasConfigured.get() ||
            required.any { current.getProperty(it).isNullOrBlank() } ||
            currentStoreFile?.isFile != true) {
            throw GradleException("Release signing is not configured. See docs/release-signing.md.")
        }
    }
}
val verifyReleaseSigning = tasks.register<VerifyReleaseSigning>("verifyReleaseSigning") {
    group = "verification"
    propertiesFile.set(rootProject.layout.projectDirectory.file("key.properties"))
    signingBaseDirectory.set(layout.projectDirectory)
    signingWasConfigured.set(hasReleaseSigning)
}
tasks.configureEach {
    if (name.matches(Regex("(?i)(assemble|bundle|package|sign).*release.*"))) {
        dependsOn(verifyReleaseSigning)
    }
}

android {
    namespace = "com.rizful.molstr"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // flutter_local_notifications declares coreLibraryDesugaring in its
        // AAR metadata; AGP enforces it on the consuming app.
        // Kotlin DSL property name (AGP 9): boolean getters carry the 'is' prefix.
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // Stable distribution identity: never use this ID for new development installs.
        applicationId = "com.rizful.molstr"
        manifestPlaceholders["appLabel"] = "MolStr"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        val code = flutter.versionCode
        val name = flutter.versionName
        require(code in 101..2099999999) {
            "versionCode must be at least 101 and within Android limits."
        }
        require(Regex("[0-9]+\\.[0-9]+\\.[0-9]+(?:-[0-9A-Za-z.-]+)?").matches(name)) {
            "versionName must be a semantic version."
        }
        versionCode = code
        versionName = name
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = file(releaseProperties.getProperty("storeFile"))
                storePassword = releaseProperties.getProperty("storePassword")
                keyAlias = releaseProperties.getProperty("keyAlias")
                keyPassword = releaseProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        debug {
            applicationIdSuffix = ".debug"
            manifestPlaceholders["appLabel"] = "MolStr Dev"
        }
        // Flutter creates profile from debug; set an explicit, distinct suffix.
        getByName("profile") {
            applicationIdSuffix = ".profile"
            manifestPlaceholders["appLabel"] = "MolStr Profile"
        }
        release {
            isDebuggable = false
            signingConfig = signingConfigs.findByName("release")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    // Exact native AAR, compatible with the pinned sqlite3 2.x Dart binding.
    implementation("eu.simonbinder:sqlite3-native-library:3.52.0")
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}
