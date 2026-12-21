#import "AppDelegate.h"
#import <Carbon/Carbon.h>
#import <CoreAudio/CoreAudio.h>

@interface AppDelegate (MuteTesting)
- (void)configureMuteShortcut;
- (void)removeMuteShortcut;
- (void)toggleMute:(NSMenuItem *)item;
- (void)selectMuteShortcut:(NSMenuItem *)item;
- (NSMenuItem *)muteShortcutMenuItem;
- (OSStatus)handleMuteHotKeyEvent:(EventRef)event;
- (void)showMuteConfirmation:(NSString *)message;
@end

@interface MuteProbe : AppDelegate
@property BOOL muted;
@property BOOL unavailable;
@property BOOL unreadable;
@property BOOL failWrite;
@property BOOL deferWrite;
@property NSUInteger writes;
@property NSUInteger iconRefreshes;
@property NSString *message;
@property BOOL renderConfirmation;
@end
@implementation MuteProbe
- (AudioDeviceID)currentInputDevice { return 42; }
- (BOOL)deviceCanMute:(AudioDeviceID)device { return !self.unavailable; }
- (NSNumber *)inputMuteState:(AudioDeviceID)device { return self.unreadable ? nil : @(self.muted); }
- (BOOL)setInputMuted:(BOOL)mute device:(AudioDeviceID)device {
    NSCAssert(device == 42, @"Shortcut must use the existing selected-device path");
    self.writes++;
    if (!self.failWrite && !self.deferWrite) self.muted = mute;
    return !self.failWrite;
}
- (void)refreshStatusIcon { self.iconRefreshes++; }
- (void)rebuildMenu {}
- (void)showMuteConfirmation:(NSString *)message {
    self.message = message;
    if (self.renderConfirmation) [super showMuteConfirmation:message];
}
@end

