#import "AppDelegate.h"
#import <CoreAudio/CoreAudio.h>
@interface AppDelegate (LockTesting)
- (NSArray *)inputDevices;
- (AudioDeviceID)systemInputDevice;
- (OSStatus)setSystemInputDevice:(AudioDeviceID)device;
- (BOOL)reconcileInputLock;
- (void)pollInputLock;
- (void)rebuildMenu;
- (void)deviceSelected:(NSMenuItem *)item;
- (void)listDevices;
@end
@interface LockProbe : AppDelegate
@property NSArray *devices;
@property AudioDeviceID current;
@property OSStatus writeError;
@property BOOL deferWrite;
@property NSInteger writes;
@property NSInteger menuRebuilds;
@end
@implementation LockProbe
- (NSArray *)inputDevices { return self.devices; }
- (AudioDeviceID)systemInputDevice { return self.current; }
- (OSStatus)setSystemInputDevice:(AudioDeviceID)device {
    self.writes++;
    if (!self.writeError && !self.deferWrite) self.current = device;
    return self.writeError;
}
- (void)rebuildMenu { self.menuRebuilds++; }
@end
static NSDictionary *Input(UInt32 device, NSString *uid, BOOL builtIn) {
    return @{@"id": @(device), @"uid": uid, @"name": @"Microphone", @"builtIn": @(builtIn)};
}
void RunInputLockTests(void) {
    NSString *suite = [@"Static.Tests." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *prefs = [[NSUserDefaults alloc] initWithSuiteName:suite];
    LockProbe *probe = [LockProbe new];
    [probe setValue:prefs forKey:@"defaults"];
    // Legacy IDs are migrated to a persistent UID.
    [prefs setInteger:88 forKey:@"Device"];
    probe.devices = @[Input(88, @"builtin", YES), Input(99, @"headset", NO)];
    probe.current = 99;
    [probe pollInputLock];
    NSCAssert(probe.current == 88 && probe.writes == 1, @"Must enforce selected input");
    NSCAssert([[prefs stringForKey:@"PreferredInputUID"] isEqualToString:@"builtin"], @"Must persist UID");
    NSInteger rebuilds = probe.menuRebuilds;
    [probe pollInputLock];
    NSCAssert(probe.writes == 1 && probe.menuRebuilds == rebuilds, @"Stable watchdog must not write or rebuild");
    // ID 88 is now a different device, and the same preferred mic becomes 89.
    probe.devices = @[Input(88, @"headset", NO), Input(89, @"builtin", YES)];
    probe.current = 88;
    [probe pollInputLock];
    NSCAssert(probe.current == 89, @"Must follow UID when numeric IDs are reused");
    // Disconnect must preserve preference instead of locking a different mic.
    probe.devices = @[Input(88, @"headset", NO)];
    probe.current = 88;
    NSInteger writes = probe.writes;
    [probe pollInputLock];
    NSCAssert(probe.writes == writes && [[probe valueForKey:@"lockStatus"] hasPrefix:@"Waiting"], @"Must wait for missing preferred mic");
    NSCAssert([[prefs stringForKey:@"PreferredInputUID"] isEqualToString:@"builtin"], @"Must retain preference while missing");
    // Reconnection works even if no device-change callback arrives.
    probe.devices = @[Input(90, @"builtin", YES), Input(88, @"headset", NO)];
    [probe pollInputLock];
    NSCAssert(probe.current == 90, @"Watchdog must recover missed reconnect events");
    // Writes can fail while CoreAudio is settling: report it, then retry.
    probe.current = 88; probe.writeError = kAudioHardwareIllegalOperationError;
    [probe pollInputLock];
    NSCAssert([[probe valueForKey:@"lockStatus"] hasPrefix:@"Microphone lock failed"], @"Must expose write errors");
    probe.writeError = noErr;
    [probe pollInputLock];
    NSCAssert(probe.current == 90 && [probe valueForKey:@"lockStatus"] == nil, @"Must recover after a transient failure");
    // A successful write may not take effect immediately.
    probe.current = 88; probe.deferWrite = YES;
    [probe pollInputLock];
    NSCAssert([[probe valueForKey:@"lockStatus"] hasPrefix:@"Locking"], @"Must verify the new default");
    probe.deferWrite = NO;
    [probe pollInputLock];
    NSCAssert(probe.current == 90, @"Must retry deferred writes");
    // Pause remains respected by background checks.
    [probe setValue:@YES forKey:@"paused"];
    probe.current = 88; writes = probe.writes;
    [probe pollInputLock];
    NSCAssert(probe.current == 88 && probe.writes == writes, @"Pause must prevent enforcement");
    [probe setValue:@NO forKey:@"paused"];
    [probe pollInputLock];
    NSCAssert(probe.current == 90, @"Resume must restore the lock");
    // Duplicate device names are safe because selection uses UID.
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:@"Microphone" action:nil keyEquivalent:@""];
    item.representedObject = @"headset";
    [probe deviceSelected:item];
    NSCAssert(probe.current == 88 && [[prefs stringForKey:@"PreferredInputUID"] isEqualToString:@"headset"], @"Selection must use UID");
    // Enumeration failures must not erase the selected device.
    probe.devices = nil; writes = probe.writes;
    [probe pollInputLock];
    NSCAssert(probe.writes == writes && [[probe valueForKey:@"lockStatus"] hasPrefix:@"Audio devices unavailable"], @"Must handle unavailable audio service safely");
    NSCAssert([[prefs stringForKey:@"PreferredInputUID"] isEqualToString:@"headset"], @"Audio restart must retain preference");
    [prefs removePersistentDomainForName:suite];
    NSLog(@"PASS: UID persistence, reconnect, retry, watchdog, pause, duplicate names, and audio service failure");
}
