# Building for Windows Desktop

## Prerequisites:

You must install the following before building Corona Labs' Win32 software.

- [Visual Studio 2022 Community Edition](https://aka.ms/vs/17/release/vs_community.exe)
  - Select the Desktop development with C++ workload
  - Add individual components:
    - C++ MFC for latest v143 build tools (x86 & x64)
    - Windows 11 SDK (10.0.26100)

## How to build "Corona Simulator":

- Double click on "Corona.Simulator.sln" file.

  - Solution file is used to build and debug Corona Simulator software.
  - Outputs to:

        .\platform\windows\bin\Corona

## Java

The Simulator and CoronaBuilder build and sign Android apps with the Java in a `jre` folder: beside the program, or
four folders above it, which for a Simulator built here is the repository's root. The installer takes it from
`platform\windows\Bin\jre`. Make that folder from Adoptium's Eclipse Temurin JDK 21 for Windows x64, the zip or the
unpacked JDK, of the version named by `VERSION` in `.github\scripts\windows-jre.py`:

    python .github\scripts\windows-jre.py lay <zip or JDK folder> platform\windows\Bin\jre

The script leaves out `jmods` and `lib\src.zip`. It refuses another maker or version (`--other-temurin-21` takes
another Temurin 21), a JDK without `jarsigner.exe`, `keytool.exe`, `java.exe` or `javac.exe`, and a folder that is
there already.
