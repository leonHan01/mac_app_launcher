// Exercise the native implementation without creating NSApplication or opening a window.
#define main LauncherApplicationMain
#import "../native/LauncherApp.m"
#undef main

static NSUInteger assertionCount;

static void Check(BOOL condition, NSString *message) {
    assertionCount += 1;
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

static LauncherApplication *Application(NSString *name) {
    LauncherApplication *application = [[LauncherApplication alloc] init];
    application.name = name;
    application.URL = [NSURL fileURLWithPath:[@"/test" stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"app"]]];
    application.iconRevision = @{@"version": @1};
    [application updateSearchIndex];
    return application;
}

@interface SearchFieldStub : NSObject
@property (copy) NSString *stringValue;
@end
@implementation SearchFieldStub
@end

@interface FieldEditorStub : NSObject
@property BOOL hasMarkedText;
@end
@implementation FieldEditorStub
@end

@interface CollectionSelectionStub : NSObject
@property (copy) NSSet<NSIndexPath *> *selectionIndexPaths;
@property (copy) NSArray<LauncherApplication *> *applications;
@end
@implementation CollectionSelectionStub
@end

@interface ClickFeedbackStub : NSObject
@property NSUInteger animationCount;
@end
@implementation ClickFeedbackStub
- (id)itemView { return self; }
- (void)animateClick { self.animationCount += 1; }
@end

@interface ClickCollectionStub : CollectionSelectionStub
@property (strong) ClickFeedbackStub *item;
@property NSInteger clickedIndex;
@end
@implementation ClickCollectionStub
- (NSIndexPath *)indexPathForItemAtPoint:(NSPoint)point {
    (void)point;
    return [NSIndexPath indexPathForItem:self.clickedIndex inSection:0];
}
- (id)itemAtIndexPath:(NSIndexPath *)indexPath {
    (void)indexPath;
    return self.item;
}
@end

@interface ClickRecognizerStub : NSObject
@property (strong) ClickCollectionStub *view;
@end
@implementation ClickRecognizerStub
- (NSPoint)locationInView:(NSView *)view {
    (void)view;
    return NSZeroPoint;
}
@end

@interface SettingsBackdropStub : NSObject
@property (getter=isHidden) BOOL hidden;
@end
@implementation SettingsBackdropStub
@end

@interface ScrollEventStub : NSObject
@property CGFloat scrollingDeltaX;
@property CGFloat scrollingDeltaY;
@property NSEventPhase phase;
@property NSEventPhase momentumPhase;
@property NSTimeInterval timestamp;
@property (getter=hasPreciseScrollingDeltas) BOOL precise;
@property (strong) NSWindow *window;
@end
@implementation ScrollEventStub
@end

@interface PageReloadStub : NSObject
@property (copy) NSArray<LauncherApplication *> *applications;
@property (copy) NSSet<NSIndexPath *> *selectionIndexPaths;
@property NSUInteger reloadCount;
@end
@implementation PageReloadStub
- (void)reloadData { self.reloadCount += 1; }
- (id)layer { return nil; }
@end

@interface LauncherProbe : AppDelegate
@property (strong) LauncherApplication *lastLaunchedApplication;
@property NSUInteger launchCount;
@end

@implementation LauncherProbe
- (void)launchApplication:(LauncherApplication *)application {
    self.lastLaunchedApplication = application;
    self.launchCount += 1;
}
- (void)loadIconsForApplications:(NSArray<LauncherApplication *> *)applications {
    (void)applications; // Keep tests independent of the local app list and NSWorkspace.
}
@end

@interface DiscoveryProbe : LauncherProbe
@property (copy) NSArray<NSURL *> *roots;
@property NSUInteger enumerationCount;
@end
@implementation DiscoveryProbe
- (NSArray<NSURL *> *)applicationSearchRoots { return self.roots; }
- (NSArray<NSURL *> *)applicationURLs {
    self.enumerationCount += 1;
    return [super applicationURLs];
}
@end

@interface WindowVisibilityStub : NSObject
@property (getter=isVisible) BOOL visible;
@property CGFloat backingScaleFactor;
@end
@implementation WindowVisibilityStub
@end

@interface CountedSearchApplication : LauncherApplication
@property NSUInteger scoreCount;
@end
@implementation CountedSearchApplication
- (NSInteger)searchRankForQuery:(NSString *)query compactQuery:(NSString *)compactQuery {
    self.scoreCount += 1;
    return [super searchRankForQuery:query compactQuery:compactQuery];
}
@end

@interface IconBatchProbe : AppDelegate
@property NSUInteger readCount;
@property NSUInteger refreshCount;
@property NSUInteger lastReadPixelSize;
@property (strong) NSImage *fixtureIcon;
@end
@implementation IconBatchProbe
- (NSImage *)readIconForApplication:(LauncherApplication *)application pixelSize:(NSUInteger)pixels {
    (void)application;
    self.lastReadPixelSize = pixels;
    self.readCount += 1;
    return self.fixtureIcon;
}
- (void)refreshVisibleApplicationIcons { self.refreshCount += 1; }
@end

@interface ControlledIconProbe : IconBatchProbe
@property (strong) dispatch_semaphore_t releaseFirstRead;
@property (strong) NSMutableArray<NSString *> *pathsRead;
@end
@implementation ControlledIconProbe
- (NSImage *)readIconForApplication:(LauncherApplication *)application pixelSize:(NSUInteger)pixels {
    @synchronized (self) {
        if (self.pathsRead == nil) self.pathsRead = [NSMutableArray array];
        [self.pathsRead addObject:application.URL.path];
    }
    NSImage *icon = [super readIconForApplication:application pixelSize:pixels];
    if (self.readCount == 1 && self.releaseFirstRead != nil) {
        dispatch_semaphore_wait(self.releaseFirstRead, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    }
    return icon;
}
- (NSArray<NSString *> *)readOrder {
    @synchronized (self) { return [self.pathsRead copy]; }
}
@end

static void WaitUntil(BOOL (^condition)(void), NSString *message) {
    NSTimeInterval deadline = NSDate.timeIntervalSinceReferenceDate + 5.0;
    while (!condition() && NSDate.timeIntervalSinceReferenceDate < deadline) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
    }
    Check(condition(), message);
}

static LauncherProbe *Probe(NSArray<LauncherApplication *> *applications) {
    LauncherProbe *probe = [[LauncherProbe alloc] init];
    probe.allApplications = applications;
    probe.filteredApplications = applications;
    probe.columns = 3;
    probe.rows = 2;
    probe.itemsPerPage = 6;
    probe.selectedApplicationIndex = -1;
    probe.hiddenApplicationPaths = [NSMutableSet set];
    probe.hiddenApplicationBundleIdentifiers = [NSMutableSet set];
    SearchFieldStub *search = [[SearchFieldStub alloc] init];
    search.stringValue = @"";
    probe.searchField = (NSSearchField *)search;
    [probe showPage:0];
    return probe;
}

