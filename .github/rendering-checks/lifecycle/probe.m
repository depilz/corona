// Present counter for the lifecycle check, injected into a template app on the iOS Simulator with
// SIMCTL_CHILD_DYLD_INSERT_LIBRARIES. It counts GL presents per application state, for Apple's GL
// (-[EAGLContext presentRenderbuffer:]) and for MetalANGLE (-[MGLLayer present]), and writes Documents/probe.log:
//
//   PROBE <seq> t=<seconds> pid=<pid> state=<Active|Inactive|Background> scene=<activation state> <event>
//
// scene is the UISceneActivationState of the first connected scene, -9 before one connects. Each notification
// (NOTE), command (CMD) and twice a second (tick) it writes a TOTALS line with the presents and displays per state
// and the Lua side's "frame=<n> suspend=<n> resume=<n>" from Documents/lua-state. Commands are Darwin
// notifications: probe.display, probe.vc, probe.cover, probe.uncover, probe.alert, probe.totals. It does nothing in
// any other app.
#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>
#import <objc/runtime.h>
#import <notify.h>

static NSString * const kBundleId = @"com.example.rendering-checks.lifecycle";
static const NSTimeInterval kTickSeconds = 0.5;

static int sequence;
static dispatch_source_t tick;
static int presents[3], displays[3];
static BOOL (*originalPresentRenderbuffer)(id, SEL, NSUInteger);
static BOOL (*originalLayerPresent)(id, SEL);
static void (*originalDisplay)(id, SEL);
static void (*originalMGLKDisplay)(id, SEL);

static NSString *DocumentPath(NSString *name)
{
	return [[NSHomeDirectory() stringByAppendingPathComponent:@"Documents"] stringByAppendingPathComponent:name];
}

static int CurrentState(void)
{
	return NSThread.isMainThread ? (int)UIApplication.sharedApplication.applicationState : UIApplicationStateActive;
}

static void Log(NSString *format, ...)
{
	va_list args;
	va_start(args, format);
	NSString *event = [[NSString alloc] initWithFormat:format arguments:args];
	va_end(args);

	NSString *state = @"offmain";
	long scene = -9;
	if (NSThread.isMainThread)
	{
		state = @[@"Active", @"Inactive", @"Background"][UIApplication.sharedApplication.applicationState];
		UIScene *first = UIApplication.sharedApplication.connectedScenes.anyObject;
		if (first) { scene = (long)first.activationState; }
	}
	NSString *line = [NSString stringWithFormat:@"PROBE %d t=%.3f pid=%d state=%@ scene=%ld %@\n",
		++sequence, CACurrentMediaTime(), getpid(), state, scene, event];
	FILE *f = fopen(DocumentPath(@"probe.log").UTF8String, "a");
	if (f) { fputs(line.UTF8String, f); fclose(f); }
}

static void LogTotals(const char *why)
{
	NSString *lua = [NSString stringWithContentsOfFile:DocumentPath(@"lua-state") encoding:NSUTF8StringEncoding error:nil];
	Log(@"TOTALS(%s) present A=%d I=%d B=%d display A=%d I=%d B=%d lua %@", why,
		presents[0], presents[1], presents[2], displays[0], displays[1], displays[2], lua ?: @"none");
}

static void CountPresent(void)
{
	int state = CurrentState();
	int n = ++presents[state];
	if (n <= 5 || n % 60 == 0 || state != UIApplicationStateActive) { Log(@"present #%d", n); }
}

static BOOL HookedPresentRenderbuffer(id self, SEL _cmd, NSUInteger target)
{
	CountPresent();
	return originalPresentRenderbuffer(self, _cmd, target);
}

static BOOL HookedLayerPresent(id self, SEL _cmd)
{
	CountPresent();
	return originalLayerPresent(self, _cmd);
}

static void CountDisplay(void)
{
	int state = CurrentState();
	int n = ++displays[state];
	if (n <= 5 || n % 60 == 0 || state != UIApplicationStateActive) { Log(@"display #%d", n); }
}

static void HookedDisplay(id self, SEL _cmd)
{
	CountDisplay();
	originalDisplay(self, _cmd);
}

static void HookedMGLKDisplay(id self, SEL _cmd)
{
	CountDisplay();
	originalMGLKDisplay(self, _cmd);
}

