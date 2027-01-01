#ifndef WSOCKET_H
#define WSOCKET_H
/*=========================================================================*\
* Socket compatibilization module for Win32
* LuaSocket toolkit
\*=========================================================================*/

/*
* If project does not target a specific Windows desktop OS version, then target Windows XP.
* When targeting XP, inet_pton() function won't be defined in "WS2tcpip.h" file,
* forcing the LuaSocket library to use its internal implementation.
*/
#if !defined(WINVER) && !defined(_WIN32_WINNT)
#define WINVER 0x0501
#define _WIN32_WINNT WINVER
#endif

/*=========================================================================*\
* WinSock include files
\*=========================================================================*/
#include <winsock2.h>
#include <ws2tcpip.h>

typedef int socklen_t;
typedef SOCKADDR_STORAGE t_sockaddr_storage;
typedef SOCKET t_socket;
typedef t_socket *p_socket;

#ifndef IPV6_V6ONLY
#define IPV6_V6ONLY 27
#endif

#define SOCKET_INVALID (INVALID_SOCKET)

#ifndef SO_REUSEPORT
#define SO_REUSEPORT SO_REUSEADDR
#endif

#ifndef AI_NUMERICSERV
#define AI_NUMERICSERV (0)
#endif

/* Returns the message of gai_strerror() as a UTF-8 string. */
char* wsocket_gai_strerror_utf8(int errorCode);

#endif /* WSOCKET_H */