static void CheckSearch(void) {
    NSArray *applications = @[Application(@"美安"), Application(@"Cinema"), Application(@"蚂蚁"), Application(@"Magic"), Application(@"ma")];
    NSArray *ranked = LauncherRankedApplications(applications, @" ＭＡ \n");
    Check([[ranked valueForKey:@"name"] isEqual:@[@"ma", @"Magic", @"Cinema", @"蚂蚁", @"美安"]],
        @"Exact names, prefixes and substrings precede pinyin and initials");
    LauncherApplication *notes = Application(@"备忘录");
    for (NSString *query in @[@"备忘录", @"beiwanglu", @"BEI  WANG\tLU", @"bwl"]) {
        Check([LauncherRankedApplications(@[notes], query) isEqual:@[notes]], [@"Find notes using " stringByAppendingString:query]);
    }
    Check(LauncherRankedApplications(@[notes], @"does-not-exist").count == 0, @"Unmatched queries return no apps");
    Check([LauncherRankedApplications(applications, @" \t") isEqual:applications], @"Clearing search preserves the normal app order");
    Check([[[LauncherRankedApplications(@[Application(@"Tool10"), Application(@"Tool2")], @"tool") valueForKey:@"name"] firstObject] isEqual:@"Tool2"],
        @"Equal relevance uses natural name ordering");
    Check(LauncherRankedApplications(@[Application(@"Café")], @"cafe").count == 1, @"Search ignores accents");
    Check(LauncherRankedApplications(nil, @"notes").count == 0, @"Search is safe before discovery finishes");
    NSMutableArray<CountedSearchApplication *> *many = [NSMutableArray array];
    for (NSUInteger index = 0; index < 1000; index++) {
        CountedSearchApplication *application = [[CountedSearchApplication alloc] init];
        application.name = [NSString stringWithFormat:@"Tool%04lu", (unsigned long)index];
        application.URL = [NSURL fileURLWithPath:[@"/test" stringByAppendingPathComponent:application.name]];
        [application updateSearchIndex];
        [many addObject:application];
    }
    Check(LauncherRankedApplications(many, @"tool").count == many.count, @"Large search results retain every matching application");
    NSUInteger scores = 0;
    for (CountedSearchApplication *application in many) scores += application.scoreCount;
    Check(scores == many.count, @"Each application is scored once per query, including during sorting");
}

static void CheckKeyboard(void) {
    NSMutableArray *applications = [NSMutableArray array];
    for (NSInteger index = 0; index < 8; index++) [applications addObject:Application([NSString stringWithFormat:@"Tool%ld", (long)index])];
    LauncherProbe *probe = Probe(applications);
    [probe moveSelectionInDirection:LauncherMoveRight];
    Check(probe.selectedApplicationIndex == 0 && probe.launchCount == 0, @"The first arrow selects without launching");
    [probe moveSelectionInDirection:LauncherMoveRight];
    [probe moveSelectionInDirection:LauncherMoveDown];
    Check(probe.selectedApplicationIndex == 4 && probe.launchCount == 0, @"Horizontal and vertical arrows move the grid selection");
    [probe launchSelectedApplication];
    Check(probe.lastLaunchedApplication == applications[4], @"Return opens the highlighted app rather than the first app");
    [probe selectApplicationAtIndex:5];
    [probe moveSelectionInDirection:LauncherMoveRight];
    Check(probe.currentPage == 1 && probe.selectedApplicationIndex == 6, @"Moving past a page boundary opens the next page");
    [probe moveSelectionInDirection:LauncherMoveLeft];
    Check(probe.currentPage == 0 && probe.selectedApplicationIndex == 5, @"Moving back restores the previous page");
    [probe selectApplicationAtIndex:4];
    [probe moveSelectionInDirection:LauncherMoveDown];
    Check(probe.selectedApplicationIndex == 7, @"Vertical movement reaches a partial last row");
    [probe moveSelectionInDirection:LauncherMoveDown];
    Check(probe.selectedApplicationIndex == 7, @"Down at the last row stays in bounds");
    [probe selectApplicationAtIndex:1];
    [probe moveSelectionInDirection:LauncherMoveUp];
    Check(probe.selectedApplicationIndex == 1, @"Up at the first row retains the column");
    NSUInteger launchCount = probe.launchCount;
    CollectionSelectionStub *selectionStub = [[CollectionSelectionStub alloc] init];
    NSCollectionView *selectionSource = (NSCollectionView *)selectionStub;
    [probe collectionView:selectionSource didSelectItemsAtIndexPaths:[NSSet setWithObject:[NSIndexPath indexPathForItem:2 inSection:0]]];
    Check(probe.selectedApplicationIndex == 2 && probe.launchCount == launchCount, @"Native selection callbacks do not launch apps");
    selectionStub.selectionIndexPaths = [NSSet set];
    [probe collectionView:selectionSource didDeselectItemsAtIndexPaths:[NSSet setWithObject:[NSIndexPath indexPathForItem:2 inSection:0]]];
    Check(probe.selectedApplicationIndex == -1, @"Clearing native selection also clears the keyboard target");
    probe.searchField.stringValue = @"tool";
    [probe applyLauncherFilter];
    Check(probe.selectedApplicationIndex == 0, @"A new search highlights its top match");
    [probe moveSelectionInDirection:LauncherMoveRight];
    [probe launchSelectedApplication];
    Check(probe.lastLaunchedApplication == applications[1], @"Search Return honors keyboard selection");
    FieldEditorStub *editor = [[FieldEditorStub alloc] init];
    editor.hasMarkedText = YES;
    launchCount = probe.launchCount;
    BOOL consumed = [probe control:probe.searchField textView:(NSTextView *)editor doCommandBySelector:@selector(insertNewline:)];
    Check(!consumed && probe.launchCount == launchCount, @"Return during IME composition remains with the input method");
    editor.hasMarkedText = NO;
    consumed = [probe control:probe.searchField textView:(NSTextView *)editor doCommandBySelector:@selector(insertNewline:)];
    Check(consumed && probe.lastLaunchedApplication == applications[1] && probe.launchCount == launchCount + 1,
        @"Return after IME composition opens the selected app");
    [probe.hiddenApplicationPaths addObject:[applications[0] URL].path];
    [probe applyLauncherFilter];
    Check(probe.filteredApplications.firstObject == applications[1], @"Hidden apps are excluded before ranking");
    [probe selectApplicationAtIndex:3];
    NSString *selectedPath = probe.filteredApplications[3].URL.path;
    [probe applyLauncherFilterPreservingSelection:YES];
    Check([probe.filteredApplications[probe.selectedApplicationIndex].URL.path isEqual:selectedPath], @"Discovery refresh retains the selected app");
    probe.pageTransitionInProgress = YES;
    launchCount = probe.launchCount;
    [probe moveSelectionInDirection:LauncherMoveRight];
    [probe launchSelectedApplication];
    Check(probe.selectedApplicationIndex == 3 && probe.launchCount == launchCount, @"Navigation cannot launch an app during a page transition");
    probe.pageTransitionInProgress = NO;
    probe.searchField.stringValue = @"no-results";
    [probe applyLauncherFilter];
    [probe moveSelectionInDirection:LauncherMoveDown];
    [probe launchSelectedApplication];
    Check(probe.selectedApplicationIndex == -1 && probe.launchCount == launchCount, @"Empty search results safely ignore arrows and Return");
    probe.searchField.stringValue = @"";
    [probe applyLauncherFilter];
    [probe showPage:1];
    [probe moveSelectionInDirection:LauncherMoveLeft];
    Check(probe.selectedApplicationIndex == 6, @"Initial selection starts on the visible page");
}

