#import "AppDelegate.h"
#import <CoreAudio/CoreAudio.h>
#import <Carbon/Carbon.h>
#import <QuartzCore/QuartzCore.h>
#import <ServiceManagement/ServiceManagement.h>
#import <Sparkle/Sparkle.h>


@interface AppDelegate ( )
{
    SPUStandardUpdaterController *updaterController;
    BOOL paused;
    NSMenu* menu;
    NSStatusItem* statusItem;
    AudioDeviceID forcedInputID;
    NSUserDefaults* defaults;
    NSString *preferredInputUID;
    NSString *preferredInputName;
    NSArray<NSDictionary *> *availableInputs;
    NSString *lockStatus;
    NSTimer *lockTimer;
    NSMenuItem *startupItem;
    NSMenuItem *muteItem;
    NSMenuItem *volumeLabelItem;
    NSSlider *volumeSlider;
    EventHotKeyRef muteHotKey;
    EventHandlerRef muteHotKeyHandler;
    UInt32 muteHotKeyID;
    OSStatus muteShortcutError;
    NSPanel *muteConfirmation;
    NSTextField *muteConfirmationLabel;
    NSTimer *muteConfirmationTimer;
}

@property (weak) IBOutlet NSWindow *window;

- (void)listDevices;
- (void)registerAudioListeners;
- (void)pollInputLock;
- (void)rebuildMenu;
- (void)toggleMute:(NSMenuItem *)item;
- (OSStatus)handleMuteHotKeyEvent:(EventRef)event;
- (void)configureMuteShortcut;
- (void)removeMuteShortcut;
- (void)showMuteConfirmation:(NSString *)message;
- (NSNumber *)inputMuteState:(AudioDeviceID)device;

@end


// Carbon sends a single release event after a held shortcut. Handling release
// only avoids repeated toggles without observing global keystrokes or needing
// Accessibility/Input Monitoring. This is standard F5, not a Dictation HID key.
OSStatus StaticMuteHotKeyHandler(EventHandlerCallRef handler, EventRef event, void *context)
{
    return [(__bridge AppDelegate *)context handleMuteHotKeyEvent:event];
}

static const OSType StaticMuteHotKeySignature = 'StMu';

@implementation AppDelegate


OSStatus callbackFunction(  AudioObjectID inObjectID,
                            UInt32 inNumberAddresses,
                            const AudioObjectPropertyAddress inAddresses[],
                            void *inClientData)
{

    BOOL restarted = NO;
    for (UInt32 i = 0; i < inNumberAddresses; i++) {
        if (inAddresses[i].mSelector == kAudioHardwarePropertyServiceRestarted) restarted = YES;
    }
    // CoreAudio may call back off-main or while we are changing the input.
    // Always enqueue so menu construction cannot overlap or re-enter itself.
    AppDelegate *delegate = (__bridge AppDelegate *)inClientData;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (restarted) [delegate registerAudioListeners];
        [delegate listDevices];
    });

    return 0;
}


- ( void ) applicationDidFinishLaunching : ( NSNotification* ) aNotification
{

    updaterController = [[SPUStandardUpdaterController alloc]
        initWithStartingUpdater:YES updaterDelegate:nil userDriverDelegate:nil];

    defaults = [ NSUserDefaults standardUserDefaults ];

    preferredInputUID = [defaults stringForKey:@"PreferredInputUID"];
    preferredInputName = [defaults stringForKey:@"PreferredInputName"];
    forcedInputID = kAudioDeviceUnknown;

    statusItem = [ [ NSStatusBar systemStatusBar ] statusItemWithLength : NSVariableStatusItemLength ];
    statusItem.button.toolTip = @"static — locks your microphone input";

    // Menu bar icon: studio-microphone SF Symbol (matches the 🎙️ app icon),
    // rendered as a template image so it tints in light and dark menu bars.
    // refreshStatusIcon swaps in mic.slash.fill while the input is muted.
    [ self refreshStatusIcon ];

    // An explicit (re)launch always reveals the icon and clears any prior
    // "hidden" state, so a single relaunch brings it back — even after the app
    // was quit while hidden. "Hide" only affects the current session.
    [statusItem setVisible:YES];
    [defaults setBool:NO forKey:@"StatusIconHidden"];

    // Listen for show-icon requests from second-launch instances
    [[NSDistributedNotificationCenter defaultCenter]
        addObserver:self
        selector:@selector(showStatusIcon:)
        name:@"com.maxonary.static.showIcon"
        object:nil];

    [self registerAudioListeners];
    [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver:self
        selector:@selector(audioDidWake:) name:NSWorkspaceDidWakeNotification object:nil];
    // Notifications handle normal switching; polling recovers missed events and
    // retries transient failures while Bluetooth devices or coreaudiod settle.
    __weak AppDelegate *weakSelf = self;
    lockTimer = [NSTimer timerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *timer) {
        [weakSelf pollInputLock];
    }];
    lockTimer.tolerance = 0.25;
    [[NSRunLoop mainRunLoop] addTimer:lockTimer forMode:NSRunLoopCommonModes];
    [self configureMuteShortcut];
    [self listDevices];
}

