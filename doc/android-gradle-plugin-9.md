# Android Gradle Plugin 9

The Android build moves from Android Gradle Plugin (AGP) 8.13.2 and Gradle 8.14.9 to **AGP 9.5.3** and
**Gradle 9.9.4**, and compiles against **API 37** (Android 17). Neither version runs with the other's old one, so both
move together. Apps still target API 36 and still start on API 15: `targetSdk` and `minSdk` do not change.

This page is for people who build apps with the engine and for people who write plugins: what changes for their builds,
what the app template keeps working until AGP 10, what may still fail and how to fix it, and the message a build prints
when it cannot get the new Android platform.

## What changes for app and plugin builds

- **The first build downloads more.** Gradle 9.9.4, AGP 9.5.3 and its libraries, the Android platform 37.0 and
  build-tools 36.0.0: roughly 610 MB on a Mac (an estimate). Later builds use the copies they keep.
- **Warnings.** AGP 9 prints a deprecation or "experimental" warning for most of the lines that the template keeps (see
  below). They are expected, and the build goes on.
- **Kotlin stays out of apps.** AGP 9 adds Kotlin to every app unless told otherwise; the template turns that off with
  `android.builtInKotlin=false`, so an app gets no Kotlin library it did not get before. Do not use
  `android { enableKotlin = false }` for the same purpose: with it, libraries published for several platforms (Compose,
  for one) resolve to their desktop variant, and the build stops or packs the wrong library.
- **R8 keeps classes in their packages.** Since AGP 9.1, R8 moves classes it may rename into the unnamed package, and no
  property stops it. The template's `app/proguard-rules.pro` adds `-dontrepackage`. This matters only to apps that turn
  R8 on in their own Gradle file: it is off in the template.
- **`Corona.aar` keeps Java 8 class files**, as before. AGP 9 would compile a library for Java 11 unless told otherwise.
- **Old Gradle forms in a plugin's `corona.gradle` keep working**, for Groovy files. Gradle 9 removed three of them,
  and the app template puts them back:
  - `jcenter()` in `repositories { }` adds Maven Central, where JCenter has redirected since 2024;
  - `exec { }` and `javaexec { }`, also as `project.exec { }` and `project.javaexec { }`, while configuring and inside a
    task. They return the result, `ignoreExitValue` holds, and a command that fails stops the build with the same
    message as before.
- **Gradle runs on Java 17 or later.** The engine's own Java is newer, so nothing changes for builds made by the
  Simulator or by CoronaBuilder.

## What the template keeps until AGP 10

AGP 9 changed the defaults below. The app template's `gradle.properties` sets each back to the value of AGP 8, so that
apps and plugins written for AGP 8 still build. Google plans to remove most of these properties in AGP 10, which has no
date yet; until then each line keeps one old behaviour:

| Line | What it keeps |
|---|---|
| `android.newDsl=false` | The old `android` block and the old variant API (`android.applicationVariants`, `android.libraryVariants`), which many plugins use. |
| `android.uniquePackageNames=false` | Two libraries may share one package name: a warning, not an error. |
| `android.r8.proguardAndroidTxt.disallowed=false` | `getDefaultProguardFile("proguard-android.txt")` is still accepted. |
| `android.usesSdkInManifest.disallowed=false` | A `<uses-sdk>` element in a manifest is still accepted. |
| `android.enableAppCompileTimeRClass=false` | The app's `R` fields stay constants, so code may still `switch` on them. |
| `android.defaults.buildfeatures.resvalues=true` | `resValue` works without turning the feature on. |
| `android.dependency.useConstraints=true` | Versions stay aligned across the app's classpaths, as in AGP 8. |
| `android.r8.strictFullModeForKeepRules=false` | With R8 on, `-keep class A` still keeps the constructor with no arguments. |
| `android.r8.optimizedResourceShrinking=false` | With R8 on, resources are shrunk as in AGP 8. |
| `android.r8.globalOptionsInConsumerRules.disallowed=false` | A library's consumer rules may still hold global options such as `-dontobfuscate`. |
| `android.r8.mainDexList.disallowed=false` | A main dex list is still accepted. |
| `android.sourceset.disallowProvider=false` | Generated source folders may still be added to a source set as providers. |
| `android.proguard.failOnMissingFiles=false` | A rules file that does not exist is still skipped instead of failing the build. |
| `android.builtInKotlin=false` | No Kotlin is added to apps (see above). |