static void CheckClickLaunch(void) {
    LauncherApplication *first = Application(@"First");
    LauncherApplication *second = Application(@"Second");
    LauncherProbe *probe = Probe(@[first, second]);
    WindowVisibilityStub *window = [[WindowVisibilityStub alloc] init];
    window.visible = YES;
    probe.window = (LauncherWindow *)window;
    SettingsBackdropStub *settings = [[SettingsBackdropStub alloc] init];
    settings.hidden = YES;
    probe.settingsBackdrop = (NSView *)settings;
    ClickCollectionStub *collection = [[ClickCollectionStub alloc] init];
    collection.item = [[ClickFeedbackStub alloc] init];
    probe.collectionView = (LauncherPageCollectionView *)collection;
    ClickRecognizerStub *recognizer = [[ClickRecognizerStub alloc] init];
    recognizer.view = collection;
    NSClickGestureRecognizer *click = (NSClickGestureRecognizer *)recognizer;

    [probe activateClickedApplication:click];
    Check(probe.selectedApplicationIndex == 0 && probe.lastLaunchedApplication == first && probe.launchCount == 1
        && collection.item.animationCount == 1, @"The click sends its launch request immediately and still plays feedback");

    probe.launchInProgress = YES;
    collection.clickedIndex = 1;
    [probe activateClickedApplication:click];
    [probe launchSelectedApplication];
    Check(probe.selectedApplicationIndex == 0 && probe.launchCount == 1 && collection.item.animationCount == 1,
        @"Click and Return do not send a duplicate request while the application is opening");

    probe.filteredApplications = @[second, first];
    probe.launchInProgress = NO;
    [probe activateClickedApplication:click];
    Check(probe.lastLaunchedApplication == second && probe.launchCount == 2, @"A click opens the item displayed at the click position");
}

static void CheckScrolling(void) {
    NSMutableArray *applications = [NSMutableArray array];
    for (NSInteger index = 0; index < 36; index++) {
        [applications addObject:Application([NSString stringWithFormat:@"Scroll%ld", (long)index])];
    }
    LauncherProbe *probe = Probe(applications);
    SettingsBackdropStub *settings = [SettingsBackdropStub new];
    settings.hidden = YES;
    probe.settingsBackdrop = (NSView *)settings;
    ScrollEventStub *event = [ScrollEventStub new];
    event.precise = YES;
    NSEvent *scroll = (NSEvent *)event;
    event.phase = NSEventPhaseBegan;
    event.scrollingDeltaX = -35.0;
    [probe handleScrollWheel:scroll];
    event.phase = NSEventPhaseEnded;
    event.scrollingDeltaX = 0.0;
    [probe handleScrollWheel:scroll];
    Check(NSEqualPoints(probe.trackpadOffset, NSZeroPoint), @"A zero-delta Ended event clears gesture state");

    event.phase = NSEventPhaseBegan;
    event.scrollingDeltaX = -35.0;
    [probe handleScrollWheel:scroll];
    Check(probe.currentPage == 0, @"Separate short swipes do not combine into one page turn");
    event.phase = NSEventPhaseChanged;
    event.scrollingDeltaX = -40.0;
    [probe handleScrollWheel:scroll];
    event.scrollingDeltaX = -100.0;
    [probe handleScrollWheel:scroll];
    Check(probe.currentPage == 1, @"One continuous gesture can turn at most one page");

    event.phase = NSEventPhaseNone;
    event.momentumPhase = NSEventPhaseChanged;
    [probe handleScrollWheel:scroll];
    Check(probe.currentPage == 1, @"Inertial events do not page again");
    event.momentumPhase = NSEventPhaseNone;
    event.phase = NSEventPhaseBegan;
    event.scrollingDeltaX = 0.0;
    event.scrollingDeltaY = -75.0;
    [probe handleScrollWheel:scroll];
    Check(probe.currentPage == 2, @"An intentional vertical swipe can immediately follow the prior gesture");

    event.phase = NSEventPhaseNone;
    event.precise = NO;
    event.scrollingDeltaY = 1.0;
    event.timestamp = 2.0;
    [probe handleScrollWheel:scroll];
    event.timestamp = 2.1;
    [probe handleScrollWheel:scroll];
    Check(probe.currentPage == 1, @"A mouse wheel turns pages but retains its cooldown");
    settings.hidden = NO;
    Check([probe handleScrollWheel:scroll] == scroll, @"Settings handles its own scrolling");
}