static EventRef HotKeyEvent(UInt32 kind, UInt32 identifier, OSType signature) {
    EventRef event = NULL;
    NSCAssert(CreateEvent(NULL, kEventClassKeyboard, kind, GetCurrentEventTime(), 0, &event) == noErr, @"Create event");
    EventHotKeyID key = {signature, identifier};
    NSCAssert(SetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, sizeof(key), &key) == noErr, @"Set event ID");
    return event;
}
static void RunLoopFor(NSTimeInterval seconds) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (deadline.timeIntervalSinceNow > 0) {
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
}
void RunMuteShortcutTests(void) {
    NSString *suite = [@"Static.MuteTests." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *prefs = [[NSUserDefaults alloc] initWithSuiteName:suite];
    MuteProbe *probe = [MuteProbe new];
    [probe setValue:prefs forKey:@"defaults"];
    NSMenu *choices = [probe muteShortcutMenuItem].submenu;
    NSCAssert([choices itemAtIndex:0].state == NSControlStateValueOn, @"F5 must be the default");
    // Use the real menu target/action to select and register the fallback.
    NSMenuItem *fallback = [choices itemAtIndex:1];
    [NSApp sendAction:fallback.action to:fallback.target from:fallback];
    NSCAssert([[prefs stringForKey:@"MuteShortcut"] isEqualToString:@"control-option-m"], @"Persist the selection");
    NSCAssert([[probe valueForKey:@"muteShortcutError"] intValue] == noErr, @"Fallback registration failed");
    UInt32 identifier = [[probe valueForKey:@"muteHotKeyID"] unsignedIntValue];
    EventRef down = HotKeyEvent(kEventHotKeyPressed, identifier, 'StMu');
    for (int i = 0; i < 50; i++) [probe handleMuteHotKeyEvent:down];
    ReleaseEvent(down);
    NSCAssert(probe.writes == 0, @"Press and auto-repeat must not toggle");
    EventRef release = HotKeyEvent(kEventHotKeyReleased, identifier, 'StMu');
    // Exercise the installed Carbon event handler, not just toggleMute:.
    NSCAssert(SendEventToEventTarget(release, GetApplicationEventTarget()) == noErr, @"Dispatch shortcut");
    NSCAssert(probe.writes == 1 && probe.muted && [probe.message isEqualToString:@"Microphone muted"], @"Release must mute once");
    SendEventToEventTarget(release, GetApplicationEventTarget());
    NSCAssert(probe.writes == 2 && !probe.muted && [probe.message isEqualToString:@"Microphone unmuted"], @"Next activation must unmute");
    NSCAssert(probe.iconRefreshes == 2, @"Preserve the existing indicator refresh");
    [probe configureMuteShortcut];
    NSCAssert([probe handleMuteHotKeyEvent:release] == eventNotHandledErr, @"Ignore stale shortcut events after re-registration");
    ReleaseEvent(release);
    // Conflict is visible; no silent fallthrough to a different shortcut.
    [probe removeMuteShortcut];
    EventHotKeyRef conflict = NULL;
    EventHotKeyID other = {'Test', 99};
    NSCAssert(RegisterEventHotKey(kVK_ANSI_M, controlKey | optionKey, other, GetApplicationEventTarget(), 0, &conflict) == noErr, @"Create conflict");
    [probe configureMuteShortcut];
    NSCAssert([[probe valueForKey:@"muteShortcutError"] intValue] != noErr, @"Expose shortcut conflict");
    NSCAssert([[probe muteShortcutMenuItem].submenu.itemArray.lastObject.title hasPrefix:@"Unavailable"], @"Show registration error in menu");
    UnregisterEventHotKey(conflict);
    [probe configureMuteShortcut];
    NSCAssert([[probe valueForKey:@"muteShortcutError"] intValue] == noErr, @"Retry after conflict clears");
    choices = [probe muteShortcutMenuItem].submenu;
    NSCAssert([choices itemAtIndex:1].state == NSControlStateValueOn, @"Selection survives menu rebuild");
    [probe selectMuteShortcut:[choices itemAtIndex:2]];
    NSCAssert([[prefs stringForKey:@"MuteShortcut"] isEqualToString:@"off"], @"Off persists");
    release = HotKeyEvent(kEventHotKeyReleased, [[probe valueForKey:@"muteHotKeyID"] unsignedIntValue], 'StMu');
    NSCAssert([probe handleMuteHotKeyEvent:release] == eventNotHandledErr, @"Off unregisters shortcut");
    ReleaseEvent(release);

    NSMenuItem *mute = [[NSMenuItem alloc] initWithTitle:@"Mute microphone" action:@selector(toggleMute:) keyEquivalent:@""];
    mute.target = probe;
    [probe setValue:mute forKey:@"muteItem"];
    [NSApp sendAction:mute.action to:mute.target from:mute];
    NSCAssert(probe.muted && mute.state == NSControlStateValueOn, @"Menu still uses same mute action");
    probe.failWrite = YES;
    [probe toggleMute:nil];
    NSCAssert(probe.muted && mute.state == NSControlStateValueOn && [probe.message hasPrefix:@"Could not"], @"Never confirm a failed hardware write");
    probe.failWrite = NO; probe.deferWrite = YES;
    [probe toggleMute:nil];
    NSCAssert([probe.message hasPrefix:@"Could not"], @"Verify state after an apparently successful write");
    NSUInteger writes = probe.writes;
    probe.unreadable = YES;
    [probe toggleMute:nil];
    NSCAssert(probe.writes == writes && [probe.message hasPrefix:@"Cannot read"], @"Do not guess unreadable mute state");
    probe.unavailable = YES;
    [probe toggleMute:nil];
    NSCAssert(probe.writes == writes && [probe.message hasSuffix:@"unavailable"], @"Unsupported mic must not be written");

    // Exercise the real panel and timer without touching microphone hardware.
    probe.renderConfirmation = YES;
    NSWindow *previousKey = NSApp.keyWindow;
    [probe showMuteConfirmation:@"Microphone muted"];
    NSPanel *panel = [probe valueForKey:@"muteConfirmation"];
    NSCAssert(panel.visible && panel.ignoresMouseEvents && NSApp.keyWindow == previousKey, @"Confirmation must not steal focus or clicks");
    NSCAssert(panel.styleMask & NSWindowStyleMaskNonactivatingPanel, @"Panel must be nonactivating");
    RunLoopFor(0.9);
    [probe showMuteConfirmation:@"Microphone unmuted"];
    NSCAssert([probe valueForKey:@"muteConfirmation"] == panel, @"Reuse a single panel");
    NSCAssert([((NSTextField *)[probe valueForKey:@"muteConfirmationLabel"]).stringValue isEqualToString:@"Microphone unmuted"], @"Replace old state");
    RunLoopFor(0.9);
    NSCAssert(panel.visible, @"A stale timer must not hide newer feedback");
    RunLoopFor(0.9);
    NSCAssert(!panel.visible, @"Confirmation must dismiss automatically");
    [probe removeMuteShortcut];
    [prefs removePersistentDomainForName:suite];
    NSLog(@"PASS: Carbon shortcut entry, repeat suppression, persistence, conflicts, mute read-back, menu path, and HUD lifecycle");
}
