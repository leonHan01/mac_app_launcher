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

static void CheckTileFeedback(AppDelegate *delegate, LauncherCollectionItem *item, LauncherGridMetrics compactMetrics) {
    [item updateIconSize:compactMetrics.iconSize];
    item.view.frame = (NSRect){NSZeroPoint, compactMetrics.itemSize};
    [delegate.window.contentView addSubview:item.view];
    [item.view layoutSubtreeIfNeeded];
    LauncherItemView *tile = item.itemView;
    [tile setHovered:YES animated:NO];
    [tile displayIfNeeded];
    CGFloat hoverWidth = tile.layer.borderWidth;
    if (fabs(NSWidth(item.iconView.frame) - compactMetrics.iconSize) > 1.0 || hoverWidth == 0.0) {
        Fail(@"A compact tile needs its smaller icon and a visible hover surface");
    }
    delegate.hoveredItemView = tile;
    [delegate moveSelectionInDirection:LauncherMoveRight];
    if (tile.hovered || delegate.hoveredItemView != nil) Fail(@"Keyboard navigation must clear the previous pointer highlight");

    item.selected = YES;
    tile.needsLayout = YES;
    [tile layoutSubtreeIfNeeded];
    [tile displayIfNeeded];
    CALayer *iconContainer = item.iconView.superview.layer;
    CGFloat selectedScale = iconContainer.sublayerTransform.m11;
    BOOL reduceMotion = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    if (tile.layer.backgroundColor == NULL || tile.layer.borderWidth <= hoverWidth
        || (reduceMotion ? selectedScale != 1.0 : selectedScale <= 1.0)) {
        Fail(@"The selected app needs a stronger outline than hover and must respect Reduce Motion");
    }
    NSColor *selectedFill = [NSColor colorWithCGColor:tile.layer.backgroundColor];
    item.highlightState = NSCollectionViewItemHighlightForSelection;
    [tile displayIfNeeded];
    CGFloat pressedScale = iconContainer.sublayerTransform.m11;
    if (!tile.pressed || CGColorEqualToColor(selectedFill.CGColor, tile.layer.backgroundColor)
        || (reduceMotion ? pressedScale != 1.0 : pressedScale >= 1.0)) {
        Fail(@"A mouse press should register immediately and scale only when motion is enabled");
    }
    item.highlightState = NSCollectionViewItemHighlightNone;
    if (tile.pressed || iconContainer.sublayerTransform.m11 != selectedScale) Fail(@"Releasing must restore the selected state");
    [tile showActivationFeedback];
    if (![item.iconView.layer animationForKey:LauncherActivationAnimationKey]) Fail(@"Activation must acknowledge the target");
    [item prepareForReuse];
    [tile displayIfNeeded];
    if (tile.layer.borderWidth != 0.0 || tile.layer.backgroundColor != NULL
        || !CATransform3DIsIdentity(iconContainer.sublayerTransform) || [item.iconView.layer animationForKey:LauncherActivationAnimationKey]) {
        Fail(@"A reused tile must clear the highlight, scale and activation feedback");
    }
}

static void CheckSearchSelection(AppDelegate *delegate) {
    LauncherApplication *alpha = [LauncherApplication new];
    alpha.name = @"Tool Alpha";
    [alpha updateSearchIndex];
    LauncherApplication *beta = [LauncherApplication new];
    beta.name = @"Tool Beta";
    [beta updateSearchIndex];
    delegate.allApplications = @[alpha, beta];
    delegate.searchField.stringValue = @"tool";
    [delegate applyLauncherFilter];
    [delegate.collectionView layoutSubtreeIfNeeded];
    LauncherCollectionItem *first = (LauncherCollectionItem *)[delegate.collectionView itemAtIndexPath:[NSIndexPath indexPathForItem:0 inSection:0]];
    LauncherCollectionItem *second = (LauncherCollectionItem *)[delegate.collectionView itemAtIndexPath:[NSIndexPath indexPathForItem:1 inSection:0]];
    if (!first.itemView.selected || second.itemView.selected) Fail(@"Searching must highlight the first actual collection item");
    [delegate moveSelectionInDirection:LauncherMoveRight];
    if (first.itemView.selected || !second.itemView.selected) Fail(@"An arrow must transfer the highlight to just the next item");
}

static void CheckAdaptiveGrid(AppDelegate *delegate) {
    NSMutableArray *apps = [NSMutableArray array];
    for (NSInteger i = 0; i < 40; i++) {
        LauncherApplication *app = [LauncherApplication new];
        app.name = [NSString stringWithFormat:@"Test %ld", (long)i];
        app.URL = [NSURL fileURLWithPath:[@"/test" stringByAppendingPathComponent:app.name]];
        [apps addObject:app];
    }
    delegate.allApplications = apps;
    delegate.searchField.stringValue = @"";
    [delegate applyLauncherFilter];
    for (NSString *size in @[@"{1024,768}", @"{1280,720}", @"{1280,800}", @"{1440,849}", @"{1440,850}", @"{1440,900}", @"{1512,982}", @"{1728,1117}", @"{1920,1080}"]) {
        NSRect frame = {NSZeroPoint, NSSizeFromString(size)};
        [delegate.window setFrame:frame display:NO];
        [delegate updateLayoutForFrame:frame];
        [delegate.window.contentView layoutSubtreeIfNeeded];
        NSCollectionView *grid = delegate.collectionView;
        [grid layoutSubtreeIfNeeded];
        for (NSInteger index = 0; index < delegate.itemsPerPage; index++) {
            NSIndexPath *path = [NSIndexPath indexPathForItem:index inSection:0];
            NSCollectionViewLayoutAttributes *attributes = [grid.collectionViewLayout layoutAttributesForItemAtIndexPath:path];
            if (!attributes || !NSContainsRect(NSInsetRect(grid.bounds,-0.5,-0.5), attributes.frame)) {
                Fail([NSString stringWithFormat:@"%@ slot %ld %@ outside %@", size, (long)index,
                    NSStringFromRect(attributes.frame), NSStringFromRect(grid.bounds)]);
            }
        }
    }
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
        if (delegate.searchField.placeholderAttributedString.string.length == 0) Fail(@"The main search needs a visible prompt");

        NSRect compactFrame = NSMakeRect(0, 0, 1280, 800);
        [delegate.window setFrame:compactFrame display:NO];
        [delegate updateLayoutForFrame:compactFrame];
        [delegate.window.contentView layoutSubtreeIfNeeded];
        NSCollectionViewFlowLayout *flowLayout = (NSCollectionViewFlowLayout *)delegate.collectionView.collectionViewLayout;
        LauncherGridMetrics compactMetrics = LauncherMetricsForGrid(delegate.compactGrid);
        if (!delegate.compactGrid || delegate.itemsPerPage != 35 || !NSEqualSizes(flowLayout.itemSize, compactMetrics.itemSize)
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
        CheckTileFeedback(delegate, item, compactMetrics);
        CheckSearchSelection(delegate);
        CheckAdaptiveGrid(delegate);
        CheckShortcutDelivery();
    }
    return 0;
}
