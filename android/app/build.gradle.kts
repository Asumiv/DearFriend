import java.io.File
import java.io.FileInputStream
import java.util.Properties
import org.gradle.api.GradleException

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.isFile) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}

fun resolveKeystoreFile(rawPath: String?): File? {
    val trimmed = rawPath?.trim().orEmpty()
    if (trimmed.isEmpty()) return null
    val appRelative = file(trimmed)
    if (appRelative.isFile) return appRelative
    val rootRelative = rootProject.file(trimmed)
    if (rootRelative.isFile) return rootRelative
    return appRelative
}

val releaseStorePassword = keystoreProperties.getProperty("storePassword").orEmpty()
val releaseKeyPassword = keystoreProperties.getProperty("keyPassword").orEmpty()
val releaseKeyAlias = keystoreProperties.getProperty("keyAlias")?.trim().orEmpty()
val releaseStoreFile = resolveKeystoreFile(keystoreProperties.getProperty("storeFile"))

val hasReleaseSigning =
    keystorePropertiesFile.isFile &&
        releaseStorePassword.isNotEmpty() &&
        releaseKeyPassword.isNotEmpty() &&
        releaseKeyAlias.isNotEmpty() &&
        releaseStoreFile != null &&
        releaseStoreFile.isFile

val isReleaseTaskRequested =
    gradle.startParameter.taskNames.any { it.contains("Release", ignoreCase = true) }
val requireReleaseSigning =
    System.getenv("CI").equals("true", ignoreCase = true) ||
        project.findProperty("requireReleaseSigning")?.toString().equals("true", ignoreCase = true)

if (requireReleaseSigning && isReleaseTaskRequested && !hasReleaseSigning) {
    throw GradleException(
        "Missing Android release signing config. Ensure android/key.properties and the keystore file exist before building a release APK."
    )
}

android {
    namespace = "com.dearfriend.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.dearfriend.app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
                storeFile = releaseStoreFile
                storePassword = releaseStorePassword
            }
        }
    }

    buildTypes {
        release {
            if (hasReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            } else {
                logger.warn(
                    "WARNING: android/key.properties not found or incomplete; falling back to debug signing for local release build."
                )
                signingConfig = signingConfigs.getByName("debug")
            }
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