static BOOL Hook(const char *className, const char *selectorName, IMP hook, void **original)
{
	Class cls = objc_getClass(className);
	Method method = cls ? class_getInstanceMethod(cls, sel_registerName(selectorName)) : NULL;
	if (!method) { return NO; }
	*original = (void *)method_setImplementation(method, hook);
	Log(@"hooked -[%s %s]", className, selectorName);
	return YES;
}

static UIWindow *MainWindow(void)
{
	for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
	{
		if ([scene isKindOfClass:UIWindowScene.class]) { return ((UIWindowScene *)scene).windows.firstObject; }
	}
	return nil;
}

static UIView *FindView(UIView *view, Class cls)
{
	if ([view isKindOfClass:cls]) { return view; }
	for (UIView *child in view.subviews)
	{
		UIView *found = FindView(child, cls);
		if (found) { return found; }
	}
	return nil;
}

static void OnCommand(const char *name, dispatch_block_t action)
{
	int token;
	notify_register_dispatch(name, &token, dispatch_get_main_queue(), ^(int t) {
		Log(@"CMD %s", name);
		action();
	});
}

static void PresentController(dispatch_block_t completion)
{
	UIViewController *shown = [UIViewController new];
	shown.modalPresentationStyle = UIModalPresentationFullScreen;
	[MainWindow().rootViewController presentViewController:shown animated:NO completion:^{
		Log(@"presented");
		completion();
	}];
}

static void DismissController(const char *why)
{
	UIViewController *root = MainWindow().rootViewController;
	[root dismissViewControllerAnimated:NO completion:^{
		id paused = [root respondsToSelector:@selector(isPaused)] ? [root valueForKey:@"paused"] : @"unknown";
		Log(@"dismissed paused=%@", paused);
		LogTotals(why);
	}];
}

static void ObserveApplication(void)
{
	NSArray *names = @[UIApplicationDidFinishLaunchingNotification, UISceneWillConnectNotification,
		UIApplicationWillEnterForegroundNotification, UIApplicationDidBecomeActiveNotification,
		UIApplicationWillResignActiveNotification, UIApplicationDidEnterBackgroundNotification];
	for (NSString *name in names)
	{
		[NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
			Log(@"NOTE %@", note.name);
			LogTotals("note");
			// Keeps the process running in the background so it still answers commands there.
			if ([note.name isEqual:UIApplicationDidEnterBackgroundNotification])
			{
				[UIApplication.sharedApplication beginBackgroundTaskWithExpirationHandler:nil];
			}
		}];
	}
}

__attribute__((constructor)) static void Start(void)
{
	if (![NSBundle.mainBundle.bundleIdentifier isEqual:kBundleId]) { return; }

	Log(@"loaded");
	BOOL counted = Hook("EAGLContext", "presentRenderbuffer:", (IMP)HookedPresentRenderbuffer,
		(void **)&originalPresentRenderbuffer);
	counted |= Hook("MGLLayer", "present", (IMP)HookedLayerPresent, (void **)&originalLayerPresent);
	if (!counted) { Log(@"MISSING present"); }
	BOOL displayed = Hook("GLKView", "display", (IMP)HookedDisplay, (void **)&originalDisplay);
	displayed |= Hook("MGLKView", "display", (IMP)HookedMGLKDisplay, (void **)&originalMGLKDisplay);
	if (!displayed) { Log(@"MISSING display"); }

	ObserveApplication();
	OnCommand("probe.display", ^{
		UIView *view = FindView(MainWindow(), NSClassFromString(@"CoronaView"));
		Log(@"view=%@", view.class);
		[view performSelector:@selector(display)];
		LogTotals("after display");
	});
	OnCommand("probe.vc", ^{ PresentController(^{ DismissController("after vc"); }); });
	OnCommand("probe.cover", ^{ PresentController(^{ LogTotals("after cover"); }); });
	OnCommand("probe.uncover", ^{ DismissController("after uncover"); });
	OnCommand("probe.alert", ^{
		[UNUserNotificationCenter.currentNotificationCenter requestAuthorizationWithOptions:UNAuthorizationOptionAlert
			completionHandler:^(BOOL granted, NSError *error) {}];
	});
	OnCommand("probe.totals", ^{ LogTotals("cmd"); });

	tick = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
	dispatch_source_set_timer(tick, dispatch_time(DISPATCH_TIME_NOW, 0), (uint64_t)(kTickSeconds * NSEC_PER_SEC), 0);
	dispatch_source_set_event_handler(tick, ^{ LogTotals("tick"); });
	dispatch_resume(tick);
}
