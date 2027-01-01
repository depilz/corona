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