static const AudioObjectPropertySelector lockSelectors[] = {
    kAudioHardwarePropertyDefaultInputDevice,
    kAudioHardwarePropertyDevices,
    kAudioHardwarePropertyServiceRestarted
};

- (void)registerAudioListeners
{
    for (NSUInteger i = 0; i < sizeof(lockSelectors) / sizeof(lockSelectors[0]); i++) {
        AudioObjectPropertyAddress address = {lockSelectors[i], kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        AudioObjectRemovePropertyListener(kAudioObjectSystemObject, &address, callbackFunction, (__bridge void *)self);
        OSStatus result = AudioObjectAddPropertyListener(kAudioObjectSystemObject, &address, callbackFunction, (__bridge void *)self);
        if (result != noErr) NSLog(@"Microphone listener registration failed: %d", result);
    }
}

- (void)audioDidWake:(NSNotification *)notification
{
    [self registerAudioListeners];
    [self listDevices];
}

- (void)applicationWillTerminate:(NSNotification *)notification
{
    [self removeMuteShortcut];
    [muteConfirmationTimer invalidate];
    [muteConfirmation orderOut:nil];
    [lockTimer invalidate];
    [[[NSWorkspace sharedWorkspace] notificationCenter] removeObserver:self];
    [[NSDistributedNotificationCenter defaultCenter] removeObserver:self];
    for (NSUInteger i = 0; i < sizeof(lockSelectors) / sizeof(lockSelectors[0]); i++) {
        AudioObjectPropertyAddress address = {lockSelectors[i], kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        AudioObjectRemovePropertyListener(kAudioObjectSystemObject, &address, callbackFunction, (__bridge void *)self);
    }
}

- (NSArray<NSDictionary *> *)inputDevices
{
    AudioObjectPropertyAddress address = {kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &address, 0, NULL, &size) != noErr) return nil;
    if (!size) return @[];
    AudioDeviceID *devices = malloc(size);
    if (!devices) return nil;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, NULL, &size, devices) != noErr) {
        free(devices);
        return nil;
    }
    NSMutableArray *inputs = [NSMutableArray array];
    for (NSUInteger i = 0; i < size / sizeof(AudioDeviceID); i++) {
        AudioDeviceID device = devices[i];
        AudioObjectPropertyAddress property = {kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain};
        UInt32 bytes = 0;
        if (AudioObjectGetPropertyDataSize(device, &property, 0, NULL, &bytes) != noErr || !bytes) continue;
        property.mScope = kAudioObjectPropertyScopeGlobal;
        property.mSelector = kAudioDevicePropertyDeviceIsAlive;
        UInt32 alive = 0; bytes = sizeof(alive);
        if (AudioObjectGetPropertyData(device, &property, 0, NULL, &bytes, &alive) != noErr || !alive) continue;
        property.mSelector = kAudioDevicePropertyDeviceUID;
        CFStringRef uid = NULL; bytes = sizeof(uid);
        OSStatus uidResult = AudioObjectGetPropertyData(device, &property, 0, NULL, &bytes, &uid);
        NSString *uidString = CFBridgingRelease(uid);
        if (uidResult != noErr || !uidString.length) continue;
        property.mSelector = kAudioObjectPropertyName;
        CFStringRef name = NULL; bytes = sizeof(name);
        AudioObjectGetPropertyData(device, &property, 0, NULL, &bytes, &name);
        NSString *nameString = CFBridgingRelease(name);
        property.mSelector = kAudioDevicePropertyTransportType;
        UInt32 transport = 0; bytes = sizeof(transport);
        AudioObjectGetPropertyData(device, &property, 0, NULL, &bytes, &transport);
        [inputs addObject:@{@"id": @(device), @"uid": uidString,
                           @"name": nameString ?: @"Microphone",
                           @"builtIn": @(transport == kAudioDeviceTransportTypeBuiltIn)}];
    }
    free(devices);
    return inputs;
}

