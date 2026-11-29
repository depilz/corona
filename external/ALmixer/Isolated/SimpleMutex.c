#include "SimpleMutex.h"
#include <stdlib.h>

#if defined(DEBUG)
#include <stdio.h>
#define MUTEXDBG(x) printf x
#else
#define MUTEXDBG(x)
#endif

#if defined(_WIN32) && !defined(__CYGWIN32__)
		#include <windows.h>
		#include <winbase.h> /* For CreateMutex(), LockFile() */

		struct SimpleMutex
		{
			HANDLE nativeMutex;
		};


		SimpleMutex* SimpleMutex_CreateMutex()
		{
			SimpleMutex* simple_mutex = (SimpleMutex*)malloc(sizeof(SimpleMutex));
			if(NULL == simple_mutex)
			{
				MUTEXDBG(("Out of memory.\n"));				
				return NULL;		
			}
#if defined(WINAPI_FAMILY) && (WINAPI_FAMILY != WINAPI_FAMILY_DESKTOP_APP)
			simple_mutex->nativeMutex = CreateMutexExW(NULL, NULL, 0, SYNCHRONIZE);
#else
			simple_mutex->nativeMutex = CreateMutex(NULL, FALSE, NULL);
#endif
			if(NULL == simple_mutex->nativeMutex)
			{
				MUTEXDBG(("Out of memory.\n"));				
				free(simple_mutex);
				return NULL;		
			}
			return simple_mutex;
		}
		void SimpleMutex_DestroyMutex(SimpleMutex* simple_mutex)
		{
			if(NULL == simple_mutex)
			{
				return;
			}
			CloseHandle(simple_mutex->nativeMutex);
			free(simple_mutex);
		}
		/* This will return true if locking is successful, false if not.
		 */
		int SimpleMutex_LockMutex(SimpleMutex* simple_mutex)
		{
#ifdef DEBUG
			if(NULL == simple_mutex)
			{
				MUTEXDBG(("SimpleMutex_LockMutex was passed NULL\n"));	
				return 0;
			}
#endif
			return(
#if defined(WINAPI_FAMILY) && (WINAPI_FAMILY != WINAPI_FAMILY_DESKTOP_APP)
				WaitForSingleObjectEx(simple_mutex->nativeMutex, INFINITE, FALSE) != WAIT_FAILED
#else
				WaitForSingleObject(simple_mutex->nativeMutex, INFINITE) != WAIT_FAILED
#endif
			);
		}
		void SimpleMutex_UnlockMutex(SimpleMutex* simple_mutex)
		{
#ifdef DEBUG
			if(NULL == simple_mutex)
			{
				MUTEXDBG(("SimpleMutex_UnlockMutex was passed NULL\n"));	
				return;
			}
#endif
			ReleaseMutex(
				simple_mutex->nativeMutex
			);
		}

		struct SimpleSignal
		{
			HANDLE nativeEvent;
		};

		SimpleSignal* SimpleMutex_CreateSignal()
		{
			SimpleSignal* simple_signal = (SimpleSignal*)malloc(sizeof(SimpleSignal));
			if(NULL == simple_signal)
			{
				MUTEXDBG(("Out of memory.\n"));
				return NULL;
			}
#if defined(WINAPI_FAMILY) && (WINAPI_FAMILY != WINAPI_FAMILY_DESKTOP_APP)
			simple_signal->nativeEvent = CreateEventExW(NULL, NULL, 0, EVENT_MODIFY_STATE | SYNCHRONIZE);
#else
			simple_signal->nativeEvent = CreateEvent(NULL, FALSE, FALSE, NULL);
#endif
			if(NULL == simple_signal->nativeEvent)
			{
				MUTEXDBG(("Out of memory.\n"));
				free(simple_signal);
				return NULL;
			}
			return simple_signal;
		}
		void SimpleMutex_DestroySignal(SimpleSignal* simple_signal)
		{
			if(NULL == simple_signal)
			{
				return;
			}
			CloseHandle(simple_signal->nativeEvent);
			free(simple_signal);
		}
		void SimpleMutex_PostSignal(SimpleSignal* simple_signal)
		{
			SetEvent(simple_signal->nativeEvent);
		}
		/* Returns 1 if a post was consumed, 0 on timeout; timeout_ms < 0 waits forever. */
		int SimpleMutex_WaitSignal(SimpleSignal* simple_signal, int timeout_ms)
		{
			DWORD wait_ms = (timeout_ms < 0) ? INFINITE : (DWORD)timeout_ms;
			return(
#if defined(WINAPI_FAMILY) && (WINAPI_FAMILY != WINAPI_FAMILY_DESKTOP_APP)
				WaitForSingleObjectEx(simple_signal->nativeEvent, wait_ms, FALSE) == WAIT_OBJECT_0
#else
				WaitForSingleObject(simple_signal->nativeEvent, wait_ms) == WAIT_OBJECT_0
#endif
			);
		}
