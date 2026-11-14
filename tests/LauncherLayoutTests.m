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
        printf("Layout check passed (grid %gx%g)\n", gridWidth, gridHeight);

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
    }
    return 0;
}