static void CheckApplicationOrder(void) {
    LauncherApplication *alpha = Application(@"Alpha");
    LauncherApplication *beta = Application(@"Beta");
    LauncherApplication *gamma = Application(@"Gamma");
    alpha.bundleIdentifier = @"com.example.alpha";
    beta.bundleIdentifier = @"com.example.beta";
    gamma.bundleIdentifier = @"com.example.gamma";
    NSArray *named = @[alpha, beta, gamma];
    Check([LauncherApplicationsInOrder(named, @[]) isEqual:named], @"An empty custom order keeps the existing order");
    Check([LauncherApplicationsInOrder(named, nil) isEqual:named], @"A missing custom order keeps the existing order");
    Check([LauncherApplicationsInOrder(nil, @[@"id:com.example.alpha"]) count] == 0, @"Ordering is safe before discovery finishes");
    NSArray *reordered = LauncherApplicationsInOrder(named, @[@"id:com.example.gamma", @"id:missing", @"id:com.example.alpha"]);
    Check([reordered isEqual:@[gamma, alpha, beta]], @"Saved keys come first and unknown apps keep their relative order");
    LauncherApplication *sameIdentifier = Application(@"Alpha Copy");
    sameIdentifier.bundleIdentifier = @"com.example.alpha";
    NSArray *grouped = LauncherApplicationsInOrder(@[alpha, beta, sameIdentifier], @[@"id:com.example.alpha"]);
    Check(grouped[0] == alpha && grouped[1] == sameIdentifier && grouped[2] == beta,
        @"Apps that share an order key stay together");
    LauncherApplication *plain = Application(@"Plain");
    NSArray *byPath = LauncherApplicationsInOrder(@[alpha, plain], @[LauncherOrderKey(plain)]);
    Check(byPath[0] == plain && [LauncherOrderKey(plain) hasPrefix:@"path:"], @"Apps without a bundle id are ordered by path");

    NSArray *moved = LauncherOrderAfterMove(named, 0, 2, @[@"id:com.example.hidden", @"id:com.example.alpha"]);
    Check([moved isEqual:@[@"id:com.example.beta", @"id:com.example.gamma", @"id:com.example.alpha", @"id:com.example.hidden"]],
        @"Moving an icon keeps hidden apps in the saved order");
    NSArray *samePlace = LauncherOrderAfterMove(@[alpha, beta], 1, 1, @[@"id:com.example.hidden"]);
    Check([samePlace isEqual:@[@"id:com.example.alpha", @"id:com.example.beta", @"id:com.example.hidden"]],
        @"Dropping an icon on itself keeps the current order");
    Check([LauncherOrderAfterMove(@[alpha, beta], -1, 0, nil) isEqual:@[@"id:com.example.alpha", @"id:com.example.beta"]],
        @"An invalid move keeps the displayed order");
    Check(LauncherDropIndex(2, 5, 8) == 4, @"A forward drop accounts for the removed item");
    Check(LauncherDropIndex(5, 2, 8) == 2, @"A backward drop uses the gap index directly");
    Check(LauncherDropIndex(2, 25, 25) == 24, @"Dropping past the last icon lands on the last slot");
    Check(LauncherDropIndex(2, 3, 8) == 2, @"Dropping on the next gap does not move the icon");
    Check(LauncherDropIndex(-1, 0, 4) == NSNotFound, @"A drop without a source is ignored");

    LauncherProbe *probe = Probe(named);
    probe.applicationOrder = @[@"id:com.example.gamma", @"id:com.example.alpha", @"id:com.example.beta"];
    [probe applyLauncherFilter];
    Check([probe.filteredApplications isEqual:@[gamma, alpha, beta]], @"The grid uses the saved order when search is empty");
    probe.searchField.stringValue = @"a";
    [probe applyLauncherFilter];
    Check([probe.filteredApplications isEqual:@[alpha, beta, gamma]], @"Search ranking ignores the custom icon order");
    probe.searchField.stringValue = @"";
    [probe.hiddenApplicationBundleIdentifiers addObject:@"com.example.alpha"];
    [probe applyLauncherFilter];
    Check([probe.filteredApplications isEqual:@[gamma, beta]], @"Hidden apps stay out of the custom order");
    LauncherApplication *delta = Application(@"Delta");
    delta.bundleIdentifier = @"com.example.delta";
    probe.allApplications = @[alpha, beta, gamma, delta];
    [probe applyLauncherFilter];
    Check([probe.filteredApplications isEqual:@[gamma, beta, delta]], @"A new app is appended after the saved order");

    probe.pageApplications = @[gamma];
    NSObject *grid = [[NSObject alloc] init];
    probe.collectionView = (id)grid;
    probe.pageTransitionInProgress = YES;
    Check([probe collectionView:(NSCollectionView *)grid pasteboardWriterForItemAtIndexPath:[NSIndexPath indexPathForItem:0 inSection:0]] == nil,
        @"Icons cannot be dragged during a page transition");
    probe.pageTransitionInProgress = NO;
    probe.searchField.stringValue = @"a";
    Check([probe collectionView:(NSCollectionView *)grid pasteboardWriterForItemAtIndexPath:[NSIndexPath indexPathForItem:0 inSection:0]] == nil,
        @"Search results cannot be reordered");
    probe.searchField.stringValue = @"";
    probe.reorderDragKey = LauncherOrderKey(gamma);
    NSCollectionViewDropOperation operation = NSCollectionViewDropOn;
    NSIndexPath *proposed = [NSIndexPath indexPathForItem:1 inSection:0];
    id dragInfo = grid;
    NSDragOperation drag = [probe collectionView:(NSCollectionView *)grid validateDrop:dragInfo proposedIndexPath:&proposed dropOperation:&operation];
    Check(drag == NSDragOperationMove && operation == NSCollectionViewDropBefore, @"A reorder inserts before the target icon");
    probe.collectionView = nil;
    probe.allApplications = @[gamma, beta, delta];
    probe.filteredApplications = @[gamma, beta, delta];
    probe.currentPage = 0;
    probe.itemsPerPage = 6;
    BOOL accepted = [probe reorderApplicationWithKey:LauncherOrderKey(gamma) toDropGap:3];
    Check(accepted && [probe.filteredApplications isEqual:@[beta, delta, gamma]], @"Dropping after the last icon moves that icon to the end");
    Check([probe.applicationOrder containsObject:@"id:com.example.alpha"], @"A hidden app keeps its saved place");
    probe.reorderDragActive = YES;
    NSUInteger launches = probe.launchCount;
    [probe activateClickedApplication:nil];
    Check(probe.launchCount == launches, @"Releasing a drag does not launch the icon");
    probe.selectedApplicationIndex = 1;
    [probe clearDragHighlight];
    Check(probe.selectedApplicationIndex == -1, @"Finishing a drag clears the selection");
}

static void CheckIconCache(void) {
    LauncherProbe *probe = Probe(@[]);
    NSImage *oldIcon = [[NSImage alloc] initWithSize:NSMakeSize(128, 128)];
    NSImage *newIcon = [[NSImage alloc] initWithSize:NSMakeSize(128, 128)];
    NSImage *placeholder = [[NSImage alloc] initWithSize:NSMakeSize(128, 128)];
    LauncherApplication *original = Application(@"Tool");
    original.icon = oldIcon;
    original.iconLoaded = YES;
    probe.applicationsByPath = @{original.URL.path: original};
    LauncherApplication *unchanged = Application(@"Tool");
    [probe mergeDiscoveredApplications:@[unchanged] placeholderIcon:placeholder];
    Check(unchanged.icon == oldIcon && unchanged.iconLoaded, @"Unchanged apps reuse loaded icons when reopening");
    LauncherApplication *updated = Application(@"Tool");
    updated.iconRevision = @{@"version": @2};
    LauncherApplication *added = Application(@"NewTool");
    [probe mergeDiscoveredApplications:@[updated, added] placeholderIcon:placeholder];
    Check(updated.icon == oldIcon && !updated.iconLoaded, @"Updated apps keep their old icon while requesting a fresh one");
    Check(added.icon == placeholder && !added.iconLoaded, @"Only new apps start with a placeholder");
    Check(![probe acceptLoadedIcon:newIcon forApplication:original pixelSize:137] && updated.icon == oldIcon,
        @"An obsolete icon request cannot overwrite an updated app");
    LauncherApplication *rediscovered = Application(@"Tool");
    rediscovered.iconRevision = updated.iconRevision;
    [probe mergeDiscoveredApplications:@[rediscovered] placeholderIcon:placeholder];
    Check([probe acceptLoadedIcon:newIcon forApplication:updated pixelSize:137] && rediscovered.icon == newIcon && rediscovered.iconLoaded,
        @"In-flight icon requests survive rediscovery of the same app revision");
    Check(probe.applicationsByPath[added.URL.path] == nil, @"Removed apps are evicted from the cache");
    Check(![probe acceptLoadedIcon:oldIcon forApplication:added pixelSize:137], @"Late requests for removed apps are discarded");
}

