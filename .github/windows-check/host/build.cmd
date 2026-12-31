@echo off
rem build.cmd <crypto|markdown|lua> <engine tree> <output folder>
rem
rem Compiles check-<name>.exe with the compiler of the Windows projects (v142, x86, /MD) and links the .lib and .obj
rem files the Release|Win32 solutions left in the tree. The projects compile some of those with /GL, which only the
rem same compiler version can link.
setlocal
set "NAME=%~1"
set "ENGINE=%~f2"
set "OUT=%~f3"
set "HOST=%~dp0"
set "WIN=%ENGINE%\platform\windows"
set "RTT=%WIN%\Corona.Rtt.Library\Release.App\Win32\Corona.Rtt.Library.Win32"

rem The workflow's env names the toolset and the SDK; with one of them missing nothing is built.
if not defined VC_TOOLS_VERSION goto noversion
if not defined WINDOWS_SDK_VERSION goto noversion
rem vswhere is run from its own folder, so that no quoted path with "(x86)" goes through for /f.
pushd "%ProgramFiles(x86)%\Microsoft Visual Studio\Installer" || exit /b 2
set "VS="
for /f "usebackq delims=" %%i in (`.\vswhere.exe -latest -products * -property installationPath`) do set "VS=%%i"
popd
if not defined VS (
  echo build.cmd: no Visual Studio found by vswhere
  exit /b 2
)
call "%VS%\VC\Auxiliary\Build\vcvarsall.bat" x86 %WINDOWS_SDK_VERSION% -vcvars_ver=%VC_TOOLS_VERSION% || exit /b 2
if not exist "%OUT%\obj-%NAME%" mkdir "%OUT%\obj-%NAME%"
set "CL_COMMON=/nologo /MD /O2 /W3 /DNDEBUG /DWIN32 /D_WINDOWS /D_CRT_SECURE_NO_WARNINGS /Fo"%OUT%\obj-%NAME%\\" /Fe"%OUT%\check-%NAME%.exe""
goto %NAME%

:crypto
rem Rtt_WinCrypto.cpp is compiled here, not linked: its .obj in the tree needs the precompiled header of its project.
rem CRYPTOPP_DISABLE_X86ASM is how the projects build the library: without it the headers name functions it lacks.
set "NATIVE=%WIN%\Corona.Native.Library.Win32"
set "LIBS=%WIN%\CryptoPP.Library\Release\Win32\CryptoPP.Library.Win32\cryptopp.lib"
findstr /i /c:"CryptoPP" "%NATIVE%\Rtt\Rtt_WinCrypto.cpp" >nul || set "LIBS=bcrypt.lib %RTT%\hmac_sha2.obj %RTT%\sha2.obj"
echo check-crypto links %LIBS%
cl %CL_COMMON% /EHsc /DUNICODE /D_UNICODE /DRtt_WIN_ENV /DRtt_WIN_DESKTOP_ENV /DCORONA_API_EXPORT_ENABLED ^
 /DCRYPTOPP_DISABLE_X86ASM ^
 /I "%NATIVE%" /I "%NATIVE%\Rtt" /I "%ENGINE%\librtt" /I "%ENGINE%\librtt\Core" /I "%ENGINE%\librtt\Corona" ^
 /I "%ENGINE%\platform\shared" /I "%ENGINE%\external\CryptoPP" /I "%ENGINE%\external\hmac" ^
 /I "%ENGINE%\external\lua-5.1.3\src" ^
 "%HOST%crypto.cpp" "%NATIVE%\Rtt\Rtt_WinCrypto.cpp" /link /LTCG %LIBS%
exit /b %ERRORLEVEL%

:markdown
rem The Simulator compiles these eight files into itself; no library holds them.
rem render.c is not called markdown.c: both objects would be markdown.obj, and the second would replace the first.
set "SUNDOWN=%ENGINE%\external\sundown\Project"
cl %CL_COMMON% /I "%SUNDOWN%" "%HOST%render.c" "%SUNDOWN%\sundown\autolink.c" "%SUNDOWN%\sundown\buffer.c" ^
 "%SUNDOWN%\sundown\houdini_href_e.c" "%SUNDOWN%\sundown\houdini_html_e.c" "%SUNDOWN%\sundown\html.c" ^
 "%SUNDOWN%\sundown\html_smartypants.c" "%SUNDOWN%\sundown\markdown.c" "%SUNDOWN%\sundown\stack.c"
exit /b %ERRORLEVEL%

:lua
copy /y "%WIN%\Bin\Lua\lua.dll" "%OUT%" >nul || exit /b 2
cl %CL_COMMON% /EHsc /I "%ENGINE%\external\lua-5.1.3\src" "%HOST%lua.cpp" /link /LTCG ^
 "%RTT%\lfs.obj" "%RTT%\lsqlite3.obj" ^
 "%WIN%\SQLite.Library\Release\SQLite.Library.Win32\sqlite3.lib" ^
 "%WIN%\Lua.Socket.Library\Release\Win32\Lua.Socket.Library.Win32\luasocket.lib" ^
 "%WIN%\Lua.Library\Release\Win32\Lua.Library.Win32\lua.lib" ws2_32.lib
exit /b %ERRORLEVEL%

:noversion
echo build.cmd: VC_TOOLS_VERSION and WINDOWS_SDK_VERSION must be set, as the workflow's env sets them
exit /b 2