#else /* Assuming POSIX...maybe not a good assumption. */
		#include <pthread.h>
		#include <sys/time.h>

		struct SimpleMutex
		{
			pthread_mutex_t* nativeMutex;
		};

		SimpleMutex* SimpleMutex_CreateMutex()
		{
			int ret_val;
			SimpleMutex* simple_mutex = (SimpleMutex*)malloc(sizeof(SimpleMutex));
			if(NULL == simple_mutex)
			{
				MUTEXDBG(("Out of memory.\n"));				
				return NULL;		
			}
			simple_mutex->nativeMutex = (pthread_mutex_t*)malloc(sizeof(pthread_mutex_t));
			if(NULL == simple_mutex->nativeMutex)
			{
				MUTEXDBG(("Out of memory.\n"));
				free(simple_mutex);
				return NULL;		
			}

			ret_val = pthread_mutex_init(simple_mutex->nativeMutex, NULL);
			if(0 != ret_val)
			{
				free(simple_mutex->nativeMutex);
				free(simple_mutex);
				return NULL;
			}
			return simple_mutex;
		}
		void SimpleMutex_DestroyMutex(SimpleMutex* simple_mutex)
		{
			if(NULL != simple_mutex)
			{
				pthread_mutex_destroy(simple_mutex->nativeMutex);
				free(simple_mutex->nativeMutex);
				free(simple_mutex);
			}
		}
		/* This will return true if locking is successful, false if not.
		 * (This is the opposite of pthread_mutex_lock which returns 
		 * 0 for success.)
		 */
		int SimpleMutex_LockMutex(SimpleMutex* simple_mutex)
		{
#ifdef DEBUG
			if(NULL == simple_mutex)
			{
				MUTEXDBG(("SimpleMutex_LockMutex was passed NULL\n"));	
				return 0;
			}
#endif
			return(
				pthread_mutex_lock(
					simple_mutex->nativeMutex
				) == 0
			);
		}
		void SimpleMutex_UnlockMutex(SimpleMutex* simple_mutex)
		{
#ifdef DEBUG			
			if(NULL == simple_mutex)
			{
				MUTEXDBG(("SimpleMutex_LockMutex was passed NULL\n"));	
				return;
			}
#endif
			pthread_mutex_unlock(
				simple_mutex->nativeMutex
			);
		}

		struct SimpleSignal
		{
			pthread_mutex_t mutex;
			pthread_cond_t condition;
			int isPosted;
		};

		SimpleSignal* SimpleMutex_CreateSignal()
		{
			SimpleSignal* simple_signal = (SimpleSignal*)malloc(sizeof(SimpleSignal));
			if(NULL == simple_signal)
			{
				MUTEXDBG(("Out of memory.\n"));
				return NULL;
			}
			if(0 != pthread_mutex_init(&simple_signal->mutex, NULL))
			{
				free(simple_signal);
				return NULL;
			}
			if(0 != pthread_cond_init(&simple_signal->condition, NULL))
			{
				pthread_mutex_destroy(&simple_signal->mutex);
				free(simple_signal);
				return NULL;
			}
			simple_signal->isPosted = 0;
			return simple_signal;
		}
		void SimpleMutex_DestroySignal(SimpleSignal* simple_signal)
		{
			if(NULL != simple_signal)
			{
				pthread_cond_destroy(&simple_signal->condition);
				pthread_mutex_destroy(&simple_signal->mutex);
				free(simple_signal);
			}
		}
		void SimpleMutex_PostSignal(SimpleSignal* simple_signal)
		{
			pthread_mutex_lock(&simple_signal->mutex);
			simple_signal->isPosted = 1;
			pthread_cond_signal(&simple_signal->condition);
			pthread_mutex_unlock(&simple_signal->mutex);
		}
		static struct timespec Internal_DeadlineAfter(int timeout_ms)
		{
			struct timeval now;
			struct timespec deadline;
			gettimeofday(&now, NULL);
			deadline.tv_sec = now.tv_sec + timeout_ms / 1000;
			deadline.tv_nsec = now.tv_usec * 1000L + (timeout_ms % 1000) * 1000000L;
			if(deadline.tv_nsec >= 1000000000L)
			{
				deadline.tv_sec++;
				deadline.tv_nsec -= 1000000000L;
			}
			return deadline;
		}
		/* Returns 1 if a post was consumed, 0 on timeout; timeout_ms < 0 waits forever. */
		int SimpleMutex_WaitSignal(SimpleSignal* simple_signal, int timeout_ms)
		{
			struct timespec deadline = { 0, 0 };
			int ret_val = 0;
			int was_posted;
			if(timeout_ms >= 0)
			{
				deadline = Internal_DeadlineAfter(timeout_ms);
			}
			pthread_mutex_lock(&simple_signal->mutex);
			while((0 == simple_signal->isPosted) && (0 == ret_val))
			{
				if(timeout_ms < 0)
				{
					ret_val = pthread_cond_wait(&simple_signal->condition, &simple_signal->mutex);
				}
				else
				{
					ret_val = pthread_cond_timedwait(&simple_signal->condition, &simple_signal->mutex, &deadline);
				}
			}
			was_posted = simple_signal->isPosted;
			simple_signal->isPosted = 0;
			pthread_mutex_unlock(&simple_signal->mutex);
			return was_posted;
		}
#endif