static void CheckIconInvalidation(void) {
    NSFileManager *fileManager = NSFileManager.defaultManager;
    NSURL *temporaryRoot = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString] isDirectory:YES];
    NSURL *bundleURL = [temporaryRoot URLByAppendingPathComponent:@"Fixture.app" isDirectory:YES];
    NSURL *resources = [bundleURL URLByAppendingPathComponent:@"Contents/Resources" isDirectory:YES];
    Check([fileManager createDirectoryAtURL:resources withIntermediateDirectories:YES attributes:nil error:nil], @"Create a temporary app fixture");
    NSDictionary *info = @{@"CFBundleIdentifier": @"test.launcher.fixture", @"CFBundlePackageType": @"APPL", @"CFBundleVersion": @"1", @"CFBundleIconFile": @"Fixture"};
    Check([info writeToURL:[bundleURL URLByAppendingPathComponent:@"Contents/Info.plist"] error:nil], @"Write fixture metadata");
    NSURL *iconURL = [resources URLByAppendingPathComponent:@"Fixture.icns"];
    [@"old-icon" writeToURL:iconURL atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSBundle *bundle = [NSBundle bundleWithURL:bundleURL];
    NSDictionary *bundleInfo = bundle.infoDictionary ?: @{};
    NSDictionary *original = LauncherIconRevisionForInfo(bundle.bundleURL, bundleInfo);
    Check([original isEqual:LauncherIconRevisionForInfo(bundle.bundleURL, bundleInfo)], @"Unchanged metadata produces a stable icon revision");
    [@"updated-icon-with-more-bytes" writeToURL:iconURL atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSDictionary *updated = LauncherIconRevisionForInfo(bundle.bundleURL, bundleInfo);
    Check(![original isEqual:updated], @"Replacing the icon invalidates its cached revision");
    [@"new-asset-catalog" writeToURL:[resources URLByAppendingPathComponent:@"Assets.car"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    Check(![updated isEqual:LauncherIconRevisionForInfo(bundle.bundleURL, bundleInfo)], @"Changing an asset catalog invalidates cached icons");
    [fileManager removeItemAtURL:temporaryRoot error:nil];
}

static NSURL *WriteApplication(NSURL *root, NSString *name, NSDictionary *metadata) {
    NSURL *URL = [root URLByAppendingPathComponent:[name stringByAppendingPathExtension:@"app"] isDirectory:YES];
    NSURL *contents = [URL URLByAppendingPathComponent:@"Contents" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:contents withIntermediateDirectories:YES attributes:nil error:nil];
    NSMutableDictionary *info = [@{@"CFBundleIdentifier": [@"test.launcher." stringByAppendingString:name],
        @"CFBundlePackageType": @"APPL", @"CFBundleName": name, @"CFBundleVersion": @"1"} mutableCopy];
    [info addEntriesFromDictionary:metadata];
    Check([info writeToURL:[contents URLByAppendingPathComponent:@"Info.plist"] error:nil], @"Write discovery fixture");
    return URL.URLByResolvingSymlinksInPath.standardizedURL;
}

static void CheckIncrementalDiscovery(void) {
    NSURL *root = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString] isDirectory:YES];
    NSURL *first = WriteApplication(root, @"First", @{});
    NSURL *second = WriteApplication(root, @"Second", @{});
    DiscoveryProbe *probe = [[DiscoveryProbe alloc] init];
    probe.roots = @[root];
    probe.applicationsByPath = @{};
    probe.pendingApplicationPaths = [NSMutableSet set];
    probe.hiddenApplicationPaths = [NSMutableSet set];
    [probe refreshApplicationsIfNeeded];
    WaitUntil(^BOOL { return probe.finishedLoading; }, @"Initial discovery finishes without a window");
    Check(probe.enumerationCount == 1 && probe.allApplications.count == 2, @"Only initial discovery enumerates app directories");
    LauncherApplication *unchanged = probe.applicationsByPath[first.path];
    __attribute__((objc_precise_lifetime)) NSImage *retainedIcon = [[NSImage alloc] initWithSize:NSMakeSize(128, 128)];
    unchanged.icon = retainedIcon;
    unchanged.iconLoaded = YES;
    [probe refreshApplicationsIfNeeded];
    Check(probe.enumerationCount == 1 && !probe.discoveryInProgress, @"Reopening unchanged apps does not rescan");
    Check(LauncherReadApplication(first, unchanged) == unchanged, @"Unchanged metadata reuses the same application and search index");
    NSURL *firstInfo = [first URLByAppendingPathComponent:@"Contents/Info.plist"];
    NSMutableDictionary *editedInfo = [[NSDictionary dictionaryWithContentsOfURL:firstInfo] mutableCopy];
    editedInfo[@"CFBundleVersion"] = @"9";
    Check([editedInfo writeToURL:firstInfo atomically:YES], @"Update fixture version");
    LauncherApplication *reread = LauncherReadApplication(first, unchanged);
    Check(reread != unchanged && [reread.name isEqual:@"First"], @"A changed bundle is read again instead of reusing the cached app");
    NSURL *named = WriteApplication(root, @"Named", @{@"CFBundleDevelopmentRegion": @"zh_CN", @"CFBundleName": @"Named"});
    NSURL *localizedFolder = [named URLByAppendingPathComponent:@"Contents/Resources/zh_CN.lproj" isDirectory:YES];
    Check([NSFileManager.defaultManager createDirectoryAtURL:localizedFolder withIntermediateDirectories:YES attributes:nil error:nil],
        @"Create a localized app fixture");
    Check([@{@"CFBundleDisplayName": @"中文名"} writeToURL:[localizedFolder URLByAppendingPathComponent:@"InfoPlist.strings"] atomically:YES],
        @"Write a localized display name");
    Check([[LauncherReadApplication(named, nil) name] isEqual:@"中文名"], @"Display names come from localized InfoPlist.strings");

    WriteApplication(root, @"Second", @{@"CFBundleVersion": @"2", @"CFBundleDisplayName": @"Second Updated"});
    [probe recordApplicationPaths:@[[second.path stringByAppendingPathComponent:@"Contents/Info.plist"], second.path]];
    Check(probe.pendingApplicationPaths.count == 1 && !probe.discoveryRefreshScheduled, @"Hidden updates coalesce without triggering filesystem reads");
    [probe refreshApplicationsIfNeeded];
    WaitUntil(^BOOL { return !probe.discoveryInProgress; }, @"Changed app metadata refreshes incrementally");
    Check(probe.enumerationCount == 1 && [probe.applicationsByPath[second.path].name isEqual:@"Second Updated"], @"Updates read fresh bundle metadata without enumerating other apps");
    Check(probe.applicationsByPath[first.path] == unchanged && unchanged.iconLoaded, @"Unchanged app models and icons survive an incremental update");

    NSURL *third = WriteApplication(root, @"Third", @{});
    [NSFileManager.defaultManager removeItemAtURL:second error:nil];
    [probe recordApplicationPaths:@[third.path, second.path]];
    [probe refreshApplicationsIfNeeded];
    WaitUntil(^BOOL { return !probe.discoveryInProgress; }, @"Filesystem additions and removals update the cache");
    Check(probe.applicationsByPath[third.path] != nil && probe.applicationsByPath[second.path] == nil && probe.enumerationCount == 1,
        @"Added and deleted apps reconcile without a full scan");

    WriteApplication(root, @"Third", @{@"LSUIElement": @YES});
    [probe recordApplicationPaths:@[third.path]];
    [probe refreshApplicationsIfNeeded];
    WaitUntil(^BOOL { return !probe.discoveryInProgress; }, @"Updated visibility metadata is re-evaluated");
    Check([LauncherRankedApplications(probe.allApplications, @"third").firstObject.URL.path isEqualToString:third.path],
        @"Apps with LSUIElement remain searchable after an incremental update");

    WriteApplication(root, @"Third", @{@"LSUIElement": @YES, @"LSBackgroundOnly": @YES});
    [probe recordApplicationPaths:@[third.path]];
    [probe refreshApplicationsIfNeeded];
    WaitUntil(^BOOL { return !probe.discoveryInProgress; }, @"Background-only metadata is re-evaluated");
    Check(probe.applicationsByPath[third.path] == nil && LauncherRankedApplications(probe.allApplications, @"third").count == 0,
        @"Background-only apps are removed from discovery and search");
    NSString *inside = [first.path stringByAppendingPathComponent:@"Contents/Helpers/Nested.app/Contents/Info.plist"];
    Check([LauncherApplicationPath(inside, @[root]) isEqual:first.path], @"Nested helper changes resolve to the outer application");
    Check(LauncherApplicationPath([root.path stringByAppendingString:@"-outside/Other.app"], @[root]) == nil, @"Path matching respects directory boundaries");
    NSArray *events = @[inside];
    FSEventStreamEventFlags flags[] = {kFSEventStreamEventFlagItemModified};
    FSEventStreamEventId identifiers[] = {1};
    LauncherApplicationFilesChanged(NULL, (__bridge void *)probe, 1, (__bridge void *)events, flags, identifiers);
    Check([probe.pendingApplicationPaths containsObject:first.path], @"Filesystem notifications enqueue the affected application");
    flags[0] = kFSEventStreamEventFlagMustScanSubDirs;
    LauncherApplicationFilesChanged(NULL, (__bridge void *)probe, 1, (__bridge void *)events, flags, identifiers);
    Check(probe.needsFullApplicationScan, @"Lost filesystem events request a recovery scan");
    [NSFileManager.defaultManager removeItemAtURL:root error:nil];
}

static void CheckPageAndDisplayState(void) {
    NSMutableArray *applications = [NSMutableArray array];
    for (NSInteger index = 0; index < 30; index++) [applications addObject:Application([NSString stringWithFormat:@"App%ld", (long)index])];
    LauncherProbe *probe = Probe(applications);
    probe.pageTransitionInProgress = YES;
    probe.pendingPage = -1;
    [probe showAdjacentPage:1];
    [probe showAdjacentPage:1];
    Check(probe.currentPage == 0 && probe.pendingPage == 2 && probe.pageApplications.firstObject == applications[0],
        @"Rapid paging queues the final target while keeping the outgoing data stable");
    [probe showPage:0];
    Check(!probe.pageTransitionInProgress && probe.pendingPage == -1, @"Search or layout changes cancel pending transitions");
    CollectionSelectionStub *oldPage = [[CollectionSelectionStub alloc] init];
    oldPage.applications = @[applications[0], applications[1]];
    CollectionSelectionStub *newPage = [[CollectionSelectionStub alloc] init];
    newPage.applications = @[applications[6]];
    Check([probe collectionView:(NSCollectionView *)oldPage numberOfItemsInSection:0] == 2
        && [probe collectionView:(NSCollectionView *)newPage numberOfItemsInSection:0] == 1,
        @"Outgoing and incoming pages have independent data sources");
    [probe selectApplicationAtIndex:17];
    probe.searchField.stringValue = @"preserved search";
    SearchFieldStub *settingsSearch = [[SearchFieldStub alloc] init];
    settingsSearch.stringValue = @"preserved settings search";
    probe.settingsSearchField = (NSSearchField *)settingsSearch;
    [probe updateLayoutForFrame:NSMakeRect(0, 0, 1280, 720)];
    Check(probe.selectedApplicationIndex == 17 && probe.currentPage == 0 && probe.itemsPerPage == 21,
        @"Changing screen geometry retains the selected app on its new page");
    PageReloadStub *page = [[PageReloadStub alloc] init];
    probe.collectionView = (id)page;
    [probe showPage:probe.currentPage];
    Check(page.reloadCount == 0, @"Showing the current page does not rebuild its icons");
    [probe showPage:probe.currentPage + 1];
    Check(page.reloadCount == 1, @"Opening another page reloads that page");
    probe.collectionView = nil;
    Check([probe.searchField.stringValue isEqual:@"preserved search"] && [settingsSearch.stringValue isEqual:@"preserved settings search"],
        @"Changing displays preserves both search fields");
    for (NSValue *value in @[[NSValue valueWithSize:NSMakeSize(640, 480)], [NSValue valueWithSize:NSMakeSize(1280, 720)],
        [NSValue valueWithSize:NSMakeSize(1728, 1117)]]) {
        NSSize size = value.sizeValue;
        LauncherGridGeometry grid = LauncherGridForSize(size);
        CGFloat center = size.height / 2.0 + grid.centerYOffset;
        Check(grid.size.width <= size.width && center - grid.size.height / 2.0 >= 70.0
            && center + grid.size.height / 2.0 <= size.height - 160.0, @"Grid fits between the search field and page controls");
    }
    LauncherGridGeometry laptop = LauncherGridForSize(NSMakeSize(1280, 800));
    LauncherGridGeometry desktop = LauncherGridForSize(NSMakeSize(1440, 900));
    Check(laptop.compact && laptop.columns == 7 && laptop.rows == 3, @"A 1280-by-800-point display has 21 slots");
    Check(!desktop.compact && desktop.columns == 6 && desktop.rows == 3, @"Larger screens preserve the standard grid");
}

static void CheckIconBatching(void) {
    IconBatchProbe *probe = [[IconBatchProbe alloc] init];
    probe.loadingIconPaths = [NSMutableSet set];
    probe.iconQueue = dispatch_queue_create("test.launcher.icons", DISPATCH_QUEUE_SERIAL);
    probe.fixtureIcon = [[NSImage alloc] initWithSize:NSMakeSize(128, 128)];
    LauncherApplication *first = Application(@"Batch1");
    LauncherApplication *second = Application(@"Batch2");
    probe.applicationsByPath = @{first.URL.path: first, second.URL.path: second};
    WindowVisibilityStub *window = [[WindowVisibilityStub alloc] init];
    window.visible = YES;
    window.backingScaleFactor = 1.0;
    probe.window = (LauncherWindow *)window;
    probe.pageApplications = @[first, second];
    [probe loadIconsForApplications:@[first]];
    [probe loadIconsForApplications:@[second, first]];
    Check(probe.pendingIconApplications.count == 2 && probe.iconLoadScheduled, @"Visible table rows merge into one deduplicated icon batch");
    WaitUntil(^BOOL { return first.iconLoaded && second.iconLoaded; }, @"Batched icon results are delivered");
    Check(probe.readCount == 2 && probe.refreshCount == 1 && first.icon == probe.fixtureIcon && second.icon == probe.fixtureIcon,
        @"One icon batch produces one visible-view refresh");
}

static ControlledIconProbe *IconProbe(NSArray<LauncherApplication *> *applications) {
    ControlledIconProbe *probe = [[ControlledIconProbe alloc] init];
    WindowVisibilityStub *window = [[WindowVisibilityStub alloc] init];
    window.visible = YES;
    window.backingScaleFactor = 1.0;
    probe.window = (LauncherWindow *)window;
    probe.iconQueue = dispatch_queue_create("test.launcher.priority-icons", DISPATCH_QUEUE_SERIAL);
    probe.fixtureIcon = [[NSImage alloc] initWithSize:NSMakeSize(128, 128)];
    NSMutableDictionary *models = [NSMutableDictionary dictionary];
    for (LauncherApplication *application in applications) models[application.URL.path] = application;
    probe.applicationsByPath = models;
    probe.pageApplications = applications;
    return probe;
}

@interface SettingsTableStub : NSObject
@property NSRect visibleRect;
@end
@implementation SettingsTableStub
- (NSRange)rowsInRect:(NSRect)rect {
    (void)rect;
    return NSMakeRange(0, 2);
}
@end

static void CheckSettingsIcons(void) {
    LauncherApplication *mainPage = Application(@"MainPage");
    LauncherApplication *cached = Application(@"Cached");
    LauncherApplication *uncached = Application(@"Uncached");
    ControlledIconProbe *probe = IconProbe(@[mainPage, cached, uncached]);
    ((WindowVisibilityStub *)probe.window).backingScaleFactor = 2.0;
    probe.pageApplications = @[mainPage, uncached];
    probe.settingsApplications = @[cached, uncached];
    SettingsBackdropStub *settings = [SettingsBackdropStub new];
    probe.settingsBackdrop = (NSView *)settings;
    probe.settingsTableView = (NSTableView *)[SettingsTableStub new];
    [probe acceptLoadedIcon:probe.fixtureIcon forApplication:cached pixelSize:273];
    [probe loadIconsForApplications:probe.settingsApplications];
    WaitUntil(^BOOL { return uncached.iconLoaded; }, @"Settings loads the missing visible icon");
    Check(probe.readCount == 1 && probe.lastReadPixelSize == 76 && uncached.iconPixelSize == 76
        && cached.iconPixelSize == 273 && !mainPage.iconLoaded,
        @"Settings reuses larger images, rasterizes misses at 38 points and leaves the covered grid alone");

    settings.hidden = YES;
    [probe loadIconsForApplications:probe.pageApplications];
    WaitUntil(^BOOL { return mainPage.iconLoaded && uncached.iconPixelSize == 273; }, @"The grid upgrades a settings-sized icon when visible");
    Check(probe.readCount == 3 && probe.lastReadPixelSize == 273, @"The grid resumes with its full Retina icon size");
}

static void CheckIconCancellationAndPriority(void) {
    LauncherApplication *old = Application(@"StaleIcon");
    ControlledIconProbe *probe = IconProbe(@[old]);
    probe.releaseFirstRead = dispatch_semaphore_create(0);
    [probe loadIconsForApplications:@[old]];
    WaitUntil(^BOOL { return probe.readCount == 1; }, @"Start one icon request before hiding");
    LauncherApplication *current = Application(@"StaleIcon");
    current.iconRevision = @{@"version": @2};
    probe.applicationsByPath = @{current.URL.path: current};
    ((WindowVisibilityStub *)probe.window).visible = NO;
    [probe cancelIconRequests];
    dispatch_semaphore_signal(probe.releaseFirstRead);
    WaitUntil(^BOOL { return !probe.iconWorkerBusy && !probe.iconLoadScheduled; }, @"Hidden stale icon work drains without rescheduling");
    Check(probe.readCount == 1 && !old.iconLoaded && !current.iconLoaded && probe.pendingIconApplications.count == 0,
        @"An obsolete page cannot create an infinite hidden icon retry loop");
    ((WindowVisibilityStub *)probe.window).visible = YES;
    [probe loadIconsForApplications:@[old]];
    WaitUntil(^BOOL { return current.iconLoaded; }, @"Reopening resolves a stale page to the current application version");
    Check(probe.readCount == 2 && !old.iconLoaded, @"Reopening loads the current version once instead of retrying the old object");
    probe.applicationsByPath = @{};
    [probe loadIconsForApplications:@[old]];
    Check(probe.readCount == 2 && probe.pendingIconApplications.count == 0, @"Deleted applications never reenter the icon queue");

    NSMutableArray *oldPage = [NSMutableArray array];
    NSMutableArray *newPage = [NSMutableArray array];
    for (NSInteger index = 0; index < 4; index++) {
        [oldPage addObject:Application([NSString stringWithFormat:@"Old%ld", (long)index])];
        [newPage addObject:Application([NSString stringWithFormat:@"New%ld", (long)index])];
    }
    ControlledIconProbe *priority = IconProbe([oldPage arrayByAddingObjectsFromArray:newPage]);
    priority.pageApplications = oldPage;
    priority.releaseFirstRead = dispatch_semaphore_create(0);
    [priority loadIconsForApplications:oldPage];
    WaitUntil(^BOOL { return priority.readCount == 1; }, @"Start an old-page batch");
    priority.pageApplications = newPage;
    [priority loadIconsForApplications:newPage];
    dispatch_semaphore_signal(priority.releaseFirstRead);
    WaitUntil(^BOOL {
        for (LauncherApplication *application in newPage) if (!application.iconLoaded) return NO;
        return !priority.iconWorkerBusy;
    }, @"The newest page loads before remaining offscreen requests");
    NSArray *expected = @[[oldPage[0] URL].path, [newPage[0] URL].path, [newPage[1] URL].path, [newPage[2] URL].path, [newPage[3] URL].path];
    Check([[priority readOrder] isEqual:expected], @"Only the already-started old icon completes; remaining old-page work is cancelled");

    LauncherApplication *failed = Application(@"FailedIcon");
    ControlledIconProbe *failure = IconProbe(@[failed]);
    failure.fixtureIcon = nil;
    [failure loadIconsForApplications:@[failed]];
    WaitUntil(^BOOL { return failed.iconLoadFailed && !failure.iconWorkerBusy; }, @"Missing icon failures settle");
    [failure loadIconsForApplications:@[failed]];
    Check(failure.readCount == 1 && !failure.iconLoadScheduled, @"A missing icon is not retried indefinitely for the same revision");
}

static void CheckIconRasterAndEviction(void) {
    NSBitmapImageRep *representation = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:1024 pixelsHigh:1024
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:32];
    NSImage *large = [[NSImage alloc] initWithSize:NSMakeSize(1024, 1024)];
    [large addRepresentation:representation];
    NSUInteger pixels = (NSUInteger)ceil(LauncherIconSize * 2.0);
    NSImage *small = LauncherRasterizedIcon(large, pixels);
    CGImageRef raster = [small CGImageForProposedRect:NULL context:nil hints:nil];
    Check(raster != NULL && CGImageGetWidth(raster) == pixels && CGImageGetHeight(raster) == pixels,
        @"Cached icons are downsampled to real Retina pixels rather than only a logical NSImage size");
    Check(fabs(small.size.width - LauncherIconSize) < 0.01, @"Icon rasterization preserves its display size");
    LauncherApplication *retina = Application(@"RetinaIcon");
    ControlledIconProbe *retinaProbe = IconProbe(@[retina]);
    [retinaProbe acceptLoadedIcon:small forApplication:retina pixelSize:pixels];
    [retinaProbe acceptLoadedIcon:nil forApplication:retina pixelSize:137];
    Check(retina.icon == small && !retina.iconLoadFailed && retina.iconPixelSize == pixels,
        @"A failed older low-resolution request cannot poison a ready Retina icon");

    LauncherApplication *application = Application(@"EvictedIcon");
    ControlledIconProbe *probe = IconProbe(@[application]);
    @autoreleasepool {
        NSImage *temporary = [[NSImage alloc] initWithSize:NSMakeSize(128, 128)];
        [probe acceptLoadedIcon:temporary forApplication:application pixelSize:137];
    }
    Check(application.icon != nil && application.iconLoaded, @"The cost-limited cache owns a loaded icon");
    [probe.iconCache removeAllObjects];
    Check(application.icon == nil, @"Application models do not keep evicted icon bitmaps alive");
    [probe mergeDiscoveredApplications:@[application] placeholderIcon:LauncherPlaceholderIcon()];
    Check(!application.iconLoaded, @"Discovery after eviction never mistakes a placeholder for a cached bitmap");
    [probe loadIconsForApplications:@[application]];
    WaitUntil(^BOOL { return application.icon == probe.fixtureIcon && !probe.iconWorkerBusy; }, @"Evicted visible icons reload on demand");
    Check(probe.readCount == 1, @"Cache eviction permits exactly one fresh visible request");
}

