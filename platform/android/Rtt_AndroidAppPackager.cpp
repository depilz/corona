//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

#include "Core/Rtt_Build.h"

#include "Rtt_AndroidAppPackager.h"

#include "Rtt_Lua.h"
#include "Rtt_LuaFrameworks.h"
#include "Rtt_MPlatform.h"
#include "Rtt_MPlatformServices.h"
#include "Rtt_TargetAndroidAppStore.h"
#include "Rtt_FileSystem.h"
#include "Rtt_DeviceBuildData.h"

#include "ListKeyStore.h"

#include <string>

#if defined(Rtt_WIN_ENV) && !defined(Rtt_LINUX_ENV)
#include "stdafx.h"
#include "WinString.h"
#include "Interop/Ipc/CommandLine.h"
#if defined( Rtt_NO_GUI )
#include "Rtt_WinConsolePlatform.h"
#else
#include "Simulator.h"
#endif
#endif

#if defined( Rtt_MAC_ENV ) || defined( Rtt_LINUX_ENV )
#include <pwd.h>
#include <unistd.h>
#endif

extern "C"
{
#	include "lfs.h"
}


// ----------------------------------------------------------------------------

namespace Rtt
{

// ----------------------------------------------------------------------------

#define kDefaultNumBytes 1024

// This is set on the server. This also doesn't belong here.
#define MAX_PERMISSIONS 9

AndroidAppPackagerParams::AndroidAppPackagerParams(
	const char* appName,
	const char* versionName,
	const char* identity,
	const char* provisionFile,
	const char* srcDir,
	const char* dstDir,
	const char* sdkRoot,
	TargetDevice::Platform targetPlatform,
	const char * targetAppStoreName,
	S32 targetVersion,
	const char * customBuildId,
	const char * productId,
	const char * appPackage,
	bool isDistributionBuild,
	const char * keyStore,
	const char * storePassword,
	const char * keyAlias,
	const char * aliasPassword,
    U32 versionCode
)
 :	AppPackagerParams(
		appName, versionName, identity, provisionFile, srcDir, dstDir, sdkRoot,
		targetPlatform, targetAppStoreName, targetVersion, TargetDevice::kAndroidGenericDevice,
		customBuildId, productId, appPackage, isDistributionBuild ),
	fVersionCode(versionCode)
	, fWindowsNonAscii(false)
{
	fKeyStore.Set( keyStore );
	fKeyStorePassword.Set( storePassword );
	fKeyAlias.Set( keyAlias );
	fKeyAliasPassword.Set( aliasPassword );
}

void
AndroidAppPackagerParams::Print()
{
	Super::Print();
	fprintf( stderr,
		"\tKeystore path: '%s'\n"
		"\tKeystore alias: '%s'\n"
		"\tAndroid version code: '%x'\n"
		"\tAndroid app package: '%s'\n",
		GetAndroidKeyStore(),
		GetAndroidKeyAlias(),
		GetVersionCode(),
		GetAppPackage() );
}

	
// ----------------------------------------------------------------------------

// TODO: Move create_build_properties.lua out of librtt and into rtt_player in XCode
// Current issue with doing that is this lua file needs to be precompiled into C
// via custom build step --- all .lua files in librtt already do that, so we're
// taking a shortcut for now by putting it under librtt.

// create_build_properties.lua is pre-compiled into bytecodes and then placed in a byte array
// constant in a generated .cpp file. The file also contains the definition of the
// following function which loads the bytecodes via luaL_loadbuffer.
int luaload_create_build_properties(lua_State* L);

AndroidAppPackager::AndroidAppPackager( const MPlatformServices & services, const char * resourcesDir )
:	PlatformAppPackager( services, TargetDevice::kAndroidPlatform ),
	fResourcesDir( & services.Platform().GetAllocator(), resourcesDir ),
	fIsUsingExpansionFile( false )
//	,
//	fPermissions( & services.Platform().GetAllocator() ),
//	fVersionCode( & services.Platform().GetAllocator() ),
//	fDefaultOrientation( DeviceOrientation::kUnknown ),
//	fSupportsOrientationChange( false )
{
    Lua::RegisterModuleLoader( fVM, "lfs", luaopen_lfs );
    Lua::RegisterModuleLoader( fVM, "lpeg", luaopen_lpeg ); // json depends on lpeg
	Lua::RegisterModuleLoader( fVM, "dkjson", Lua::Open< luaload_dkjson > );
	Lua::RegisterModuleLoader( fVM, "json", Lua::Open< luaload_json > );

	Lua::DoBuffer( fVM, & luaload_create_build_properties, NULL );
}

AndroidAppPackager::~AndroidAppPackager()
{
}

static const char *
versionToString( int version )
{
	switch ( version )
	{
		case TargetDevice::kAndroidOS1_5:
			return "1.5";
		case TargetDevice::kAndroidOS1_6:
			return "1.6";
		case TargetDevice::kAndroidOS2_0_1:
			return "2.0";
		case TargetDevice::kAndroidOS2_1:
			return "2.1";
		case TargetDevice::kAndroidOS2_2:
			return "2.2";
		case TargetDevice::kAndroidOS2_3_3:
			return "2.3.3";
		case TargetDevice::kAndroidOS4_0_3:
			return "4.0.3";
		default:
			return "unknown";
	}
}

std::string
AndroidAppPackager::EscapeArgument(std::string arg)
{
	std::string result = arg;

#if defined(Rtt_MAC_ENV) || defined(Rtt_LINUX_ENV)

	// On macOS escape shell special characters in the strings by replacing single quotes with "'\''" and
	// then enclosing in single quotes
	ReplaceString(result, "'", "'\\''");	// escape single quotes
	result = "'" + result + "'";

#else // Windows

	// On Windows escape shell special characters in the strings by replacing double quotes with "\"" and
	// then enclosing in double quotes
	ReplaceString(result, "\"", "\\\"");	// escape double quotes
	result = "\"" + result + "\"";

#endif
	
	return result;
}

#if defined(Rtt_WIN_ENV) && !defined(Rtt_NO_GUI)
int system_hidden(const char* cmdArgsUtf8)
{
	wchar_t cmdArgs[4096] = { 0 };
	MultiByteToWideChar(CP_UTF8, 0, cmdArgsUtf8, -1, cmdArgs, 4096);

	PROCESS_INFORMATION pinfo;
	STARTUPINFO sinfo;
	if (!GetConsoleWindow()) {
		AllocConsole();
		ShowWindow(GetConsoleWindow(), SW_HIDE);
	}

	memset(&sinfo, 0, sizeof(sinfo));
	sinfo.cb = sizeof(sinfo);
	CreateProcess(NULL, cmdArgs,
		NULL, NULL, false,
		0,
		NULL, NULL, &sinfo, &pinfo);
	DWORD ret;
	while (true)
	{
		HANDLE array[1];
		array[0] = pinfo.hProcess;
		ret = MsgWaitForMultipleObjects(1, array, false, INFINITE,
			QS_ALLPOSTMESSAGE);
		if ((ret == WAIT_FAILED) || (ret == WAIT_OBJECT_0))
			break;
		
		MSG msg;
		while (PeekMessage(&msg, 0, 0, 0, PM_REMOVE))
		{
			TranslateMessage(&msg);
			DispatchMessage(&msg);
		}
	}

	DWORD pret;
	GetExitCodeProcess(pinfo.hProcess, &pret);
	return pret;
}
#endif

int
AndroidAppPackager::Build( AppPackagerParams * params, const char * tmpDirBase )
{
	int result = PlatformAppPackager::kBuildError;
	time_t startTime = time(NULL);

    const char tmpTemplate[] = "CLtmpXXXXXX";
	char tmpDir[kDefaultNumBytes]; Rtt_ASSERT( kDefaultNumBytes > ( strlen( tmpDirBase ) + strlen( tmpTemplate ) ) );
	snprintf(tmpDir, kDefaultNumBytes, "%s" LUA_DIRSEP "%s", tmpDirBase, tmpTemplate);

    // This is not as foolproof as mkdtemp() but has the advantage of working on Win32
    if ( mkdir( mktemp(tmpDir) ) )
	{
		char* inputFile = Prepackage( params, tmpDir );

		if (inputFile) //offline build
		{
			const AndroidAppPackagerParams * androidParams = (const AndroidAppPackagerParams *)params;

			std::string gradleGo = "cd ";
#if defined(Rtt_WIN_ENV)
			gradleGo.append("/d ");
#endif
			gradleGo.append(EscapeArgument(tmpDir));
			gradleGo.append(" && cd template &&");
			
#if defined(Rtt_MAC_ENV) || defined(Rtt_LINUX_ENV)
			bool java11Installed = 0 == system("JAVA_VERSION=17 /usr/bin/java -version > /dev/null 2>/dev/null");
			if(java11Installed) {
				gradleGo.append(" ./setup.sh && JAVA_VERSION=17 ./gradlew");
			} else {
				Rtt_TRACE_SIM(("WARNING: Java 17 does not seems to be available. If build fails, install Java 17"));
				gradleGo.append(" ./setup.sh && ./gradlew");
			}
#else
			gradleGo.append(" setup.bat");
			if (androidParams->IsWindowsNonAsciiUser())
			{
				gradleGo.append(" /T");
			}
			gradleGo.append(" && gradlew.bat");
#endif
			if (androidParams->IsWindowsNonAsciiUser()) {
				std::string gradleDir(tmpDirBase);
				gradleDir += LUA_DIRSEP ".gradle";
				gradleDir = EscapeArgument(gradleDir);

				gradleGo.append(" -g ");
				gradleGo.append(gradleDir);

				gradleGo.append(" -Dgradle.user.home=");
				gradleGo.append(gradleDir);
			}

			gradleGo.append(" buildCoronaApp");
			gradleGo.append(" --no-daemon");
			
			gradleGo.append(" -PconfigureCoronaPlugins=YES");
			gradleGo.append(" -PcoronaBuild=" Rtt_STRING_BUILD);
			
			if (params->IsLiveBuild())
			{
				gradleGo.append(" -PcoronaLiveBuild=YES");
			}

			if (androidParams->IsWindowsNonAsciiUser()) {
				gradleGo.append(" -PcoronaCustomHome=");
				gradleGo.append(EscapeArgument(tmpDirBase));
			}

			gradleGo.append(" -PcoronaResourcesDir=");
			gradleGo.append(EscapeArgument(fResourcesDir.GetString()));
			
			gradleGo.append(" -PcoronaDstDir=");
			gradleGo.append(EscapeArgument(params->GetDstDir()));
			
			gradleGo.append(" -PcoronaTmpDir=");
			gradleGo.append(EscapeArgument(tmpDir));
			
			gradleGo.append(" -PcoronaSrcDir=");
			gradleGo.append(EscapeArgument(params->GetSrcDir()));
			
			String appFileName;
			PlatformAppPackager::EscapeFileName( params->GetAppName(), appFileName );
			gradleGo.append(" -PcoronaAppFileName=");
			gradleGo.append(EscapeArgument(appFileName.GetString()));
			
			gradleGo.append(" -PcoronaAppPackage=");
			gradleGo.append(EscapeArgument(params->GetAppPackage()));

			gradleGo.append(" -PcoronaVersionCode=");
			gradleGo.append(std::to_string(androidParams->GetVersionCode()));
			
			gradleGo.append(" -PcoronaVersionName=");
			gradleGo.append(EscapeArgument(params->GetVersion()));
			
			gradleGo.append(" -PcoronaKeystore=");
			gradleGo.append(EscapeArgument(androidParams->GetAndroidKeyStore()));
			
			gradleGo.append(" -PcoronaKeystorePassword=");
			gradleGo.append(EscapeArgument(androidParams->GetAndroidKeyStorePassword()));
			
			gradleGo.append(" -PcoronaKeyAlias=");
			gradleGo.append(EscapeArgument(androidParams->GetAndroidKeyAlias()));
			
			gradleGo.append(" -PcoronaTargetStore=");
			gradleGo.append(EscapeArgument(androidParams->GetTargetAppStoreName()));

			gradleGo.append(" -PcoronaKeyAliasPassword=");
			if(androidParams->GetAndroidKeyAliasPassword()!=NULL)
			{
				gradleGo.append(EscapeArgument(androidParams->GetAndroidKeyAliasPassword()));
			}
			else
			{
				gradleGo.append(EscapeArgument(androidParams->GetAndroidKeyStorePassword()));
			}
			
			if (fIsUsingExpansionFile &&
				params->GetTargetAppStoreName() &&
				!strcmp(params->GetTargetAppStoreName(), TargetAndroidAppStore::kGoogle.GetStringId()))
			{
				char expansionFileName[255];
				snprintf(
						 expansionFileName, sizeof(expansionFileName) - 1, "main.%d.%s.obb",
						 androidParams->GetVersionCode(), params->GetAppPackage());
				gradleGo.append(" -PcoronaExpansionFileName=");
				gradleGo.append(expansionFileName);
			}
			
			DeviceBuildData& deviceBuildData = params->GetDeviceBuildData( fServices.Platform(), fServices );
			String json( & fServices.Platform().GetAllocator() );
			deviceBuildData.GetJSON( json );
			const size_t maxPath = 600;
			char buildDataFileOutput[maxPath+1];
			snprintf(buildDataFileOutput, maxPath, "%s" LUA_DIRSEP "build.data", tmpDir);
			Rtt::Data<const unsigned char> jsonData(& fServices.Platform().GetAllocator());
			jsonData.Set((unsigned char*)json.GetString(), json.GetLength());
			Rtt_WriteDataToFile(buildDataFileOutput, jsonData);

			gradleGo.append(" -PcoronaBuildData=");
			gradleGo.append(EscapeArgument(buildDataFileOutput));

			String debugBuildProcessPref;
			int debugBuildProcess = 0;
			fServices.GetPreference( "debugBuildProcess", &debugBuildProcessPref );
			
			if (! debugBuildProcessPref.IsEmpty())
			{
				debugBuildProcess = (int) strtol(debugBuildProcessPref.GetString(), (char **)NULL, 10);
			}
			else
			{
				debugBuildProcess = 0;
			}
			
			gradleGo.append(" --console=plain");
			if(debugBuildProcess == 0) {
				gradleGo.append(" -q");
			}
			
			if (debugBuildProcess > 1)
			{
				// Obfuscate passwords
				std::string placeHolder = EscapeArgument("XXXXXX");
				std::string sanitizedCmdBuf = gradleGo;
				
				String unsanitizedBuildSettingStr;
				fServices.GetPreference( "unsanitizedBuildLog", &unsanitizedBuildSettingStr );
				if(Rtt_StringCompare(unsanitizedBuildSettingStr, "1") != 0) {
					std::string keystorePasswordStr = EscapeArgument(androidParams->GetAndroidKeyStorePassword());
					if (keystorePasswordStr.length() > 0)
					{
						ReplaceString(sanitizedCmdBuf, keystorePasswordStr, placeHolder);
					}
					
					std::string keyaliasPasswordStr;
					if (androidParams->GetAndroidKeyAliasPassword() != NULL)
					{
						keyaliasPasswordStr = EscapeArgument(androidParams->GetAndroidKeyAliasPassword());
					}
					if (keyaliasPasswordStr.length() > 0)
					{
						ReplaceString(sanitizedCmdBuf, keyaliasPasswordStr, placeHolder);
					}
				}
				
				Rtt_Log("Build: running: %s\n", sanitizedCmdBuf.c_str());
			}

#if defined(Rtt_WIN_ENV)
			gradleGo.append(" < NUL ");
#else
			gradleGo.append(" < /dev/null ");
#endif

#if !defined(Rtt_NO_GUI)
			gradleGo.insert(0, "(");
			gradleGo.append(") > ");
			std::string gradleLogFile(tmpDir);
			gradleLogFile.append(LUA_DIRSEP);
			gradleLogFile.append("gradleLogFile.log");
			gradleGo.append(EscapeArgument(gradleLogFile.c_str()));
			gradleGo.append(" 2>&1 ");
#endif

#if defined(Rtt_WIN_ENV)
			gradleGo.insert(0, "\"");
			gradleGo.append("\"");
#if defined(Rtt_NO_GUI)
			result = system(gradleGo.c_str());
#else
			gradleGo.insert(0, "CMD /C ");
			result = system_hidden(gradleGo.c_str());
#endif
#else
			result = system(gradleGo.c_str());
#endif

#if !defined(Rtt_NO_GUI)
			if (debugBuildProcess >= 1 || result != 0)
			{
				FILE *log = Rtt_FileOpen(gradleLogFile.c_str(), "rb");
				if (log) {
					Rtt_FileSeek(log, 0, SEEK_END);
					long sz = Rtt_FileTell(log);
					Rtt_FileSeek(log, 0, SEEK_SET);
					char* buf = new char[sz + 1];
					long read = Rtt_FileRead(buf, sizeof(char), sz, log);
					buf[read] = 0;
					Rtt_Log("%s", buf);
					delete[] buf;
					Rtt_FileClose(log);
				}
				else 
				{
					Rtt_Log("%s", "Unable to open build log file");
				}
			}
#endif
		}
		
		// Clean up intermediate files
		String retainTmpDirStr;
		fServices.GetPreference( "retainBuildTmpDir", &retainTmpDirStr );
		if(Rtt_StringCompare(retainTmpDirStr, "1") != 0) {
        	rmdir( tmpDir );
		}
	}
	else
	{
		// Note that the failing mkdir() that brought us here is a member of the AndroidAppPackager class
		String tmpString;

		tmpString.Set("AndroidAppPackager::Build: failed to create temporary directory\n\n");
		tmpString.Append(tmpDir);
		tmpString.Append("\n");

		Rtt_TRACE_SIM( ( "%s", tmpString.GetString() ) );
		params->SetBuildMessage(tmpString.GetString());
	}

    // Indicate status in the console
    if (PlatformAppPackager::kNoError == result)
    {
		// This isn't an exception but Rtt_Log() is only defined for debug builds
        Rtt_LogException("Android build succeeded in %ld seconds", (time(NULL) - startTime));
    }
    else
    {
		Rtt_LogException("Android build failed (%d) after %ld seconds", result, (time(NULL) - startTime));
    }

	return result;
}

bool
AndroidAppPackager::VerifyConfiguration() const
{
	// TODO: Add code to check existence of various utilities
	return true;
}

/// Called when the "build.settings" file is being read.
/// @param L Pointer to the Lua state that has loaded the build settings table.
/// @param index The index to the "settings" table in the Lua stack.
void
AndroidAppPackager::OnReadingBuildSettings( lua_State *L, int index )
{
	// Fetch the "usesExpansionFile" flag in the "build.settings" file, if provided.
	lua_getfield( L, index, "android" );
	if (lua_istable( L, -1 ))
	{
		lua_getfield( L, -1, "usesExpansionFile" );
		if (lua_isboolean( L, -1 ))
		{
			fIsUsingExpansionFile = lua_toboolean( L, -1 ) ? true : false;
		}
		lua_pop( L, 1 );
	}
	lua_pop( L, 1 );
}

bool
AndroidAppPackager::CreateBuildProperties( const AppPackagerParams& params, const char *tmpDir )
{
	lua_State *L = fVM;
	lua_getglobal( L, "androidCreateProperties" ); Rtt_ASSERT( lua_isfunction( L, -1 ) );
	lua_pushstring( L, tmpDir );
	lua_pushstring( L, params.GetAppPackage() );
	lua_pushstring( L, params.GetSrcDir() );
	lua_pushinteger( L, ((AndroidAppPackagerParams&)params).GetVersionCode() );
	lua_pushstring( L, params.GetVersion() );
	lua_pushstring( L, params.GetTargetAppStoreName() );
	lua_pushstring( L, params.GetAppName() );

	bool result = Rtt_VERIFY( 0 == Lua::DoCall( L, 7, 1 ) );
	if ( ! lua_isnil( L, -1 ) )
	{
		Rtt_TRACE_SIM( ( "ERROR: Could not create build.properties:\n\t%s\n", lua_tostring( L, -1 ) ) );
		result = false;
	}
	return result;
}

// Takes the last folders off the text of a path. On macOS and Linux a ".." would be followed through a
// symbolic link instead, away from the folders beside the Simulator. Windows resolves it by the text.
static std::string
ParentFolder( std::string path, int levels )
{
	for ( ; levels > 0; levels-- )
	{
#if defined( Rtt_WIN_ENV )
		path.append( "\\.." );
#else
		path = path.substr( 0, path.rfind( '/' ) );
#endif
	}
	return path;
}

// Returns the first "Native/Corona/android" folder that exists, or an empty string.
static std::string
FindNativeAndroidFolder( const std::string& resourcesDir )
{
#if !defined( Rtt_WIN_ENV )
	// The account's home, whatever $HOME says.
	const struct passwd *account = getpwuid( getuid() );
	const std::string home = ( account && account->pw_dir ) ? account->pw_dir : "";
#endif

	const std::string candidates[] = {
		ParentFolder( resourcesDir, 1 ) + "/Native/Corona/android",
		ParentFolder( resourcesDir, 3 ) + "/Native/Corona/android",
		ParentFolder( resourcesDir, 5 ) + "/android",
#if !defined( Rtt_WIN_ENV )
		home + "/Library/Application Support/Corona/Native/Corona/android",
#endif
		resourcesDir + "/Native/Corona/android",
	};
	for ( std::string candidate : candidates )
	{
		if ( Rtt_FileExists( candidate.c_str() ) )
		{
#if defined( Rtt_WIN_ENV )
			// The path of the template goes to 7za.exe, whose separator is the backslash.
			ReplaceString( candidate, "/", "\\" );
#endif
			return candidate;
		}
	}
	return std::string();
}

// Writes the two text files of a Live Build. Returns what failed, or an empty string.
static std::string
WriteLiveBuildFiles( lua_State *L, const char *tmpDir, const char *srcDir )
{
	std::string failure;
	const int top = lua_gettop( L );

	lua_getglobal( L, "androidWriteLiveBuildManifest" ); Rtt_ASSERT( lua_isfunction( L, -1 ) );
	lua_pushstring( L, tmpDir );
	lua_pushstring( L, srcDir );

	// DoCall() logs the text of a Lua error and takes it off the stack.
	if ( 0 != Lua::DoCall( L, 2, 1 ) )
	{
		failure = "failed to write the Live Build files, see the log";
	}
	else if ( ! lua_isnil( L, -1 ) )
	{
		const char *message = lua_tostring( L, -1 );
		failure = std::string( "failed to write the Live Build files: " ) + ( message ? message : "unknown error" );
	}

	lua_settop( L, top );
	return failure;
}

// Runs a command and returns its exit code. On Windows it has to be one program with its arguments:
// the Simulator starts it without a shell.
static int
RunStep( const std::string& command, int debugBuildProcess )
{
#if defined( Rtt_WIN_ENV )
	WinString commandLine;
	commandLine.SetUTF8( command.c_str() );
#if defined( Rtt_NO_GUI )
	std::wstring consoleCommand( commandLine.GetUTF16() );
	if (debugBuildProcess <= 1)
	{
		consoleCommand.append( L" > nul" );
	}
	return WinConsolePlatform::RunSystemCommand( consoleCommand );
#else
	Interop::Ipc::CommandLine::SetOutputCaptureEnabled( true );
	Interop::Ipc::CommandLineRunResult result = Interop::Ipc::CommandLine::RunUntilExit( commandLine.GetUTF16() );
	if (debugBuildProcess > 1 || 0 != result.GetExitCode())
	{
		Rtt_Log( "%s", result.GetOutput().c_str() );
	}
	CSimulatorApp *app = (CSimulatorApp *)AfxGetApp();
	return ( app && app->IsStopBuildRequested() ) ? -1 : result.GetExitCode();
#endif
#else
	return system( command.c_str() );
#endif
}

char *
AndroidAppPackager::Prepackage( AppPackagerParams * params, const char * tmpDir )
{
	char* result = NULL;
	int iresult = -1;

	Rtt_ASSERT( params );

	// Convert build.settings into build.properties
	// And run Android specific pre package script
	String debugBuildProcessPref;
	int debugBuildProcess = 0;
	fServices.GetPreference("debugBuildProcess", &debugBuildProcessPref);

	if (!debugBuildProcessPref.IsEmpty())
	{
		debugBuildProcess = (int)strtol(debugBuildProcessPref.GetString(), (char **)NULL, 10);
	}
	else
	{
		debugBuildProcess = 0;
	}

	if (debugBuildProcess > 0)
	{
		Rtt_Log("Prepackage: Compiling Lua ...");
	}
	
	if ( CompileScripts( params, tmpDir ) && CreateBuildProperties( * params, tmpDir ) )
	{
		if (! Rtt_StringIsEmpty(GetSplashImageFile()))
		{
			// Note: this logic (copying the splash screen image to the root of the tmp directory) needs
			// to match the logic in buildsys-worker/tools/build3_output_android.sh on the build server
			String splashImageFilename, tmpSplashPath, tmpFilename, tmpDstFilename;
			splashImageFilename.Set(params->GetSrcDir());
			splashImageFilename.AppendPathComponent(GetSplashImageFile());
			tmpSplashPath.Set(GetSplashImageFile());
			tmpFilename.Set(tmpSplashPath.GetLastPathComponent());
			tmpDstFilename.Set(tmpDir);
			tmpDstFilename.AppendPathComponent(tmpFilename);

			if (! Rtt_CopyFile( splashImageFilename, tmpDstFilename ))
			{
				String tmpString;
				tmpString.Set("ERROR: failed to copy splashScreen.image file: ");
				tmpString.Append(GetSplashImageFile());
				//Rtt_Log("%s", tmpString.GetString());
				params->SetBuildMessage( tmpString );

				return NULL;
			}
		}

		if (debugBuildProcess > 0)
		{
			Rtt_Log("Prepackage: Building server data file");
		}

		std::string failure;
		if (params->IsLiveBuild())
		{
			failure = WriteLiveBuildFiles( fVM, tmpDir, params->GetSrcDir() );
		}

		const std::string nativeDir = FindNativeAndroidFolder( fResourcesDir.GetString() );
		if (failure.empty() && nativeDir.empty())
		{
			failure = "Corona Native was not found: there is no Native/Corona/android folder for ";
			failure.append( fResourcesDir.GetString() );
		}

		const std::string templateZip = nativeDir + LUA_DIRSEP "resource" LUA_DIRSEP "android-template.zip";
		const std::string gradleLibs = nativeDir + LUA_DIRSEP "lib" LUA_DIRSEP "gradle";
		const std::string tmpDirStr = EscapeArgument( tmpDir );
		auto run = [&]( const std::string& command, const std::string& message )
		{
			if (! failure.empty())
			{
				return;
			}
			if (debugBuildProcess > 1)
			{
				Rtt_Log("Prepackage: running: %s\n", command.c_str());
			}
			if (0 != RunStep( command, debugBuildProcess ))
			{
				failure = message;
			}
		};

#if defined( Rtt_WIN_ENV )

		const std::string tmpDirPath = tmpDir;
		const std::string zipToolStr = EscapeArgument( ParentFolder( fResourcesDir.GetString(), 1 ) + "\\7za.exe" );

		run( zipToolStr + " x -y " + EscapeArgument( templateZip ) + " -o" + tmpDirStr,
			"failed to unpack the Android template " + templateZip );
		if (failure.empty())
		{
			const std::string appLibs = tmpDirPath + "\\template\\app\\libs";
			CopyDirectoryTreeSettings settings{};
			settings.ParamsPointer = params;
			settings.SourceDirectoryPath = gradleLibs.c_str();
			settings.DestinationDirectoryPath = appLibs.c_str();
			if (! CopyDirectoryTree( settings ))
			{
				failure = "failed to copy the Android libraries from " + gradleLibs;
				if (! Rtt_StringIsEmpty( params->GetBuildMessage() ))
				{
					failure.append( "\n" );
					failure.append( params->GetBuildMessage() );
				}
			}
		}
		run( zipToolStr + " a -tzip " + EscapeArgument( tmpDirPath + "\\input.zip" ) + " " + EscapeArgument( tmpDirPath + "\\*" )
				+ " -x!resource.car",
			"failed to create input.zip in " + tmpDirPath );

#else

		const std::string appLibsStr = tmpDirStr + "/template/app/libs";

		// "unzip" finds a damaged template, which "ditto" does not. But on macOS "unzip" would copy a
		// quarantine mark of the template to gradlew and setup.sh, which have to run.
		const std::string templateZipStr = EscapeArgument( templateZip );

		const struct { std::string command; std::string failure; } steps[] = {
			{
#if defined( Rtt_LINUX_ENV )
				"/usr/bin/unzip -tqq " + templateZipStr + " && /usr/bin/unzip -qq -o " + templateZipStr + " -d " + tmpDirStr,
#else
				"/usr/bin/unzip -tqq " + templateZipStr + " && /usr/bin/ditto -x -k --noqtn " + templateZipStr + " " + tmpDirStr,
#endif
				"failed to unpack the Android template " + templateZip
			},
			{
				"/bin/chmod a+x " + tmpDirStr + "/template/gradlew " + tmpDirStr + "/template/setup.sh",
				"failed to make gradlew and setup.sh of the Android template executable"
			},
			{
				"/bin/mkdir -p " + appLibsStr + " && /bin/cp -RL " + EscapeArgument( gradleLibs + "/." ) + " " + appLibsStr,
				"failed to copy the Android libraries from " + gradleLibs
			},
			{
#if defined( Rtt_LINUX_ENV )
				// Nothing reads the file, and Linux may not have "zip".
				"cd " + tmpDirStr + " && { test ! -x /usr/bin/zip || /usr/bin/zip -qr input.zip . -x resource.car; }",
#else
				"cd " + tmpDirStr + " && /usr/bin/zip -qr input.zip . -x resource.car",
#endif
				"failed to create input.zip in " + std::string( tmpDir )
			},
		};
		for ( const auto& step : steps )
		{
			run( step.command, step.failure );
		}

#endif // Rtt_WIN_ENV

		if (failure.empty())
		{
			iresult = 0;
		}
		else
		{
			failure.insert( 0, "ERROR: " );
			Rtt_Log("%s\n", failure.c_str());
			params->SetBuildMessage( failure.c_str() );
		}

		if ( iresult == 0 )
		{
			const char kDstName[] = "input.zip";
			size_t resultLen = strlen( tmpDir ) + strlen( kDstName ) + sizeof( LUA_DIRSEP );
			result = (char *) malloc( resultLen + 1 );
			snprintf( result, resultLen, "%s" LUA_DIRSEP "%s", tmpDir, kDstName );
		}
	}

	return result;
}


// ----------------------------------------------------------------------------

} // namespace Rtt

// ----------------------------------------------------------------------------