A Corona Native project keeps its own Gradle files and versions, and none of these lines reach it.

## What may still fail, and the fix

| What fails | Who meets it | The fix |
|---|---|---|
| A Gradle feature that Gradle 9 removed, other than the three the template puts back. | A plugin or app Gradle file that uses it. | Use the form Gradle's upgrade guide for version 9 gives. |
| `jcenter()`, `exec { }` or `javaexec { }` in a Kotlin fragment (`.kts`). | Plugins whose Gradle fragment is written in Kotlin. The bridges serve Groovy files only. | `mavenCentral()` instead of `jcenter()`; for a command, an injected `ExecOperations` or `providers.exec { }`. |
| `jcenter { }` with a block, or `jcenter()` inside `buildscript { }`. | A fragment that uses those forms. | `mavenCentral()`. |
| `exec { }` or `javaexec { }` while configuring: it works through the template's bridge. | A fragment that runs a command outside a task. | Moving it into a task (`doLast { }`), or to `providers.exec { }`, keeps it working with the configuration cache and after AGP 10. |
| An `android:extractNativeLibs` in a manifest that contradicts how the native libraries are packed: a warning in AGP 8, an error now. | An app or plugin manifest that sets it to `true` while `minSdk` is 23 or more, or to `false` below 23. | Remove the attribute, or set `packaging { jniLibs { useLegacyPackaging = ... } }` to match it. |
| Split APKs by screen density (`splits { density { } }`). | An app Gradle file that asks for them. | Use an app bundle (AAB): Google Play serves each density from it. |
| `wearApp` (an embedded Wear OS app). | An app that embeds one. | Publish the Wear OS app on its own. |
| The `androidDependencies` and `sourceSets` tasks. | A script that calls them. | `dependencies` for the first; read the source sets in the build file for the second. |
| The global properties `android.defaults.buildfeatures.aidl` and `android.defaults.buildfeatures.renderscript`. | A `gradle.properties` that sets them. | `android { buildFeatures { aidl = true } }` (or `renderScript = true`) in the module that needs it. |
| `android.r8.integratedResourceShrinking` and `android.enableNewResourceShrinker.preciseShrinking`: errors now. | A `gradle.properties` that sets them. | Remove the lines: AGP 9 always shrinks resources that way. |
| With R8 on, `-keepattributes` with a wildcard (`*`, `*Annotation*`, `*Invisible*`) no longer keeps annotations that are invisible at run time (since AGP 9.2). | An app or library whose code reads such annotations after R8. | Name them: `-keepattributes RuntimeInvisibleAnnotations,RuntimeInvisibleParameterAnnotations,RuntimeInvisibleTypeAnnotations`. |
| The first build downloads Gradle, AGP, platform 37.0 and build-tools 36.0.0 (see above). | Every machine, once; a machine without network fails (see below). | Build once with network, or install `platforms;android-37.0` and `build-tools;36.0.0` with `sdkmanager` beforehand. |

Of the 170 public plugin Gradle fragments known, ten call `jcenter()` in `repositories { }` and one uses
`dexOptions { }`; both still work. None uses another removed form. Private plugins could not be checked.

## A build without platform 37.0 and without network

When the Android SDK has no platform 37.0 and the machine has no network, packing an app for Android stops with:

```
* What went wrong:
Could not determine the dependencies of task ':App:mergeDexRelease'.
> Failed to find Platform SDK with path: platforms;android-37.0
```

Connect the machine once, or install the platform with `sdkmanager "platforms;android-37.0"`, then build again.