- (AudioDeviceID)systemInputDevice
{
    AudioObjectPropertyAddress address = {kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    AudioDeviceID device = kAudioDeviceUnknown;
    UInt32 size = sizeof(device);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, NULL, &size, &device) != noErr) return kAudioDeviceUnknown;
    return device;
}

- (OSStatus)setSystemInputDevice:(AudioDeviceID)device
{
    AudioObjectPropertyAddress address = {kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    return AudioObjectSetPropertyData(kAudioObjectSystemObject, &address, 0, NULL, sizeof(device), &device);
}

- (void)rememberInput:(NSDictionary *)input
{
    preferredInputUID = input[@"uid"];
    preferredInputName = input[@"name"];
    [defaults setObject:preferredInputUID forKey:@"PreferredInputUID"];
    [defaults setObject:preferredInputName forKey:@"PreferredInputName"];
    [defaults removeObjectForKey:@"Device"];
}

- (BOOL)reconcileInputLock
{
    NSAssert([NSThread isMainThread], @"Microphone lock state belongs to the main thread");
    NSArray *previousInputs = availableInputs;
    AudioDeviceID previousID = forcedInputID;
    NSString *previousStatus = lockStatus;
    NSArray *inputs = [self inputDevices];
    availableInputs = inputs ?: @[];
    forcedInputID = kAudioDeviceUnknown;
    NSDictionary *selected = nil;
    if (preferredInputUID.length) {
        for (NSDictionary *input in inputs) {
            if ([input[@"uid"] isEqualToString:preferredInputUID]) { selected = input; break; }
        }
    } else {
        // Migrate old settings only when the legacy ID is still an input.
        AudioDeviceID legacyID = (AudioDeviceID)[defaults integerForKey:@"Device"];
        for (NSDictionary *input in inputs) {
            if ([input[@"id"] unsignedIntValue] == legacyID) { selected = input; break; }
        }
        if (!selected) {
            for (NSDictionary *input in inputs) {
                if ([input[@"builtIn"] boolValue]) { selected = input; break; }
            }
        }
        if (selected) [self rememberInput:selected];
    }
    if (selected) forcedInputID = [selected[@"id"] unsignedIntValue];
    lockStatus = nil;
    if (paused) {
        lockStatus = @"Microphone lock paused";
    } else if (!inputs) {
        lockStatus = @"Audio devices unavailable — retrying…";
    } else if (!selected) {
        lockStatus = preferredInputUID.length
            ? [NSString stringWithFormat:@"Waiting for %@", preferredInputName ?: @"selected microphone"]
            : @"Select a microphone to lock";
    } else {
        AudioDeviceID current = [self systemInputDevice];
        if (current != forcedInputID) {
            OSStatus result = [self setSystemInputDevice:forcedInputID];
            if (result != noErr) {
                lockStatus = [NSString stringWithFormat:@"Microphone lock failed (%d) — retrying…", result];
                if (![lockStatus isEqualToString:previousStatus]) NSLog(@"%@", lockStatus);
            } else if ([self systemInputDevice] != forcedInputID) {
                lockStatus = @"Locking microphone — retrying…";
            }
        }
    }
    return previousID != forcedInputID || ![previousInputs isEqualToArray:availableInputs]
        || !((previousStatus == lockStatus) || [previousStatus isEqualToString:lockStatus]);
}

- (void)pollInputLock
{
    if ([self reconcileInputLock]) [self rebuildMenu];
}

- (void)deviceSelected:(NSMenuItem *)item
{
    // Identify devices by UID, not their potentially duplicate display names.
    for (NSDictionary *input in [self inputDevices]) {
        if ([input[@"uid"] isEqual:item.representedObject]) {
            [self rememberInput:input];
            [self listDevices];
            break;
        }
    }
}


- ( void ) listDevices
{
    NSAssert([NSThread isMainThread], @"Audio menus must be rebuilt on the main thread");
    [self reconcileInputLock];
    [self rebuildMenu];
}

- (void)rebuildMenu
{
    NSDictionary *bundleInfo = [ [ NSBundle mainBundle] infoDictionary];
    NSString *versionString = [ NSString stringWithFormat : @"Version %@ (build %@)",
                               bundleInfo[ @"CFBundleShortVersionString" ],
                               bundleInfo[ @"CFBundleVersion"] ];

    menu = [ [ NSMenu alloc ] init ];
    menu.delegate = self;
    [ menu addItemWithTitle : versionString action : nil keyEquivalent : @"" ];
    [ menu addItem : [ NSMenuItem separatorItem ] ]; // A thin grey line

    NSMenuItem* item =  [ menu
            addItemWithTitle : NSLocalizedString(@"Pause", @"Pause")
            action : @selector(manualPause:)
            keyEquivalent : @"" ];

    if ( paused ) [ item setState : NSControlStateValueOn ];

    [ menu addItem : [ NSMenuItem separatorItem ] ]; // A thin grey line
    [ menu addItemWithTitle : @"Locked microphone:" action : nil keyEquivalent : @"" ];

    if (lockStatus) [menu addItemWithTitle:lockStatus action:nil keyEquivalent:@""];
    for (NSDictionary *input in availableInputs) {
        NSMenuItem *deviceItem = [menu addItemWithTitle:input[@"name"] action:@selector(deviceSelected:) keyEquivalent:@""];
        deviceItem.representedObject = input[@"uid"];
        deviceItem.state = [input[@"uid"] isEqualToString:preferredInputUID] ? NSControlStateValueOn : NSControlStateValueOff;
    }

    // --- microphone controls: mute + volume, shown right in the menu ---

    AudioDeviceID activeInput = [ self currentInputDevice ];

    [ menu addItem : [ NSMenuItem separatorItem ] ]; // A thin grey line

    muteItem = [ menu
        addItemWithTitle : @"Mute microphone"
        action : @selector(toggleMute:)
        keyEquivalent : @"" ];

    if ( [ self deviceCanMute : activeInput ] )
    {
        [ muteItem setState : [ self isInputMuted : activeInput ] ? NSControlStateValueOn : NSControlStateValueOff ];
    }
    else
    {
        [ muteItem setEnabled : NO ];
    }

    [menu addItem:[self muteShortcutMenuItem]];

    Float32 currentVol = [ self inputVolume : activeInput ];

    if ( currentVol >= 0 )
    {
        volumeLabelItem = [ menu
            addItemWithTitle : [ NSString stringWithFormat : @"Input volume: %d%%", (int)( currentVol * 100.0f + 0.5f ) ]
            action : nil
            keyEquivalent : @"" ];
        [ volumeLabelItem setEnabled : NO ];

        NSMenuItem* sliderItem = [ [ NSMenuItem alloc ] init ];
        NSView* container = [ [ NSView alloc ] initWithFrame : NSMakeRect( 0, 0, 220, 28 ) ];
        volumeSlider = [ NSSlider sliderWithValue : currentVol
                                         minValue : 0.0
                                         maxValue : 1.0
                                           target : self
                                           action : @selector(volumeChanged:) ];
        volumeSlider.frame = NSMakeRect( 21, 4, 182, 20 );
        volumeSlider.continuous = YES;
        [ container addSubview : volumeSlider ];
        sliderItem.view = container;
        [ menu addItem : sliderItem ];
    }
    else
    {
        volumeLabelItem = nil;
        volumeSlider = nil;
        NSMenuItem* noVol = [ menu addItemWithTitle : @"Input volume: not adjustable" action : nil keyEquivalent : @"" ];
        [ noVol setEnabled : NO ];
    }

    [ menu addItem : [ NSMenuItem separatorItem ] ]; // A thin grey line

    startupItem = [ menu
        addItemWithTitle : @"Open at login"
        action : @selector(toggleStartupItem)
        keyEquivalent : @"" ];

    [ menu addItem : [ NSMenuItem separatorItem ] ]; // A thin grey line

    NSMenuItem *updateItem = [menu addItemWithTitle:@"Check for updates"
                                           action:@selector(checkForUpdates:)
                                    keyEquivalent:@""];
    updateItem.target = updaterController;

    [ menu addItemWithTitle : @"Hide"
           action : @selector(hide)
           keyEquivalent : @"" ];

    [ menu addItemWithTitle : @"Quit"
           action : @selector(terminate)
           keyEquivalent : @"" ];

    [ statusItem setMenu : menu ];

    // keep the menu bar glyph in sync with the current mute state
    [ self refreshStatusIcon ];

}

- ( void ) manualPause : ( NSMenuItem* ) item
{
    paused = !paused;
    [ self listDevices ];
}

- ( void ) terminate
{
    [ NSApp terminate : nil ];
}

- ( void ) hide
{
    [statusItem setVisible:false];
    [defaults setBool:YES forKey:@"StatusIconHidden"];
}


#pragma mark - Microphone device helpers

// The microphone these controls act on: the locked device when one is set,
// otherwise the current system default input.
- ( AudioDeviceID ) currentInputDevice
{
    if (forcedInputID != kAudioDeviceUnknown && forcedInputID != UINT32_MAX) return forcedInputID;

    AudioDeviceID dev = kAudioDeviceUnknown;
    AudioObjectPropertyAddress addr = {
        kAudioHardwarePropertyDefaultInputDevice,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    UInt32 sz = sizeof( dev );
    AudioObjectGetPropertyData( kAudioObjectSystemObject, &addr, 0, NULL, &sz, &dev );
    return dev;
}

- ( BOOL ) deviceCanMute : ( AudioDeviceID ) dev
{
    if ( dev == kAudioDeviceUnknown ) return NO;
    AudioObjectPropertyAddress addr = {
        kAudioDevicePropertyMute,
        kAudioObjectPropertyScopeInput,
        kAudioObjectPropertyElementMain
    };
    if ( AudioObjectHasProperty( dev, &addr ) ) return YES;
    for ( UInt32 ch = 1; ch <= 2; ch++ )
    {
        addr.mElement = ch;
        if ( AudioObjectHasProperty( dev, &addr ) ) return YES;
    }
    return NO;
}

- ( BOOL ) isInputMuted : ( AudioDeviceID ) dev
{
    AudioObjectPropertyAddress addr = {
        kAudioDevicePropertyMute,
        kAudioObjectPropertyScopeInput,
        kAudioObjectPropertyElementMain
    };
    UInt32 muted = 0;
    UInt32 sz = sizeof( muted );
    if ( AudioObjectHasProperty( dev, &addr ) &&
         AudioObjectGetPropertyData( dev, &addr, 0, NULL, &sz, &muted ) == noErr )
    {
        return muted != 0;
    }
    for ( UInt32 ch = 1; ch <= 2; ch++ )
    {
        addr.mElement = ch;
        sz = sizeof( muted );
        if ( AudioObjectHasProperty( dev, &addr ) &&
             AudioObjectGetPropertyData( dev, &addr, 0, NULL, &sz, &muted ) == noErr )
        {
            if ( muted != 0 ) return YES;
        }
    }
    return NO;
}

// A nullable read distinguishes an unavailable/mixed state from confirmed unmute.
- (NSNumber *)inputMuteState:(AudioDeviceID)dev
{
    if (dev == kAudioDeviceUnknown) return nil;
    AudioObjectPropertyAddress addr = {kAudioDevicePropertyMute, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain};
    NSNumber *state = nil;
    for (UInt32 channel = 0; channel <= 2; channel++) {
        addr.mElement = channel;
        if (!AudioObjectHasProperty(dev, &addr)) continue;
        UInt32 value = 0, size = sizeof(value);
        if (AudioObjectGetPropertyData(dev, &addr, 0, NULL, &size, &value) != noErr) return nil;
        NSNumber *channelState = @(value != 0);
        if (channel == kAudioObjectPropertyElementMain) return channelState;
        if (state && ![state isEqual:channelState]) return nil;
        state = channelState;
    }
    return state;
}

- (BOOL)setInputMuted:(BOOL)mute device:(AudioDeviceID)dev
{
    UInt32 val = mute ? 1 : 0;
    AudioObjectPropertyAddress addr = {kAudioDevicePropertyMute, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain};
    BOOL wrote = NO, success = YES;
    for (UInt32 channel = 0; channel <= 2; channel++) {
        addr.mElement = channel;
        if (!AudioObjectHasProperty(dev, &addr)) continue;
        Boolean settable = false;
        BOOL canWrite = AudioObjectIsPropertySettable(dev, &addr, &settable) == noErr && settable;
        if (channel == kAudioObjectPropertyElementMain && !canWrite) continue;
        if (!canWrite) { success = NO; continue; }
        OSStatus result = AudioObjectSetPropertyData(dev, &addr, 0, NULL, sizeof(val), &val);
        if (channel == kAudioObjectPropertyElementMain) return result == noErr;
        wrote = YES;
        if (result != noErr) success = NO;
    }
    return wrote && success;
}

// Returns the input volume in 0..1, or -1 if the device exposes no volume control.
- ( Float32 ) inputVolume : ( AudioDeviceID ) dev
{
    if ( dev == kAudioDeviceUnknown ) return -1.0f;
    AudioObjectPropertyAddress addr = {
        kAudioDevicePropertyVolumeScalar,
        kAudioObjectPropertyScopeInput,
        kAudioObjectPropertyElementMain
    };
    Float32 vol = 0;
    UInt32 sz = sizeof( vol );
    if ( AudioObjectHasProperty( dev, &addr ) &&
         AudioObjectGetPropertyData( dev, &addr, 0, NULL, &sz, &vol ) == noErr )
    {
        return vol;
    }
    Float32 sum = 0; int n = 0;
    for ( UInt32 ch = 1; ch <= 2; ch++ )
    {
        addr.mElement = ch;
        sz = sizeof( vol );
        if ( AudioObjectHasProperty( dev, &addr ) &&
             AudioObjectGetPropertyData( dev, &addr, 0, NULL, &sz, &vol ) == noErr )
        {
            sum += vol; n++;
        }
    }
    return n ? ( sum / n ) : -1.0f;
}

- ( void ) setInputVolume : ( Float32 ) vol device : ( AudioDeviceID ) dev
{
    if ( vol < 0 ) vol = 0;
    if ( vol > 1 ) vol = 1;
    AudioObjectPropertyAddress addr = {
        kAudioDevicePropertyVolumeScalar,
        kAudioObjectPropertyScopeInput,
        kAudioObjectPropertyElementMain
    };
    Boolean settable = false;
    if ( AudioObjectHasProperty( dev, &addr ) &&
         AudioObjectIsPropertySettable( dev, &addr, &settable ) == noErr && settable )
    {
        AudioObjectSetPropertyData( dev, &addr, 0, NULL, sizeof( vol ), &vol );
        return;
    }
    for ( UInt32 ch = 1; ch <= 2; ch++ )
    {
        addr.mElement = ch;
        settable = false;
        if ( AudioObjectHasProperty( dev, &addr ) &&
             AudioObjectIsPropertySettable( dev, &addr, &settable ) == noErr && settable )
        {
            AudioObjectSetPropertyData( dev, &addr, 0, NULL, sizeof( vol ), &vol );
        }
    }
}

- ( void ) refreshStatusIcon
{
    AudioDeviceID dev = [ self currentInputDevice ];
    BOOL muted = [ self deviceCanMute : dev ] && [ self isInputMuted : dev ];
    NSImage* image = [ NSImage imageWithSystemSymbolName : ( muted ? @"mic.slash.fill" : @"mic.fill" )
                                accessibilityDescription : @"static" ];
    [ image setTemplate : YES ];
    statusItem.button.image = image;
}


#pragma mark - Microphone control actions

- (void)toggleMute:(NSMenuItem *)item
{
    AudioDeviceID dev = [self currentInputDevice];
    if (![self deviceCanMute:dev]) {
        [self showMuteConfirmation:@"Microphone mute unavailable"];
        return;
    }
    NSNumber *before = [self inputMuteState:dev];
    if (!before) {
        [self showMuteConfirmation:@"Cannot read microphone mute state"];
        return;
    }
    BOOL requested = !before.boolValue;
    BOOL success = [self setInputMuted:requested device:dev];
    NSNumber *after = [self inputMuteState:dev];
    // Never claim success based only on the requested state: hardware can reject
    // a write or disappear between the write and read-back.
    if (after) {
        NSControlStateValue state = after.boolValue ? NSControlStateValueOn : NSControlStateValueOff;
        item.state = state;
        muteItem.state = state;
    }
    [self refreshStatusIcon];
    [self showMuteConfirmation:(success && after && after.boolValue == requested)
        ? (after.boolValue ? @"Microphone muted" : @"Microphone unmuted")
        : @"Could not change microphone mute"];
}

#pragma mark - Global mute shortcut

- (NSString *)muteShortcutChoice
{
    NSString *choice = [defaults stringForKey:@"MuteShortcut"];
    return [@[@"f5", @"control-option-m", @"off"] containsObject:choice] ? choice : @"f5";
}

- (void)removeMuteShortcut
{
    if (muteHotKey) { UnregisterEventHotKey(muteHotKey); muteHotKey = NULL; }
    if (muteHotKeyHandler) { RemoveEventHandler(muteHotKeyHandler); muteHotKeyHandler = NULL; }
}

- (void)configureMuteShortcut
{
    [self removeMuteShortcut];
    muteShortcutError = noErr;
    NSString *choice = [self muteShortcutChoice];
    if ([choice isEqualToString:@"off"]) return;
    EventTypeSpec eventType = {kEventClassKeyboard, kEventHotKeyReleased};
    muteShortcutError = InstallEventHandler(GetApplicationEventTarget(), StaticMuteHotKeyHandler,
        1, &eventType, (__bridge void *)self, &muteHotKeyHandler);
    if (muteShortcutError != noErr) return;
    // A fresh ID rejects queued events from a shortcut that has been replaced.
    EventHotKeyID identifier = {StaticMuteHotKeySignature, ++muteHotKeyID};
    BOOL isF5 = [choice isEqualToString:@"f5"];
    muteShortcutError = RegisterEventHotKey(isF5 ? kVK_F5 : kVK_ANSI_M,
        isF5 ? 0 : (controlKey | optionKey), identifier, GetApplicationEventTarget(), 0, &muteHotKey);
    if (muteShortcutError != noErr) [self removeMuteShortcut];
}

- (OSStatus)handleMuteHotKeyEvent:(EventRef)event
{
    EventHotKeyID identifier = {0, 0};
    if (!muteHotKey || GetEventClass(event) != kEventClassKeyboard || GetEventKind(event) != kEventHotKeyReleased
        || GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL,
            sizeof(identifier), NULL, &identifier) != noErr
        || identifier.signature != StaticMuteHotKeySignature || identifier.id != muteHotKeyID) {
        return eventNotHandledErr;
    }
    [self toggleMute:nil];
    return noErr;
}

- (void)selectMuteShortcut:(NSMenuItem *)item
{
    [defaults setObject:item.representedObject forKey:@"MuteShortcut"];
    [self configureMuteShortcut];
    [self rebuildMenu];
    if (muteShortcutError != noErr) [self showMuteConfirmation:@"Shortcut unavailable — choose another"];
}

- (NSMenuItem *)muteShortcutMenuItem
{
    NSMenuItem *parent = [[NSMenuItem alloc] initWithTitle:@"Mute shortcut" action:nil keyEquivalent:@""];
    NSMenu *choices = [[NSMenu alloc] initWithTitle:parent.title];
    NSArray *values = @[@"f5", @"control-option-m", @"off"];
    NSArray *titles = @[@"F5 (may require Fn)", @"Control–Option–M", @"Off"];
    for (NSUInteger i = 0; i < values.count; i++) {
        NSMenuItem *item = [choices addItemWithTitle:titles[i] action:@selector(selectMuteShortcut:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = values[i];
        item.state = [[self muteShortcutChoice] isEqualToString:values[i]] ? NSControlStateValueOn : NSControlStateValueOff;
    }
    [choices addItem:NSMenuItem.separatorItem];
    [choices addItemWithTitle:@"Dictation key: use Fn for standard F5" action:nil keyEquivalent:@""];
    if (muteShortcutError != noErr) {
        [choices addItemWithTitle:[NSString stringWithFormat:@"Unavailable (%d) — choose another or retry", muteShortcutError]
            action:nil keyEquivalent:@""];
    }
    parent.submenu = choices;
    return parent;
}

#pragma mark - Brief non-activating confirmation

- (void)showMuteConfirmation:(NSString *)message
{
    if (!muteConfirmation) {
        muteConfirmation = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 320, 56)
            styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
            backing:NSBackingStoreBuffered defer:NO];
        muteConfirmation.level = NSStatusWindowLevel;
        muteConfirmation.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces
            | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorTransient;
        muteConfirmation.hidesOnDeactivate = NO;
        muteConfirmation.ignoresMouseEvents = YES;
        muteConfirmation.opaque = NO;
        muteConfirmation.backgroundColor = NSColor.clearColor;
        muteConfirmation.hasShadow = YES;
        NSVisualEffectView *background = [[NSVisualEffectView alloc] initWithFrame:muteConfirmation.contentView.bounds];
        background.material = NSVisualEffectMaterialHUDWindow;
        background.state = NSVisualEffectStateActive;
        background.blendingMode = NSVisualEffectBlendingModeBehindWindow;
        background.wantsLayer = YES;
        background.layer.cornerRadius = 12;
        background.layer.masksToBounds = YES;
        muteConfirmation.contentView = background;
        muteConfirmationLabel = [NSTextField labelWithString:@""];
        muteConfirmationLabel.frame = NSMakeRect(12, 18, 296, 20);
        muteConfirmationLabel.alignment = NSTextAlignmentCenter;
        muteConfirmationLabel.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
        [background addSubview:muteConfirmationLabel];
    }
    muteConfirmationLabel.stringValue = message;
    // Use the display under the pointer, including when the menu icon is hidden.
    NSScreen *screen = NSScreen.mainScreen;
    for (NSScreen *candidate in NSScreen.screens) {
        if (NSPointInRect(NSEvent.mouseLocation, candidate.frame)) { screen = candidate; break; }
    }
    if (!screen) return;
    NSRect visible = screen.visibleFrame;
    [muteConfirmation setFrameTopLeftPoint:NSMakePoint(NSMaxX(visible) - 340, NSMaxY(visible) - 16)];
    [muteConfirmation orderFrontRegardless];
    [muteConfirmationTimer invalidate];
    __weak AppDelegate *weakSelf = self;
    muteConfirmationTimer = [NSTimer timerWithTimeInterval:1.6 repeats:NO block:^(NSTimer *timer) {
        AppDelegate *delegate = weakSelf;
        if (delegate) [delegate->muteConfirmation orderOut:nil];
    }];
    [[NSRunLoop mainRunLoop] addTimer:muteConfirmationTimer forMode:NSRunLoopCommonModes];
}

- (void)dealloc
{
    [self removeMuteShortcut];
    [muteConfirmationTimer invalidate];
}

- ( void ) volumeChanged : ( NSSlider* ) slider
{
    AudioDeviceID dev = [ self currentInputDevice ];
    Float32 v = slider.floatValue;
    [ self setInputVolume : v device : dev ];
    [ volumeLabelItem setTitle : [ NSString stringWithFormat : @"Input volume: %d%%", (int)( v * 100.0f + 0.5f ) ] ];
}

- (void)toggleStartupItem
{
    SMAppService *loginItemService = [SMAppService mainAppService];
    if (loginItemService.status == SMAppServiceStatusEnabled) {
        NSError *error = nil;
        if (![loginItemService unregisterAndReturnError:&error]) {
            NSLog(@"Failed to unregister login item: %@", error);
        }
    } else {
        NSError *error = nil;
        if (![loginItemService registerAndReturnError:&error]) {
            NSLog(@"Failed to register login item: %@", error);
        }
    }
    [self updateStartupItemState];
}

- (void)updateStartupItemState
{
    SMAppService *loginItemService = [SMAppService mainAppService];
    [startupItem setState: (loginItemService.status == SMAppServiceStatusEnabled) ? NSControlStateValueOn : NSControlStateValueOff];
}

- (void)menuWillOpen:(NSMenu *)menuOpening
{
    [self updateStartupItemState];

    // Refresh the mute/volume controls so they reflect changes made elsewhere
    // (e.g. another app or System Settings) while the app was idle.
    AudioDeviceID dev = [self currentInputDevice];

    if (muteItem) {
        if ([self deviceCanMute:dev]) {
            [muteItem setEnabled:YES];
            [muteItem setState:[self isInputMuted:dev] ? NSControlStateValueOn : NSControlStateValueOff];
        } else {
            [muteItem setEnabled:NO];
        }
    }

    Float32 v = [self inputVolume:dev];
    if (v >= 0 && volumeSlider && volumeLabelItem) {
        volumeSlider.floatValue = v;
        [volumeLabelItem setTitle:[NSString stringWithFormat:@"Input volume: %d%%", (int)(v * 100.0f + 0.5f)]];
    }

    [self refreshStatusIcon];
}

- (void)showStatusIcon:(NSNotification *)notification
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [self->statusItem setVisible:YES];
        [self->defaults setBool:NO forKey:@"StatusIconHidden"];
    });
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)theApplication hasVisibleWindows:(BOOL)flag
{
    [statusItem setVisible:YES];
    [defaults setBool:NO forKey:@"StatusIconHidden"];
    return YES;
}

@end
