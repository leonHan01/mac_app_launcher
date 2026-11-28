// The logic tests avoid NSApplication. This check builds the real window layout.
#define main LauncherApplicationMain
#import "../native/LauncherApp.m"
#undef main

static void Fail(NSString *message) {
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
    exit(1);
}

@interface AppDelegate (LayoutProbe)
- (void)buildInterfaceForScreen:(NSScreen *)screen frame:(NSRect)frame;
@end

@interface ShortcutProbe : AppDelegate
@property NSUInteger shortcutActivations;
@end
@implementation ShortcutProbe
- (void)activateFromGlobalHotKey { self.shortcutActivations += 1; }
@end

static void CheckShortcutDelivery(void) {
    ShortcutProbe *probe = [ShortcutProbe new];
    probe.hotKeyChoice = 1;
    EventRef shortcutEvent = NULL;
    OSStatus status = CreateEvent(NULL, kEventClassKeyboard, kEventHotKeyReleased, GetCurrentEventTime(),
        kEventAttributeNone, &shortcutEvent);
    if (status != noErr) Fail(@"Could not create a hotkey notification");
    EventHotKeyID identifier = {LauncherHotKeySignature, 2};
    SetEventParameter(shortcutEvent, kEventParamDirectObject, typeEventHotKeyID, sizeof(identifier), &identifier);
    if (LauncherHandleHotKey(NULL, shortcutEvent, (__bridge void *)probe) != eventNotHandledErr) {
        Fail(@"A queued event for an old shortcut must not activate the launcher");
    }
    identifier.id = 1;
    SetEventParameter(shortcutEvent, kEventParamDirectObject, typeEventHotKeyID, sizeof(identifier), &identifier);
    status = LauncherHandleHotKey(NULL, shortcutEvent, (__bridge void *)probe);
    ReleaseEvent(shortcutEvent);
    if (status != noErr || probe.shortcutActivations != 1) Fail(@"The active shortcut did not activate the launcher once");
}

int main(void) {
    @autoreleasepool {
        AppDelegate *delegate = [[AppDelegate alloc] init];
        NSRect frame = NSMakeRect(0, 0, 2560, 1440);
        delegate.window = [[LauncherWindow alloc] initWithContentRect:frame
            styleMask:NSWindowStyleMaskBorderless
            backing:NSBackingStoreBuffered
            defer:YES];
        [delegate buildInterfaceForScreen:nil frame:frame];
        [delegate.window.contentView layoutSubtreeIfNeeded];
        CGFloat pageHeight = delegate.pageContainer.frame.size.height;
        CGFloat pageWidth = delegate.pageContainer.frame.size.width;
        CGFloat gridHeight = delegate.collectionView.frame.size.height;
        CGFloat gridWidth = delegate.collectionView.frame.size.width;
        if (pageHeight < 100.0 || pageWidth < 100.0) {
            Fail([NSString stringWithFormat:@"page container did not lay out (%gx%g)", pageWidth, pageHeight]);
        }
        if (fabs(gridHeight - pageHeight) > 1.0 || fabs(gridWidth - pageWidth) > 1.0) {
            Fail([NSString stringWithFormat:@"collection view is %gx%g inside a %gx%g page",
                gridWidth, gridHeight, pageWidth, pageHeight]);
        }
        if ((NSUInteger)delegate.hotKeyPopup.numberOfItems != LauncherHotKeyCount || delegate.hotKeyPopup.indexOfSelectedItem != 0) {
            Fail(@"The settings panel should offer shortcut presets and default to Off");
        }
        if (delegate.searchField.placeholderString.length == 0) Fail(@"The main search needs a visible prompt");

        NSRect compactFrame = NSMakeRect(0, 0, 1280, 800);
        [delegate.window setFrame:compactFrame display:NO];
        [delegate updateLayoutForFrame:compactFrame];
        [delegate.window.contentView layoutSubtreeIfNeeded];
        NSCollectionViewFlowLayout *flowLayout = (NSCollectionViewFlowLayout *)delegate.collectionView.collectionViewLayout;
        LauncherGridMetrics compactMetrics = LauncherMetricsForGrid(YES);
        if (!delegate.compactGrid || delegate.itemsPerPage != 21 || !NSEqualSizes(flowLayout.itemSize, compactMetrics.itemSize)
            || !NSEqualSizes(delegate.collectionView.frame.size, delegate.pageContainer.frame.size)) {
            Fail(@"Switching to a small screen should reflow the existing collection view to the compact grid");
        }
        printf("Layout check passed (standard grid %gx%g, compact grid %gx%g)\n", gridWidth, gridHeight,
            NSWidth(delegate.collectionView.frame), NSHeight(delegate.collectionView.frame));

        LauncherCollectionItem *item = [[LauncherCollectionItem alloc] init];
        [item loadView];
        NSImage *icon = [[NSImage alloc] initWithSize:NSMakeSize(32, 32)];
        item.iconView.image = icon;
        item.nameLabel.stringValue = @"Alpha";
        [item.view layoutSubtreeIfNeeded];
        NSArray<NSDraggingImageComponent *> *components = item.draggingImageComponents;
        BOOL foundIcon = NO;
        for (NSDraggingImageComponent *component in components) {
            if (component.contents == icon && NSWidth(component.frame) >= LauncherIconSize - 1.0) foundIcon = YES;
        }
        if (!foundIcon || components.count != 2) {
            Fail([NSString stringWithFormat:@"drag preview is missing the icon (%lu components)", (unsigned long)components.count]);
        }
        [item updateIconSize:compactMetrics.iconSize];
        item.selected = YES;
        [item.view layoutSubtreeIfNeeded];
        if (fabs(NSWidth(item.iconView.frame) - compactMetrics.iconSize) > 1.0 || item.view.layer.borderWidth <= 0.0) {
            Fail(@"The compact tile needs a smaller icon and a visible keyboard selection outline");
        }
        [item prepareForReuse];
        if (item.view.layer.borderWidth != 0.0) Fail(@"Reused tiles must clear the selection outline");

        CheckShortcutDelivery();
    }
    return 0;
}
