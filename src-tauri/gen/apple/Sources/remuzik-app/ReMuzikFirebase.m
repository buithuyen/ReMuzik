// Firebase for ReMuzik (Core + Analytics + Crashlytics + Remote Config).
//
// tao owns the UIApplicationDelegate, so there is no `didFinishLaunching` of ours to configure
// from. A `+load` observer does it instead, the same way ReMuzikCarPlay.m hooks the scene routing.
// `GoogleService-Info.plist` is gitignored; a checkout without it still builds and launches, it
// just runs without Firebase.
#import <UIKit/UIKit.h>
#import <FirebaseCore/FirebaseCore.h>
#import <FirebaseRemoteConfig/FirebaseRemoteConfig.h>

// Exported by the Rust side (src/flags.rs). Linked directly, as the CarPlay bridge does.
extern void remuzik_rc_updated(void);
extern void remuzik_fb_log(const char *msg);

static void FBLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void FBLog(NSString *fmt, ...) {
    va_list args; va_start(args, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    NSLog(@"[Firebase] %@", msg);
    remuzik_fb_log(msg.UTF8String);
}

@interface ReMuzikFirebase : NSObject
@end

@implementation ReMuzikFirebase

+ (void)load {
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                    object:nil queue:nil
                                                usingBlock:^(NSNotification *note) { [self configure]; }];
}

+ (void)configure {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *path = [NSBundle.mainBundle pathForResource:@"GoogleService-Info" ofType:@"plist"];
        if (!path) {
            FBLog(@"GoogleService-Info.plist not bundled; Firebase is off");
            return;
        }
        [FIRApp configure];
        FBLog(@"configured: project=%@ app=%@ bundle=%@", FIRApp.defaultApp.options.projectID, FIRApp.defaultApp.options.googleAppID, FIRApp.defaultApp.options.bundleID);
        [self startRemoteConfig];
    });
}

// Remote feature flags (src/flags.rs). Last activated values persist on disk, so a cold launch with
// no network still honours the previous switch. Rust reads them through remuzik_rc_bool below and
// is told about changes through remuzik_rc_updated, which it exports.
+ (void)startRemoteConfig {
    FIRRemoteConfig *rc = FIRRemoteConfig.remoteConfig;
    FIRRemoteConfigSettings *settings = [[FIRRemoteConfigSettings alloc] init];
#if DEBUG
    settings.minimumFetchInterval = 0;
#else
    settings.minimumFetchInterval = 3600;
#endif
    rc.configSettings = settings;

    [self fetch];
    [rc addOnConfigUpdateListener:^(FIRRemoteConfigUpdate *update, NSError *error) {
        if (error) { FBLog(@"remote config listener error: %@", error.localizedDescription); return; }
        [FIRRemoteConfig.remoteConfig activateWithCompletion:^(BOOL changed, NSError *err) {
            if (!err) [self notifyRust];
        }];
    }];
    // A phone that stayed in the background for hours should not wait for the next launch.
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillEnterForegroundNotification
                                                    object:nil queue:nil
                                                usingBlock:^(NSNotification *note) { [self fetch]; }];
}

+ (void)fetch {
    [FIRRemoteConfig.remoteConfig fetchAndActivateWithCompletionHandler:^(FIRRemoteConfigFetchAndActivateStatus status, NSError *error) {
        if (error) { FBLog(@"remote config fetch FAILED: %@ (code %ld)", error.localizedDescription, (long)error.code); return; }
        FBLog(@"remote config fetch ok: %@, last fetch status %ld", status == FIRRemoteConfigFetchAndActivateStatusSuccessFetchedFromRemote ? @"new values activated" : @"already current", (long)FIRRemoteConfig.remoteConfig.lastFetchStatus);
        [self notifyRust];
    }];
}

+ (void)notifyRust {
    remuzik_rc_updated();
}

@end

// `int remuzik_rc_bool(const char *key, int fallback)`: the flag's value, or `fallback` when
// Firebase is off or the key was never set in the console (source "static").
// `used`: Rust finds this by dlsym, so nothing references it for the linker to see.
__attribute__((used)) int remuzik_rc_bool(const char *key, int fallback) {
    if (!FIRApp.defaultApp) return fallback;
    FIRRemoteConfigValue *v = [FIRRemoteConfig.remoteConfig configValueForKey:@(key)];
    if (v.source == FIRRemoteConfigSourceStatic) return fallback;
    return v.boolValue ? 1 : 0;
}
