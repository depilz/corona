//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

#ifndef _Rtt_IPhoneExitReport_H__
#define _Rtt_IPhoneExitReport_H__

#import <Foundation/Foundation.h>
#import <MetricKit/MetricKit.h>

// Turns MetricKit's reports into "exitReport" events. Holds its implementation: include it from one source file only.

// ----------------------------------------------------------------------------

static NSNumber *
ExitReportSeconds( NSDate *date )
{
	return date ? @( (long long)date.timeIntervalSince1970 ) : nil;
}

// Fields are set with setValue:forKey:, which skips a nil value: what Apple does not give is absent.
static NSMutableDictionary *
ExitReportEvent( NSString *kind, NSDate *from, NSDate *to, NSString *appVersion )
{
	NSMutableDictionary *event = [NSMutableDictionary dictionary];
	[event setValue:@"exitReport" forKey:@"name"];
	[event setValue:kind forKey:@"kind"];
	[event setValue:ExitReportSeconds( from ) forKey:@"from"];
	[event setValue:ExitReportSeconds( to ) forKey:@"to"];
	[event setValue:appVersion forKey:@"appVersion"];
	return event;
}

static NSDictionary *
ExitReportForegroundCounts( MXForegroundExitData *data )
{
	if ( ! data )
	{
		return nil;
	}

	return @{
		@"normal" : @( data.cumulativeNormalAppExitCount ),
		@"memoryLimit" : @( data.cumulativeMemoryResourceLimitExitCount ),
		@"badAccess" : @( data.cumulativeBadAccessExitCount ),
		@"abnormal" : @( data.cumulativeAbnormalExitCount ),
		@"illegalInstruction" : @( data.cumulativeIllegalInstructionExitCount ),
		@"watchdog" : @( data.cumulativeAppWatchdogExitCount ),
	};
}

static NSDictionary *
ExitReportBackgroundCounts( MXBackgroundExitData *data )
{
	if ( ! data )
	{
		return nil;
	}

	return @{
		@"normal" : @( data.cumulativeNormalAppExitCount ),
		@"memoryLimit" : @( data.cumulativeMemoryResourceLimitExitCount ),
		@"badAccess" : @( data.cumulativeBadAccessExitCount ),
		@"abnormal" : @( data.cumulativeAbnormalExitCount ),
		@"illegalInstruction" : @( data.cumulativeIllegalInstructionExitCount ),
		@"watchdog" : @( data.cumulativeAppWatchdogExitCount ),
		@"memoryPressure" : @( data.cumulativeMemoryPressureExitCount ),
		@"cpuLimit" : @( data.cumulativeCPUResourceLimitExitCount ),
		@"lockedFile" : @( data.cumulativeSuspendedWithLockedFileExitCount ),
		@"backgroundTask" : @( data.cumulativeBackgroundTaskAssertionTimeoutExitCount ),
	};
}

static NSArray *
ExitReportEventsFromMetricPayloads( NSArray *payloads )
{
	NSMutableArray *events = [NSMutableArray array];
	for ( MXMetricPayload *payload in payloads )
	{
		MXAppExitMetric *exits = payload.applicationExitMetrics;
		if ( exits )
		{
			NSMutableDictionary *event = ExitReportEvent( @"exits", payload.timeStampBegin, payload.timeStampEnd, payload.latestApplicationVersion );
			[event setValue:ExitReportForegroundCounts( exits.foregroundExitData ) forKey:@"foreground"];
			[event setValue:ExitReportBackgroundCounts( exits.backgroundExitData ) forKey:@"background"];
			[events addObject:event];
		}
	}
	return events;
}

static NSArray *
ExitReportEventsFromDiagnosticPayloads( NSArray *payloads )
{
	NSMutableArray *events = [NSMutableArray array];
	for ( MXDiagnosticPayload *payload in payloads )
	{
		for ( MXCrashDiagnostic *crash in payload.crashDiagnostics )
		{
			NSMutableDictionary *event = ExitReportEvent( @"crash", payload.timeStampBegin, payload.timeStampEnd, crash.applicationVersion );
			[event setValue:crash.signal forKey:@"signal"];
			[event setValue:crash.exceptionType forKey:@"exceptionType"];
			[event setValue:crash.exceptionCode forKey:@"exceptionCode"];
			[event setValue:crash.terminationReason forKey:@"terminationReason"];
			[events addObject:event];
		}

		for ( MXHangDiagnostic *hang in payload.hangDiagnostics )
		{
			NSMutableDictionary *event = ExitReportEvent( @"hang", payload.timeStampBegin, payload.timeStampEnd, hang.applicationVersion );
			NSMeasurement *duration = [hang.hangDuration measurementByConvertingToUnit:NSUnitDuration.seconds];
			[event setValue:( duration ? @( duration.doubleValue ) : nil ) forKey:@"duration"];
			[events addObject:event];
		}
	}
	return events;
}

// ----------------------------------------------------------------------------

// Call startWithHandler: and stop on the main thread, where the handler runs too. After stop it does not run again.
@interface CoronaExitReportSubscriber : NSObject< MXMetricManagerSubscriber >

- (void)startWithHandler:(void (^)( NSDictionary *event ))handler;
- (void)stop;

@end

@interface CoronaExitReportSubscriber()

@property (nonatomic, copy) void (^handler)( NSDictionary *event );

@end

@implementation CoronaExitReportSubscriber

- (void)startWithHandler:(void (^)( NSDictionary *event ))handler
{
	self.handler = handler;
	[[MXMetricManager sharedManager] addSubscriber:self];
}

- (void)stop
{
	[[MXMetricManager sharedManager] removeSubscriber:self];
	self.handler = nil;
}

- (void)dealloc
{
	[_handler release];
	[super dealloc];
}

// MetricKit calls the next two on a background queue.
- (void)didReceiveMetricPayloads:(NSArray< MXMetricPayload * > *)payloads
{
	[self deliver:ExitReportEventsFromMetricPayloads( payloads )];
}

- (void)didReceiveDiagnosticPayloads:(NSArray< MXDiagnosticPayload * > *)payloads
{
	[self deliver:ExitReportEventsFromDiagnosticPayloads( payloads )];
}

- (void)deliver:(NSArray *)events
{
	dispatch_async( dispatch_get_main_queue(), ^
	{
		for ( NSDictionary *event in events )
		{
			// Retained because the handler can call stop, which releases it, while it runs.
			void (^handler)( NSDictionary * ) = [[self.handler retain] autorelease];
			if ( handler )
			{
				handler( event );
			}
		}
	});
}

@end

// ----------------------------------------------------------------------------

#endif // _Rtt_IPhoneExitReport_H__