static void CheckWallpaperBake(void) {
    NSURL *URL = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"png"]]];
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef bitmap = CGBitmapContextCreate(NULL, 256, 128, 8, 1024, colorSpace, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextSetRGBFillColor(bitmap, 1, 0, 0, 1);
    CGContextFillRect(bitmap, CGRectMake(0, 0, 256, 128));
    CGContextSetRGBFillColor(bitmap, 0, 0, 1, 1);
    CGContextFillRect(bitmap, CGRectMake(128, 0, 128, 128));
    CGImageRef image = CGBitmapContextCreateImage(bitmap);
    CGImageDestinationRef destination = CGImageDestinationCreateWithURL((__bridge CFURLRef)URL, CFSTR("public.png"), 1, NULL);
    CGImageDestinationAddImage(destination, image, NULL);
    Check(CGImageDestinationFinalize(destination), @"Create a small wallpaper fixture");
    CFRelease(destination);
    CGImageRelease(image);
    CGContextRelease(bitmap);
    CGImageSourceRef sourceCheck = CGImageSourceCreateWithURL((__bridge CFURLRef)URL, NULL);
    Check(sourceCheck != NULL, @"Wallpaper fixture can be read by ImageIO");
    CGImageRef thumbCheck = CGImageSourceCreateThumbnailAtIndex(sourceCheck, 0, (__bridge CFDictionaryRef)@{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @1536});
    Check(thumbCheck != NULL, @"Wallpaper fixture can be downsampled");
    CGImageRelease(thumbCheck);
    CFRelease(sourceCheck);
    CGImageRef rendered = LauncherCreateBlurredWallpaper(URL, NSMakeSize(4096, 2048));
    Check(rendered != NULL && CGImageGetWidth(rendered) == 1536 && CGImageGetHeight(rendered) == 768,
        [NSString stringWithFormat:@"Wallpaper baking bounds the raster size independently of Retina resolution (image=%p size=%zux%zu)",
            rendered, rendered ? CGImageGetWidth(rendered) : 0, rendered ? CGImageGetHeight(rendered) : 0]);
    unsigned char pixel[4] = {0};
    CGContextRef sample = CGBitmapContextCreate(pixel, 1, 1, 8, 4, colorSpace, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGImageRef leftEdge = CGImageCreateWithImageInRect(rendered, CGRectMake(0, 0, 1, 1));
    CGContextDrawImage(sample, CGRectMake(0, 0, 1, 1), leftEdge);
    CGImageRelease(leftEdge);
    Check(pixel[3] == 255 && pixel[0] > pixel[2], @"Blur keeps the untinted base opaque and preserves wallpaper colors");
    CGImageRef boundary = CGImageCreateWithImageInRect(rendered, CGRectMake(1536 / 2 - 20, 768 / 2, 1, 1));
    CGContextDrawImage(sample, CGRectMake(0, 0, 1, 1), boundary);
    CGImageRelease(boundary);
    Check(pixel[2] > 6 && pixel[0] > pixel[2], @"Gaussian blur blends neighboring colors beyond the resize interpolation edge");
    CGContextRelease(sample);
    CGImageRelease(rendered);
    CGColorSpaceRelease(colorSpace);
    [NSFileManager.defaultManager removeItemAtURL:URL error:nil];
}

int main(void) {
    @autoreleasepool {
        CheckSearch();
        CheckKeyboard();
        CheckClickLaunch();
        CheckScrolling();
        CheckApplicationOrder();
        CheckIconCache();
        CheckIconInvalidation();
        CheckIncrementalDiscovery();
        CheckPageAndDisplayState();
        CheckIconBatching();
        CheckSettingsIcons();
        CheckIconCancellationAndPriority();
        CheckIconRasterAndEviction();
        CheckWallpaperBake();
        Check(NSApp == nil, @"All checks run without creating NSApplication or opening a window");
        printf("Launcher logic checks passed (%lu assertions)\n", (unsigned long)assertionCount);
    }
    return 0;
}
