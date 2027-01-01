//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////


//
// TODO: Move this into platform/shared (this is not used by librtt)
//

#include "Core/Rtt_Build.h"
#include "Core/Rtt_String.h"
#include "Rtt_JavaHost.h"

#ifdef Rtt_WIN_ENV
#include "windows.h"
#include "shellapi.h"  // ShellExecute()
#include "WinString.h"
#include "Resource.h"  // error string ids
#ifdef Rtt_NO_GUI
#include "Rtt_WinConsolePlatform.h"
#else
#include "Interop/ApplicationServices.h"
#endif

#endif // Rtt_WIN_ENV


namespace Rtt {

bool JavaHost::IsJavaInstalled()
{
#if Rtt_MAC_ENV

    const char *failureText = "No Java runtime present";
    Rtt::String cmdResult;
    FILE *pipeFP = popen("2>&1 /usr/libexec/java_home --task JNI", "r");

    if (pipeFP != NULL)
    {
        char buf[BUFSIZ];

        while (fgets(buf, BUFSIZ, pipeFP) != NULL)
        {
            cmdResult.Append(buf);
        }

        pclose(pipeFP);
    }

    return (strstr(cmdResult.GetString(), failureText) == NULL);

#elif Rtt_WIN_ENV

    return (JavaHost::GetJrePath() != NULL);

#endif
}

#ifdef Rtt_WIN_ENV

#define JAVA_REGISTRY_VERSION     _T("CurrentVersion")

#define JDK_REGISTRY_LOCATION    _T("Software\\JavaSoft\\Java Development Kit")
#define JRE_REGISTRY_LOCATION    _T("Software\\JavaSoft\\Java Runtime Environment")
#define JDK_REGISTRY_LOCATION2    _T("Software\\JavaSoft\\JDK")
#define JRE_REGISTRY_LOCATION2    _T("Software\\JavaSoft\\JRE")
#define JDK_REGISTRY_JAVAHOME    _T("JavaHome")

// Look for JRE registry entry, return RuntimeLib
static bool JavaRegistryLookup( LPCTSTR sLocation, LPCTSTR sKey, WinString* pstrValue )
{
	LONG lResult;
    bool bResult = false;

    if( NULL == pstrValue )
        return false;

	HKEY hJreVersionKey = NULL;

	// search for 32 bit registry
	lResult = RegOpenKeyEx(HKEY_LOCAL_MACHINE, sLocation, 0, KEY_READ, &hJreVersionKey);
    if ((ERROR_SUCCESS == lResult) && (NULL != hJreVersionKey))
	{
		// Get value size
		DWORD dwType=REG_NONE;
		DWORD dwCount=0;
		LONG lResult = RegQueryValueEx(hJreVersionKey, sKey, NULL, &dwType,
			NULL, &dwCount);
		if (lResult == ERROR_SUCCESS && dwType == REG_SZ)
		{
			// Get value
			(*pstrValue).Expand( dwCount/sizeof(TCHAR) );
			lResult = RegQueryValueEx(hJreVersionKey, sKey, NULL, &dwType,
				(LPBYTE)(*pstrValue).GetBuffer(), &dwCount);
			if (lResult == ERROR_SUCCESS && dwType == REG_SZ)
               bResult = true;
		}
		RegCloseKey(hJreVersionKey);
		return bResult;
	}

	// search for 64 bit registry
	lResult = RegOpenKeyEx(HKEY_LOCAL_MACHINE, sLocation, 0, KEY_READ | KEY_WOW64_64KEY, &hJreVersionKey);
    if ((ERROR_SUCCESS == lResult) && (NULL != hJreVersionKey))
	{
		// Get value size
		DWORD dwType=REG_NONE;
		DWORD dwCount=0;
		LONG lResult = RegQueryValueEx(hJreVersionKey, sKey, NULL, &dwType,
			NULL, &dwCount);
		if (lResult == ERROR_SUCCESS && dwType == REG_SZ)
		{
			// Get value
			(*pstrValue).Expand( dwCount/sizeof(TCHAR) );
			lResult = RegQueryValueEx(hJreVersionKey, sKey, NULL, &dwType,
				(LPBYTE)(*pstrValue).GetBuffer(), &dwCount);
			if (lResult == ERROR_SUCCESS && dwType == REG_SZ)
               bResult = true;
		}
		RegCloseKey(hJreVersionKey);
		return bResult;
	}

	return bResult;
}

static bool CopyJavaRuntimeRegistryKeyPathTo(WinString* pPath)
{
    if (pPath)
	{
        WinString versionName;
		if (JavaRegistryLookup(JRE_REGISTRY_LOCATION, JAVA_REGISTRY_VERSION, &versionName))
		{
			pPath->SetTCHAR(JRE_REGISTRY_LOCATION);
			pPath->Append("\\");
			pPath->Append(versionName.GetUTF8());
			return true;
		}

		if (JavaRegistryLookup(JRE_REGISTRY_LOCATION2, JAVA_REGISTRY_VERSION, &versionName))
		{
			pPath->SetTCHAR(JRE_REGISTRY_LOCATION);
			pPath->Append("\\");
			pPath->Append(versionName.GetUTF8());
			return true;
		}
	}
	return false;
}

static bool CopyJavaDevelopmentKitRegistryKeyPathTo(WinString* pPath)
{
    if (pPath)
	{
        WinString versionName;
		if (JavaRegistryLookup(JDK_REGISTRY_LOCATION, JAVA_REGISTRY_VERSION, &versionName))
		{
			pPath->SetTCHAR(JDK_REGISTRY_LOCATION);
			pPath->Append("\\");
			pPath->Append(versionName.GetUTF8());
			return true;
		}

		if (JavaRegistryLookup(JDK_REGISTRY_LOCATION2, JAVA_REGISTRY_VERSION, &versionName))
		{
			pPath->SetTCHAR(JDK_REGISTRY_LOCATION2);
			pPath->Append("\\");
			pPath->Append(versionName.GetUTF8());
			return true;
		}
	}
	return false;
}

LPCTSTR GetApplicationPath()
{
#ifdef Rtt_NO_GUI
	static std::wstring ret = WinConsolePlatform::GetDirectoryPath();
	return ret.c_str();
#else
	return Interop::ApplicationServices::GetDirectoryPath();
#endif
}

bool CheckDirExists(LPCTSTR dirName)
{
	WIN32_FIND_DATA  data;
	HANDLE handle = FindFirstFile(dirName, &data);
	if (handle != INVALID_HANDLE_VALUE)
	{
		FindClose(handle);
		return (0 != (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY));
	}
	return false;
}

// Fetches the Java Development Kit's JavaHome in registry.
const char *JavaHost::GetJdkPath()
{
	static char s_sJdkJavaHome[MAX_PATH] = "";

    if( s_sJdkJavaHome[0] == '\0' )
	{
		// try to find bunled JRE
		TCHAR buffer[MAX_PATH] = _T("");
		WinString rootPath;
		GetFullPathName(_T("jre"), MAX_PATH, buffer, NULL);
		if (buffer[0] && CheckDirExists(buffer)) {
			rootPath.SetTCHAR(buffer);
			strcpy_s(s_sJdkJavaHome, MAX_PATH, rootPath.GetUTF8());
			return s_sJdkJavaHome;
		}

		rootPath.SetUTF16(GetApplicationPath());
		rootPath.Append("\\jre");
		if (CheckDirExists(rootPath.GetUTF16())) {
			strcpy_s(s_sJdkJavaHome, MAX_PATH, rootPath.GetUTF8());
			return s_sJdkJavaHome;
		}

		rootPath.SetUTF16(GetApplicationPath());
		rootPath.Append("\\..\\..\\..\\..\\jre");
		GetFullPathName(rootPath.GetTCHAR(), MAX_PATH, buffer, NULL);
		if (CheckDirExists(rootPath.GetUTF16())) {
			rootPath.SetTCHAR(buffer);
			strcpy_s(s_sJdkJavaHome, MAX_PATH, rootPath.GetUTF8());
			return s_sJdkJavaHome;
		}

        WinString sRegistryKeyPath;
		WinString sValue;
		if (CopyJavaDevelopmentKitRegistryKeyPathTo(&sRegistryKeyPath))
		{
			if (JavaRegistryLookup(sRegistryKeyPath.GetTCHAR(), JDK_REGISTRY_JAVAHOME, &sValue))
			{
				strcpy_s(s_sJdkJavaHome, MAX_PATH, sValue.GetUTF8());
			}
		}
	}
    return s_sJdkJavaHome;
}

// Fetches the Java Runtime Environment's JavaHome in registry.
const char *JavaHost::GetJrePath()
{
	static char s_sJreJavaHome[MAX_PATH] = "";

    if( s_sJreJavaHome[0] == '\0' )
	{
		// try to find bunled JRE
		TCHAR buffer[MAX_PATH] = _T("");
		WinString rootPath;
		GetFullPathName(_T("jre\\jre"), MAX_PATH, buffer, NULL);
		if (buffer[0] && CheckDirExists(buffer)) {
			rootPath.SetTCHAR(buffer);
			strcpy_s(s_sJreJavaHome, MAX_PATH, rootPath.GetUTF8());
			return s_sJreJavaHome;
		}

		rootPath.SetUTF16(GetApplicationPath());
		rootPath.Append("\\jre\\jre");
		if (CheckDirExists(rootPath.GetUTF16())) {
			strcpy_s(s_sJreJavaHome, MAX_PATH, rootPath.GetUTF8());
			return s_sJreJavaHome;
		}

		rootPath.SetUTF16(GetApplicationPath());
		rootPath.Append("\\..\\..\\..\\..\\jre\\jre");
		GetFullPathName(rootPath.GetTCHAR(), MAX_PATH, buffer, NULL);
		if (CheckDirExists(rootPath.GetUTF16())) {
			rootPath.SetTCHAR(buffer);
			strcpy_s(s_sJreJavaHome, MAX_PATH, rootPath.GetUTF8());
			return s_sJreJavaHome;
		}

        WinString sRegistryKeyPath;
		WinString sValue;
		if (CopyJavaRuntimeRegistryKeyPathTo(&sRegistryKeyPath))
		{
			if (JavaRegistryLookup(sRegistryKeyPath.GetTCHAR(), JDK_REGISTRY_JAVAHOME, &sValue))
			{
				strcpy_s(s_sJreJavaHome, MAX_PATH, sValue.GetUTF8());
			}
		}
	}
    return s_sJreJavaHome;
}

#endif // Rtt_WIN_ENV


}  // namespace Rtt
