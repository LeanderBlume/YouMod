// YouModDebug.x — opt-in diagnostics for headless / agent-driven testing.
//
// Enable at launch with the environment variable YOUMOD_DEBUG=1, e.g.:
//   xcrun devicectl device process launch --terminate-existing \
//     --device <UDID> --console com.google.ios.youtube
// (devicectl forwards DEVICECTL_CHILD_-prefixed env vars to the app, and
//  sign.sh --launch sets YOUMOD_DEBUG=1 that way.)
//
// Optional knobs:
//   YOUMOD_DEBUG_DELAY=<sec>   first view-tree dump (default 12)
//   YOUMOD_DEBUG_INTERVAL=<s>  repeating tree dumps (default 0 = off)
//
// Output: NSLog (stderr + os_log) AND a file in the app's tmp directory
// (youmod-debug.log) so evidence survives even when no console is attached —
// pull it with:
//   devicectl device copy from --device <UDID> \
//     --domain-type appDataContainer --domain-identifier com.google.ios.youtube \
//     --source tmp/youmod-debug.log --destination .

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>

@interface UIView (YouModDebugPrivate)
- (NSString *)recursiveDescription;
@end

static BOOL YMDDebugEnabled(void) {
    if (getenv("YOUMOD_DEBUG")) return YES;
    NSString *flag = [NSTemporaryDirectory() stringByAppendingPathComponent:@"youmod-debug"];
    return [[NSFileManager defaultManager] fileExistsAtPath:flag];
}

static void YMDDebugWrite(NSString *line) {
    static NSString *path = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"youmod-debug.log"];
    });
    NSString *out = [NSString stringWithFormat:@"%@\n", line];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!fh) {
        [out writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        return;
    }
    [fh seekToEndOfFile];
    [fh writeData:[out dataUsingEncoding:NSUTF8StringEncoding]];
    [fh closeFile];
}

static void YMDDebugEmit(NSString *tag, NSString *body) {
    NSString *ts = [NSDateFormatter localizedStringFromDate:[NSDate date]
                                                  dateStyle:NSDateFormatterNoStyle
                                                  timeStyle:NSDateFormatterMediumStyle];
    NSString *line = [NSString stringWithFormat:@"[%@][%@] %@", ts, tag, body];
    NSLog(@"[YouMod][debug]%@", line);
    YMDDebugWrite(line);
}

static void YMDDebugDumpPrefs(void) {
    NSDictionary *all = [[NSUserDefaults standardUserDefaults] dictionaryRepresentation];
    NSMutableString *out = [NSMutableString string];
    for (NSString *key in all) {
        if (![key.lowercaseString containsString:@"youmod"]) continue;
        [out appendFormat:@"\n  %@ = %@", key, all[key]];
    }
    YMDDebugEmit(@"prefs", [NSString stringWithFormat:@"stored prefs (%lu keys):%@",
                           (unsigned long)out.length, out]);
}

static void YMDDebugDumpTree(NSString *tag) {
    UIWindowScene *ws = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) { ws = (UIWindowScene *)scene; break; }
    }
    if (!ws) { YMDDebugEmit(tag, @"no window scene yet"); return; }
    UIWindow *key = nil;
    for (UIWindow *w in ws.windows) { if (w.isKeyWindow) { key = w; break; } }
    if (!key) key = ws.windows.firstObject;
    if (!key) { YMDDebugEmit(tag, @"no key window yet"); return; }
    NSString *tree = [key recursiveDescription] ?: @"<nil>";
    YMDDebugEmit(tag, [NSString stringWithFormat:@"keyWindow=%@ frame=%@ tree:\n%@",
                       key, NSStringFromCGRect(key.frame), tree]);
}

extern UIViewController *YouModAppViewController();

__attribute__((constructor)) static void YMDDebugInit(void) {
    // Always logged: definitive proof that the tweak dylib was actually loaded.
    NSLog(@"[YouMod][debug] YouMod.dylib loaded, debug mode: %s",
          YMDDebugEnabled() ? "ON" : "off");
    if (!YMDDebugEnabled()) return;

    const char *delayEnv = getenv("YOUMOD_DEBUG_DELAY");
    const char *intervalEnv = getenv("YOUMOD_DEBUG_INTERVAL");
    double delay = delayEnv ? atof(delayEnv) : 12.0;
    double interval = intervalEnv ? atof(intervalEnv) : 0.0;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        YMDDebugDumpTree(@"boot");
        YMDDebugDumpPrefs();
        // Unstick a pivot bar that a previous session left hidden (YouTube
        // persists the hidden state): force-show it once and log the result.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIViewController *appVC = YouModAppViewController();
            if (appVC) {
                YMDDebugEmit(@"unstick", @"calling showPivotBar");
                [appVC performSelector:@selector(showPivotBar)];
            }
            YMDDebugDumpTree(@"unstick");
        });
        if (interval > 0.0) {
            // Must be retained for the lifetime of the source, or GCD tears it down.
            static dispatch_source_t tickTimer;
            tickTimer = dispatch_source_create(
                DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            dispatch_source_set_timer(tickTimer, dispatch_walltime(NULL, 0),
                                      (uint64_t)(interval * NSEC_PER_SEC), 1 * NSEC_PER_SEC);
            dispatch_source_set_event_handler(tickTimer, ^{ YMDDebugDumpTree(@"tick"); });
            dispatch_resume(tickTimer);
            NSLog(@"[YouMod][debug] periodic tree dumps every %.1fs", interval);
        }
    });
}
