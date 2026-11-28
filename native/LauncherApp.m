#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreFoundation/CoreFoundation.h>
#import <Accelerate/Accelerate.h>
#import <ImageIO/ImageIO.h>
#import <CoreServices/CoreServices.h>
#import <Carbon/Carbon.h>
#import <os/lock.h>

static NSUserInterfaceItemIdentifier const LauncherItemIdentifier = @"LauncherItem";
static NSUserInterfaceItemIdentifier const SettingsCellIdentifier = @"SettingsCell";

static const CGFloat LauncherItemWidth = 160.0;
static const CGFloat LauncherItemHeight = 170.0;
static const CGFloat LauncherIconSize = 136.4;
static const CGFloat LauncherSettingsIconSize = 38.0;
static const CGFloat LauncherActiveIconScale = 1.12;
// Leave room for the top row to scale up inside the clipped page container.
static const CGFloat LauncherGridTopInset = 9.0;
static const NSUInteger LauncherIconBatchSize = 4;
static const NSUInteger LauncherIconCacheBytes = 32 * 1024 * 1024;
static const CGFloat LauncherColumnSpacing = 54.0;
static const CGFloat LauncherRowSpacing = 36.0;
static const CGFloat LauncherGridSideInset = 180.0;
static const CGFloat LauncherGridTopReserve = 230.0;
static const CGFloat LauncherGridBottomReserve = 160.0;
static const CGFloat LauncherGridTopMargin = 70.0;
static const NSInteger LauncherMaxColumns = 8;
static const NSInteger LauncherMaxRows = 5;
static const CGFloat LauncherSearchFieldMaxWidth = 460.0;
static const CGFloat LauncherSearchFieldMinWidth = 160.0;
static const CGFloat LauncherChromeHorizontalMargin = 120.0;
static const CGFloat LauncherSettingsPanelMaxWidth = 720.0;
static const CGFloat LauncherSettingsPanelMaxHeight = 680.0;
static const CGFloat LauncherSettingsPanelVerticalMargin = 100.0;
static const CGFloat LauncherWallpaperMaxPixelSize = 1536.0;
static const CGFloat LauncherWallpaperBlurSigma = 30.0;
static const CGFloat LauncherWallpaperKernelScale = 1024.0;
static const CGFloat LauncherFallbackRed = 0.08;
static const CGFloat LauncherFallbackGreen = 0.13;
static const CGFloat LauncherFallbackBlue = 0.22;
static const CGFloat LauncherScrimRed = 0.015;
static const CGFloat LauncherScrimGreen = 0.025;
static const CGFloat LauncherScrimBlue = 0.045;
static const CGFloat LauncherScrimAlphaDark = 0.34;
static const CGFloat LauncherScrimAlphaLight = 0.26;
static const CGFloat LauncherScrimAlphaHighContrast = 0.48;

// Virtual key codes match kVK_* in Carbon/Events.h.
enum {
    LauncherKeyReturn = 36,
    LauncherKeyEscape = 53,
    LauncherKeyKeypadEnter = 76,
    LauncherKeyPageUp = 116,
    LauncherKeyPageDown = 121,
    LauncherKeyLeftArrow = 123,
    LauncherKeyRightArrow = 124,
    LauncherKeyDownArrow = 125,
    LauncherKeyUpArrow = 126
};

typedef NS_ENUM(NSInteger, LauncherSearchRank) {
    LauncherSearchRankExactName = 0,
    LauncherSearchRankNamePrefix,
    LauncherSearchRankNameSubstring,
    LauncherSearchRankExactPinyin,
    LauncherSearchRankPinyinPrefix,
    LauncherSearchRankPinyinSubstring,
    LauncherSearchRankExactInitials,
    LauncherSearchRankInitialsPrefix,
    LauncherSearchRankInitialsSubstring
};

static NSString * const LauncherIconRevisionIdentifier = @"identifier";
static NSString * const LauncherIconRevisionVersion = @"version";
static NSString * const LauncherIconRevisionShortVersion = @"shortVersion";
static NSString * const LauncherReorderPasteboardType = @"com.leon.maclauncher.reorder";
static NSString * const LauncherApplicationOrderDefaultsKey = @"ApplicationOrder";
static NSString * const LauncherGlobalHotKeyDefaultsKey = @"GlobalHotKey";
static NSString * const LauncherIconScaleAnimationKey = @"launcherIconScale";

static const OSType LauncherHotKeySignature = 0x4D4C4E43; // MLNC
static const struct {
    __unsafe_unretained NSString *title;
    UInt32 keyCode;
    UInt32 modifiers;
} LauncherHotKeys[] = {
    {@"关闭", 0, 0},
    {@"⌃⇧空格", kVK_Space, controlKey | shiftKey},
    {@"⌃⇧L", kVK_ANSI_L, controlKey | shiftKey},
    {@"⌃⌘L", kVK_ANSI_L, controlKey | cmdKey},
};
static const NSUInteger LauncherHotKeyCount = sizeof(LauncherHotKeys) / sizeof(*LauncherHotKeys);

static NSString *LauncherNormalizedSearch(NSString *value) {
    NSString *folded = [(value ?: @"") stringByFoldingWithOptions:NSDiacriticInsensitiveSearch | NSWidthInsensitiveSearch
                                                                        locale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];
    NSArray<NSString *> *parts = [folded.lowercaseString componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSPredicate *nonempty = [NSPredicate predicateWithFormat:@"length > 0"];
    return [[parts filteredArrayUsingPredicate:nonempty] componentsJoinedByString:@" "];
}

@interface LauncherApplication : NSObject
@property (copy) NSString *name;
@property (copy) NSString *bundleIdentifier;
@property (copy) NSString *normalizedName;
@property (copy) NSString *pinyin;
@property (copy) NSString *pinyinInitials;
@property (copy) NSDictionary *iconRevision;
@property (strong) NSURL *URL;
@property (weak) NSImage *icon;
@property BOOL iconLoaded;
@property BOOL iconLoadFailed;
@property NSUInteger iconPixelSize;
- (void)updateSearchIndex;
- (NSInteger)searchRankForQuery:(NSString *)query;
- (NSInteger)searchRankForQuery:(NSString *)query compactQuery:(NSString *)compactQuery;
@end

@implementation LauncherApplication

- (void)updateSearchIndex {
    self.normalizedName = LauncherNormalizedSearch(self.name);
    NSMutableString *latin = [self.name mutableCopy] ?: [NSMutableString string];
    CFStringTransform((CFMutableStringRef)latin, NULL, CFSTR("Any-Latin; Latin-ASCII"), false);
    NSArray<NSString *> *syllables = [LauncherNormalizedSearch(latin) componentsSeparatedByString:@" "];
    self.pinyin = [syllables componentsJoinedByString:@""];
    NSMutableString *initials = [NSMutableString string];
    for (NSString *syllable in syllables) {
        if (syllable.length > 0) [initials appendString:[syllable substringToIndex:1]];
    }
    self.pinyinInitials = initials;
}

- (NSInteger)searchRankForQuery:(NSString *)query {
    return [self searchRankForQuery:query compactQuery:[query stringByReplacingOccurrencesOfString:@" " withString:@""]];
}

- (NSInteger)searchRankForQuery:(NSString *)query compactQuery:(NSString *)compactQuery {
    if (query.length == 0) return LauncherSearchRankExactName;
    if ([self.normalizedName isEqualToString:query]) return LauncherSearchRankExactName;
    if ([self.normalizedName hasPrefix:query]) return LauncherSearchRankNamePrefix;
    if ([self.normalizedName containsString:query]) return LauncherSearchRankNameSubstring;
    if ([self.pinyin isEqualToString:compactQuery]) return LauncherSearchRankExactPinyin;
    if ([self.pinyin hasPrefix:compactQuery]) return LauncherSearchRankPinyinPrefix;
    if ([self.pinyin containsString:compactQuery]) return LauncherSearchRankPinyinSubstring;
    if ([self.pinyinInitials isEqualToString:compactQuery]) return LauncherSearchRankExactInitials;
    if ([self.pinyinInitials hasPrefix:compactQuery]) return LauncherSearchRankInitialsPrefix;
    if ([self.pinyinInitials containsString:compactQuery]) return LauncherSearchRankInitialsSubstring;
    return NSNotFound;
}

@end

@interface LauncherSearchMatch : NSObject
@property (strong) LauncherApplication *application;
@property NSInteger rank;
@end
@implementation LauncherSearchMatch
@end

static NSArray<LauncherApplication *> *LauncherRankedApplications(NSArray<LauncherApplication *> *applications, NSString *rawQuery) {
    NSString *query = LauncherNormalizedSearch(rawQuery);
    if (query.length == 0) return applications ?: @[];
    NSString *compactQuery = [query stringByReplacingOccurrencesOfString:@" " withString:@""];
    NSMutableArray<LauncherSearchMatch *> *matches = [NSMutableArray array];
    for (LauncherApplication *application in applications) {
        NSInteger rank = [application searchRankForQuery:query compactQuery:compactQuery];
        if (rank == NSNotFound) continue;
        LauncherSearchMatch *match = [[LauncherSearchMatch alloc] init];
        match.application = application;
        match.rank = rank;
        [matches addObject:match];
    }
    [matches sortUsingComparator:^NSComparisonResult(LauncherSearchMatch *first, LauncherSearchMatch *second) {
        if (first.rank != second.rank) return first.rank < second.rank ? NSOrderedAscending : NSOrderedDescending;
        NSComparisonResult nameOrder = [first.application.name localizedStandardCompare:second.application.name];
        return nameOrder != NSOrderedSame ? nameOrder : [first.application.URL.path compare:second.application.URL.path];
    }];
    NSMutableArray<LauncherApplication *> *ranked = [NSMutableArray arrayWithCapacity:matches.count];
    for (LauncherSearchMatch *match in matches) [ranked addObject:match.application];
    return ranked;
}

static NSImage *LauncherPlaceholderIcon(void) {
    static NSImage *icon;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ icon = [NSImage imageNamed:NSImageNameApplicationIcon]; });
    return icon;
}

static NSImage *LauncherRasterizedIcon(NSImage *source, NSUInteger pixels) {
    if (source == nil || pixels == 0) return nil;
    NSRect proposed = NSMakeRect(0, 0, pixels, pixels);
    CGImageRef original = [source CGImageForProposedRect:&proposed context:nil hints:nil];
    if (original == NULL) return nil;
    CGColorSpaceRef colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef bitmap = CGBitmapContextCreate(NULL, pixels, pixels, 8, pixels * 4, colorSpace,
        (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(colorSpace);
    if (bitmap == NULL) return nil;
    CGFloat scale = MIN((CGFloat)pixels / CGImageGetWidth(original), (CGFloat)pixels / CGImageGetHeight(original));
    CGFloat width = CGImageGetWidth(original) * scale;
    CGFloat height = CGImageGetHeight(original) * scale;
    CGContextSetInterpolationQuality(bitmap, kCGInterpolationHigh);
    CGContextDrawImage(bitmap, CGRectMake((pixels - width) / 2.0, (pixels - height) / 2.0, width, height), original);
    CGImageRef rendered = CGBitmapContextCreateImage(bitmap);
    CGContextRelease(bitmap);
    NSImage *icon = rendered ? [[NSImage alloc] initWithCGImage:rendered size:NSMakeSize(LauncherIconSize, LauncherIconSize)] : nil;
    if (rendered != NULL) CGImageRelease(rendered);
    return icon;
}

static NSArray<NSString *> *LauncherRevisionResourceKeys(void) {
    return @[NSURLContentModificationDateKey, NSURLFileSizeKey, NSURLFileResourceIdentifierKey];
}

static NSDictionary *LauncherFileRevision(NSURL *file) {
    return [file resourceValuesForKeys:LauncherRevisionResourceKeys() error:nil] ?: @{};
}

static void LauncherRecordFileRevision(NSMutableDictionary *revision, NSURL *file) {
    if (file.path.length == 0) return;
    revision[file.path] = LauncherFileRevision(file);
}

static NSArray<NSString *> *LauncherBundleLocalizations(NSURL *bundleURL, NSDictionary *info) {
    NSURL *resources = [bundleURL URLByAppendingPathComponent:@"Contents/Resources"];
    NSArray<NSURL *> *entries = [NSFileManager.defaultManager contentsOfDirectoryAtURL:resources
        includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:nil];
    NSMutableArray<NSString *> *localizations = [NSMutableArray array];
    for (NSURL *entry in entries) {
        if ([entry.pathExtension isEqualToString:@"lproj"]) {
            [localizations addObject:entry.lastPathComponent.stringByDeletingPathExtension];
        }
    }
    if (localizations.count == 0 && [info[@"CFBundleDevelopmentRegion"] length] > 0) {
        [localizations addObject:info[@"CFBundleDevelopmentRegion"]];
    }
    return localizations;
}

static NSURL *LauncherInfoStringsURL(NSURL *bundleURL, NSString *localization) {
    NSString *folder = [[localization stringByReplacingOccurrencesOfString:@"-" withString:@"_"] stringByAppendingPathExtension:@"lproj"];
    return [[bundleURL URLByAppendingPathComponent:@"Contents/Resources"] URLByAppendingPathComponent:[folder stringByAppendingPathComponent:@"InfoPlist.strings"]];
}

static NSDictionary *LauncherIconRevisionForInfo(NSURL *bundleURL, NSDictionary *info) {
    NSMutableDictionary *revision = [NSMutableDictionary dictionary];
    revision[LauncherIconRevisionIdentifier] = info[@"CFBundleIdentifier"] ?: @"";
    revision[LauncherIconRevisionVersion] = info[@"CFBundleVersion"] ?: @"";
    revision[LauncherIconRevisionShortVersion] = info[@"CFBundleShortVersionString"] ?: @"";
    NSMutableArray<NSURL *> *files = [NSMutableArray arrayWithObjects:bundleURL,
        [bundleURL URLByAppendingPathComponent:@"Contents/Info.plist"], nil];
    NSURL *resources = [bundleURL URLByAppendingPathComponent:@"Contents/Resources"];
    [files addObject:[resources URLByAppendingPathComponent:@"Assets.car"]];
    NSString *iconName = info[@"CFBundleIconFile"];
    if ([iconName isKindOfClass:NSString.class] && iconName.length > 0) {
        if (iconName.pathExtension.length == 0) iconName = [iconName stringByAppendingPathExtension:@"icns"];
        [files addObject:[resources URLByAppendingPathComponent:iconName]];
    }
    NSArray<NSString *> *localizations = LauncherBundleLocalizations(bundleURL, info);
    if (localizations.count > 0) {
        for (NSString *localization in [NSBundle preferredLocalizationsFromArray:localizations]) {
            [files addObject:LauncherInfoStringsURL(bundleURL, localization)];
        }
    }
    for (NSURL *file in files) LauncherRecordFileRevision(revision, file);
    return revision;
}

// A repeat scan only stats the files already recorded. Matching files mean the
// name, bundle id, and icon cannot have changed, so the parsed bundle can be reused.
static BOOL LauncherStoredRevisionIsCurrent(NSDictionary *revision) {
    if (revision.count == 0) return NO;
    BOOL sawFile = NO;
    for (NSString *key in revision) {
        if (key.length == 0 || [key characterAtIndex:0] != '/') continue;
        sawFile = YES;
        if (![LauncherFileRevision([NSURL fileURLWithPath:key]) isEqual:revision[key] ?: @{}]) return NO;
    }
    return sawFile;
}

static BOOL LauncherSameIconRevision(LauncherApplication *first, LauncherApplication *second) {
    return first != nil && second != nil
        && [first.URL.path isEqualToString:second.URL.path]
        && first.iconRevision != nil && [first.iconRevision isEqual:second.iconRevision];
}

static NSString *LauncherOuterApplicationPath(NSString *root, NSString *relativePath) {
    NSString *candidate = root;
    for (NSString *component in relativePath.pathComponents) {
        candidate = [candidate stringByAppendingPathComponent:component];
        if ([component.pathExtension.lowercaseString isEqualToString:@"app"]) return candidate;
    }
    return nil;
}

static NSString *LauncherApplicationPath(NSString *path, NSArray<NSURL *> *roots) {
    path = [NSURL fileURLWithPath:path].URLByResolvingSymlinksInPath.standardizedURL.path;
    for (NSURL *root in roots) {
        NSString *rootPath = root.URLByResolvingSymlinksInPath.standardizedURL.path;
        NSString *prefix = [rootPath stringByAppendingString:@"/"];
        if (![path hasPrefix:prefix]) continue;
        NSString *applicationPath = LauncherOuterApplicationPath(rootPath, [path substringFromIndex:prefix.length]);
        if (applicationPath != nil) return applicationPath;
    }
    return nil;
}

static NSString *LauncherDisplayName(NSURL *URL, NSDictionary *info) {
    NSString *name = nil;
    NSArray<NSString *> *localizations = LauncherBundleLocalizations(URL, info);
    if (localizations.count > 0) {
        for (NSString *localization in [NSBundle preferredLocalizationsFromArray:localizations]) {
            NSDictionary *strings = [NSDictionary dictionaryWithContentsOfURL:LauncherInfoStringsURL(URL, localization)];
            name = strings[@"CFBundleDisplayName"] ?: strings[@"CFBundleName"];
            if (name.length > 0) break;
        }
    }
    if (name.length == 0) name = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"];
    if (name.length == 0) name = URL.lastPathComponent.stringByDeletingPathExtension;
    return name;
}

static LauncherApplication *LauncherReadApplication(NSURL *URL, LauncherApplication *known) {
    URL = URL.URLByResolvingSymlinksInPath.standardizedURL;
    if (known != nil && [known.URL.path isEqualToString:URL.path] && LauncherStoredRevisionIsCurrent(known.iconRevision)) {
        return known;
    }
    BOOL directory = NO;
    if (![NSFileManager.defaultManager fileExistsAtPath:URL.path isDirectory:&directory] || !directory) return nil;
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfURL:[URL URLByAppendingPathComponent:@"Contents/Info.plist"]];
    // LSUIElement apps can show windows even when they are absent from the Dock.
    if (info == nil || [info[@"LSBackgroundOnly"] boolValue]) return nil;
    NSString *packageType = info[@"CFBundlePackageType"];
    if (packageType.length > 0 && ![packageType isEqualToString:@"APPL"]) return nil;
    NSString *name = LauncherDisplayName(URL, info);
    LauncherApplication *application = [[LauncherApplication alloc] init];
    application.URL = URL;
    application.name = name;
    application.bundleIdentifier = info[@"CFBundleIdentifier"] ?: @"";
    application.iconRevision = LauncherIconRevisionForInfo(URL, info);
    if ([known.name isEqualToString:name] && [known.bundleIdentifier isEqualToString:application.bundleIdentifier]
        && LauncherSameIconRevision(application, known)) return known;
    [application updateSearchIndex];
    return application;
}

static NSDictionary<NSString *, LauncherApplication *> *LauncherReadApplications(NSArray<NSURL *> *urls, NSDictionary<NSString *, LauncherApplication *> *known) {
    NSMutableDictionary<NSString *, LauncherApplication *> *applications = [NSMutableDictionary dictionaryWithCapacity:urls.count];
    os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    os_unfair_lock_t lockPointer = &lock;
    dispatch_apply(urls.count, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(size_t index) {
        @autoreleasepool {
            NSURL *URL = urls[index];
            LauncherApplication *application = LauncherReadApplication(URL, known[URL.path]);
            if (application == nil) return;
            os_unfair_lock_lock(lockPointer);
            applications[URL.path] = application;
            os_unfair_lock_unlock(lockPointer);
        }
    });
    return applications;
}

static NSArray<LauncherApplication *> *LauncherSortedApplications(NSDictionary<NSString *, LauncherApplication *> *applications) {
    return [applications.allValues sortedArrayUsingComparator:^NSComparisonResult(LauncherApplication *first, LauncherApplication *second) {
        NSComparisonResult result = [first.name localizedStandardCompare:second.name];
        return result != NSOrderedSame ? result : [first.URL.path compare:second.URL.path];
    }];
}

static NSString *LauncherOrderKey(LauncherApplication *application) {
    if (application.bundleIdentifier.length > 0) return [@"id:" stringByAppendingString:application.bundleIdentifier];
    return [@"path:" stringByAppendingString:application.URL.path ?: @""];
}

// Keys name a stable identity. Apps that share one key stay together, in the
// order they already had. Apps missing from the saved list keep their relative order.
static NSArray<LauncherApplication *> *LauncherApplicationsInOrder(NSArray<LauncherApplication *> *applications, NSArray<NSString *> *orderKeys) {
    if (applications.count == 0 || orderKeys.count == 0) return applications ?: @[];
    NSMutableDictionary<NSString *, NSMutableArray<LauncherApplication *> *> *grouped = [NSMutableDictionary dictionary];
    for (LauncherApplication *application in applications) {
        NSString *key = LauncherOrderKey(application);
        NSMutableArray<LauncherApplication *> *group = grouped[key];
        if (group == nil) {
            group = [NSMutableArray array];
            grouped[key] = group;
        }
        [group addObject:application];
    }
    NSMutableArray<LauncherApplication *> *ordered = [NSMutableArray arrayWithCapacity:applications.count];
    NSMutableSet<NSString *> *placed = [NSMutableSet set];
    for (NSString *key in orderKeys) {
        if (![key isKindOfClass:NSString.class] || key.length == 0 || [placed containsObject:key]) continue;
        NSArray<LauncherApplication *> *group = grouped[key];
        if (group.count == 0) continue;
        [ordered addObjectsFromArray:group];
        [placed addObject:key];
    }
    for (LauncherApplication *application in applications) {
        if ([placed containsObject:LauncherOrderKey(application)]) continue;
        [ordered addObject:application];
    }
    return ordered;
}

static NSArray<NSString *> *LauncherOrderAfterMove(NSArray<LauncherApplication *> *displayed, NSInteger from, NSInteger to, NSArray<NSString *> *previousOrder) {
    NSArray<LauncherApplication *> *moved = displayed ?: @[];
    NSInteger count = (NSInteger)moved.count;
    if (from != to && from >= 0 && to >= 0 && from < count && to < count) {
        NSMutableArray<LauncherApplication *> *items = [moved mutableCopy];
        LauncherApplication *item = items[(NSUInteger)from];
        [items removeObjectAtIndex:(NSUInteger)from];
        [items insertObject:item atIndex:(NSUInteger)to];
        moved = items;
    }
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (LauncherApplication *application in moved) {
        NSString *key = LauncherOrderKey(application);
        if (key.length == 0 || [seen containsObject:key]) continue;
        [keys addObject:key];
        [seen addObject:key];
    }
    for (NSString *key in previousOrder) {
        if (![key isKindOfClass:NSString.class] || key.length == 0 || [seen containsObject:key]) continue;
        [keys addObject:key];
        [seen addObject:key];
    }
    return keys;
}

// dropGlobal is the insertion gap. Removing an earlier item shifts that gap left.
static NSInteger LauncherDropIndex(NSInteger from, NSInteger dropGlobal, NSInteger count) {
    if (count <= 0 || from < 0 || from >= count) return NSNotFound;
    if (from < dropGlobal) dropGlobal -= 1;
    if (dropGlobal < 0) return 0;
    if (dropGlobal >= count) return count - 1;
    return dropGlobal;
}

typedef struct {
    NSSize itemSize;
    CGFloat iconSize;
    CGFloat columnSpacing;
    CGFloat rowSpacing;
} LauncherGridMetrics;

static LauncherGridMetrics LauncherMetricsForGrid(BOOL compact) {
    if (compact) return (LauncherGridMetrics){NSMakeSize(126.0, 136.0), 102.0, 30.0, 24.0};
    return (LauncherGridMetrics){NSMakeSize(LauncherItemWidth, LauncherItemHeight), LauncherIconSize, LauncherColumnSpacing, LauncherRowSpacing};
}

typedef struct {
    NSInteger columns;
    NSInteger rows;
    NSSize size;
    CGFloat centerYOffset;
    BOOL compact;
} LauncherGridGeometry;

static LauncherGridGeometry LauncherGridForSize(NSSize size) {
    LauncherGridGeometry grid;
    grid.compact = size.width < 1400.0 || size.height < 850.0;
    LauncherGridMetrics metrics = LauncherMetricsForGrid(grid.compact);
    CGFloat sideInset = grid.compact ? 120.0 : LauncherGridSideInset;
    CGFloat columnStride = metrics.itemSize.width + metrics.columnSpacing;
    CGFloat rowStride = metrics.itemSize.height + metrics.rowSpacing;
    grid.columns = MIN(LauncherMaxColumns, MAX(1, (NSInteger)floor((size.width - sideInset + metrics.columnSpacing) / columnStride)));
    grid.rows = MIN(LauncherMaxRows, MAX(1, (NSInteger)floor((size.height - LauncherGridTopReserve + metrics.rowSpacing) / rowStride)));
    grid.size = NSMakeSize(grid.columns * columnStride - metrics.columnSpacing,
                          grid.rows * rowStride - metrics.rowSpacing);
    CGFloat centerY = MIN(size.height / 2.0 - 5.0, size.height - LauncherGridBottomReserve - grid.size.height / 2.0);
    centerY = MAX(LauncherGridTopMargin + grid.size.height / 2.0, centerY);
    grid.centerYOffset = centerY - size.height / 2.0;
    return grid;
}

static NSInteger LauncherPageCount(NSInteger itemCount, NSInteger itemsPerPage) {
    NSInteger pageSize = MAX(1, itemsPerPage);
    return itemCount <= 0 ? 0 : (itemCount + pageSize - 1) / pageSize;
}

static NSArray *LauncherPageSlice(NSArray *items, NSInteger page, NSInteger itemsPerPage) {
    NSInteger count = items.count;
    NSInteger pageSize = MAX(1, itemsPerPage);
    NSInteger start = page * pageSize;
    if (count == 0 || start >= count || start < 0) return @[];
    return [items subarrayWithRange:NSMakeRange(start, MIN(pageSize, count - start))];
}

typedef NS_ENUM(NSInteger, LauncherMoveDirection) {
    LauncherMoveLeft, LauncherMoveRight, LauncherMoveUp, LauncherMoveDown
};

static NSInteger LauncherMovedSelection(NSInteger index, LauncherMoveDirection direction, NSInteger columns, NSInteger count, NSInteger firstVisibleIndex) {
    if (count == 0 || columns <= 0) return -1;
    if (index < 0 || index >= count) return MIN(MAX(0, firstVisibleIndex), count - 1);
    switch (direction) {
        case LauncherMoveLeft: return MAX(0, index - 1);
        case LauncherMoveRight: return MIN(count - 1, index + 1);
        case LauncherMoveUp: return index >= columns ? index - columns : index;
        case LauncherMoveDown:
            return (index / columns + 1) * columns < count ? MIN(count - 1, index + columns) : index;
    }
    return index;
}

@interface LauncherWindow : NSWindow
@end

@implementation LauncherWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
@end

static CGImageRef LauncherCreateBlurredWallpaper(NSURL *URL, NSSize size) CF_RETURNS_RETAINED {
    if (URL == nil || size.width <= 0.0 || size.height <= 0.0) return NULL;
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)URL, NULL);
    if (source == NULL) return NULL;
    NSDictionary *options = @{(__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @(LauncherWallpaperMaxPixelSize),
        (__bridge NSString *)kCGImageSourceShouldCacheImmediately: @YES};
    CGImageRef thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (thumbnail == NULL) return NULL;
    CGFloat ratio = MIN(1.0, LauncherWallpaperMaxPixelSize / MAX(size.width, size.height));
    size_t width = MAX(1, (size_t)ceil(size.width * ratio));
    size_t height = MAX(1, (size_t)ceil(size.height * ratio));
    CGRect extent = CGRectMake(0, 0, width, height);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef bitmap = CGBitmapContextCreate(NULL, width, height, 8, width * 4, colorSpace,
        (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(colorSpace);
    if (bitmap == NULL) {
        CGImageRelease(thumbnail);
        return NULL;
    }
    CGContextSetRGBFillColor(bitmap, LauncherFallbackRed, LauncherFallbackGreen, LauncherFallbackBlue, 1.0);
    CGContextFillRect(bitmap, extent);
    CGFloat scale = MAX((CGFloat)width / CGImageGetWidth(thumbnail), (CGFloat)height / CGImageGetHeight(thumbnail));
    CGFloat imageWidth = CGImageGetWidth(thumbnail) * scale;
    CGFloat imageHeight = CGImageGetHeight(thumbnail) * scale;
    CGContextSetInterpolationQuality(bitmap, kCGInterpolationHigh);
    CGContextDrawImage(bitmap, CGRectMake((width - imageWidth) / 2.0, (height - imageHeight) / 2.0, imageWidth, imageHeight), thumbnail);
    CGImageRelease(thumbnail);

    // Two one-dimensional Gaussian convolutions avoid a GPU context and a large 2D kernel.
    CGFloat sigma = MAX(0.5, LauncherWallpaperBlurSigma * ratio);
    NSInteger radius = (NSInteger)ceil(sigma * 3.0);
    uint32_t kernelWidth = (uint32_t)(radius * 2 + 1);
    NSMutableData *weights = [NSMutableData dataWithLength:kernelWidth * sizeof(int16_t)];
    int16_t *kernel = weights.mutableBytes;
    int32_t divisor = 0;
    for (NSInteger index = -radius; index <= radius; index++) {
        int16_t value = (int16_t)lround(LauncherWallpaperKernelScale * exp(-(index * index) / (2.0 * sigma * sigma)));
        kernel[index + radius] = value;
        divisor += value;
    }
    size_t rowBytes = CGBitmapContextGetBytesPerRow(bitmap);
    void *temporary = calloc(height, rowBytes);
    vImage_Buffer input = {CGBitmapContextGetData(bitmap), height, width, rowBytes};
    vImage_Buffer intermediate = {temporary, height, width, rowBytes};
    vImage_Error error = temporary != NULL ? vImageConvolve_ARGB8888(&input, &intermediate, NULL, 0, 0,
        kernel, 1, kernelWidth, divisor, NULL, kvImageEdgeExtend) : kvImageMemoryAllocationError;
    if (error == kvImageNoError) {
        error = vImageConvolve_ARGB8888(&intermediate, &input, NULL, 0, 0,
            kernel, kernelWidth, 1, divisor, NULL, kvImageEdgeExtend);
    }
    free(temporary);
    CGImageRef rendered = NULL;
    if (error == kvImageNoError) {
        rendered = CGBitmapContextCreateImage(bitmap);
    }
    CGContextRelease(bitmap);
    return rendered;
}

@interface LauncherWallpaperView : NSView
@property (copy) NSURL *wallpaperURL;
@property (copy) NSArray *renderKey;
@property (strong) NSImage *renderedWallpaper;
@property NSUInteger wallpaperGeneration;
@property BOOL renderingWallpaper;
@property BOOL darkBackground;
@property BOOL highContrastBackground;
@property BOOL opaqueBackground;
- (void)refreshForScreen:(NSScreen *)screen;
- (void)refreshWallpaper;
@end

@implementation LauncherWallpaperView

- (void)refreshForScreen:(NSScreen *)screen {
    self.wallpaperURL = screen ? [NSWorkspace.sharedWorkspace desktopImageURLForScreen:screen] : nil;
    [self refreshWallpaper];
}

- (void)refreshWallpaper {
    if (NSIsEmptyRect(self.bounds)) return;
    NSWorkspace *workspace = NSWorkspace.sharedWorkspace;
    BOOL opaque = workspace.accessibilityDisplayShouldReduceTransparency;
    BOOL contrast = workspace.accessibilityDisplayShouldIncreaseContrast;
    BOOL dark = [[self.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
    if (self.darkBackground != dark || self.highContrastBackground != contrast || self.opaqueBackground != opaque) {
        self.darkBackground = dark;
        self.highContrastBackground = contrast;
        self.opaqueBackground = opaque;
        [self setNeedsDisplay:YES];
    }
    if (opaque) return;
    NSURL *fileURL = self.wallpaperURL ? [NSURL fileURLWithPath:self.wallpaperURL.path] : nil;
    NSDictionary *fileInfo = [fileURL resourceValuesForKeys:@[NSURLContentModificationDateKey, NSURLFileSizeKey, NSURLFileResourceIdentifierKey] error:nil];
    // The baked image is capped in points, so a Retina scale change does not need another blur.
    NSArray *key = @[self.wallpaperURL ?: NSNull.null, fileInfo ?: @{}, [NSValue valueWithSize:self.bounds.size]];
    if ([self.renderKey isEqual:key]) return;
    self.renderKey = key;
    NSUInteger generation = ++self.wallpaperGeneration;
    if (self.wallpaperURL == nil) {
        self.renderedWallpaper = nil;
        [self setNeedsDisplay:YES];
        return;
    }
    if (self.renderingWallpaper) return;
    self.renderingWallpaper = YES;
    NSURL *URL = self.wallpaperURL;
    NSSize size = self.bounds.size;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            CGImageRef rendered = LauncherCreateBlurredWallpaper(URL, size);
            dispatch_async(dispatch_get_main_queue(), ^{
                LauncherWallpaperView *strongSelf = weakSelf;
                if (strongSelf != nil) {
                    strongSelf.renderingWallpaper = NO;
                    if (generation == strongSelf.wallpaperGeneration) {
                        strongSelf.renderedWallpaper = rendered ? [[NSImage alloc] initWithCGImage:rendered size:size] : nil;
                        if (rendered == NULL) strongSelf.renderKey = nil;
                        [strongSelf setNeedsDisplay:YES];
                    } else {
                        strongSelf.renderKey = nil;
                        [strongSelf refreshWallpaper];
                    }
                }
                if (rendered != NULL) CGImageRelease(rendered);
            });
        }
    });
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self refreshWallpaper];
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    if (!self.opaqueBackground && self.renderedWallpaper != nil) {
        [self.renderedWallpaper drawInRect:self.bounds fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
            fraction:1.0 respectFlipped:YES hints:nil];
        CGFloat alpha = self.highContrastBackground ? LauncherScrimAlphaHighContrast
            : (self.darkBackground ? LauncherScrimAlphaDark : LauncherScrimAlphaLight);
        [[NSColor colorWithSRGBRed:LauncherScrimRed green:LauncherScrimGreen blue:LauncherScrimBlue alpha:alpha] setFill];
        NSRectFillUsingOperation(self.bounds, NSCompositingOperationSourceOver);
    } else {
        [[NSColor colorWithSRGBRed:LauncherFallbackRed green:LauncherFallbackGreen blue:LauncherFallbackBlue alpha:1.0] setFill];
        NSRectFill(self.bounds);
    }
}

@end

@interface LauncherSettingsBackdropView : NSView
@property (copy) void (^dismissHandler)(void);
@end

@implementation LauncherSettingsBackdropView
- (void)mouseDown:(NSEvent *)event {
    if (self.dismissHandler != nil) self.dismissHandler();
}
@end

@interface LauncherSearchPillView : NSVisualEffectView
@property (weak) NSSearchField *searchField;
@end

@implementation LauncherSearchPillView
- (void)mouseDown:(NSEvent *)event {
    if (self.searchField != nil) {
        [self.window makeFirstResponder:self.searchField];
    }
}
@end

@interface LauncherPageDotsView : NSView
@property NSInteger pageCount;
@property NSInteger currentPage;
@property (copy) void (^pageHandler)(NSInteger page);
- (void)updateWithPageCount:(NSInteger)pageCount currentPage:(NSInteger)currentPage;
@end

@implementation LauncherPageDotsView

- (BOOL)isFlipped { return YES; }

- (NSSize)intrinsicContentSize {
    return NSMakeSize(MAX(16.0, self.pageCount * 14.0), 18.0);
}

- (void)updateWithPageCount:(NSInteger)pageCount currentPage:(NSInteger)currentPage {
    self.pageCount = pageCount;
    self.currentPage = currentPage;
    self.hidden = pageCount <= 1;
    [self invalidateIntrinsicContentSize];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    if (self.pageCount <= 1) return;
    CGFloat spacing = 14.0;
    CGFloat totalWidth = self.pageCount * spacing;
    CGFloat startX = NSMidX(self.bounds) - totalWidth / 2.0 + spacing / 2.0;
    for (NSInteger index = 0; index < self.pageCount; index++) {
        NSColor *color = index == self.currentPage
            ? [NSColor colorWithWhite:1.0 alpha:0.92]
            : [NSColor colorWithWhite:1.0 alpha:0.34];
        [color setFill];
        NSRect dotRect = NSMakeRect(startX + index * spacing - 3.0, NSMidY(self.bounds) - 3.0, 6.0, 6.0);
        [[NSBezierPath bezierPathWithOvalInRect:dotRect] fill];
    }
}

- (void)mouseDown:(NSEvent *)event {
    if (self.pageCount <= 1 || self.pageHandler == nil) return;
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    CGFloat spacing = 14.0;
    CGFloat totalWidth = self.pageCount * spacing;
    CGFloat startX = NSMidX(self.bounds) - totalWidth / 2.0;
    NSInteger page = (NSInteger)floor((point.x - startX) / spacing);
    page = MAX(0, MIN(self.pageCount - 1, page));
    self.pageHandler(page);
}

@end

@interface LauncherItemView : NSView
@property (weak) NSImageView *iconView;
@property BOOL hovered;
@property (nonatomic) BOOL keyboardSelected;
- (void)setHovered:(BOOL)hovered animated:(BOOL)animated;
- (void)animateClick;
@end

@implementation LauncherItemView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self == nil) return nil;
    self.wantsLayer = YES;
    self.layer.masksToBounds = NO;
    self.layer.cornerRadius = 16.0;
    self.layer.borderColor = [NSColor colorWithWhite:1.0 alpha:0.88].CGColor;
    self.focusRingType = NSFocusRingTypeNone;
    return self;
}

- (void)updateIconScaleAnimated:(BOOL)animated {
    CALayer *layer = self.iconView.layer;
    if (layer == nil) return;
    BOOL shouldScale = self.hovered && !self.keyboardSelected;
    CATransform3D target = shouldScale ? CATransform3DMakeScale(LauncherActiveIconScale, LauncherActiveIconScale, 1.0)
        : CATransform3DIdentity;
    if (animated && CATransform3DEqualToTransform(layer.transform, target)) return;

    CABasicAnimation *animation = nil;
    if (animated && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
        animation = [CABasicAnimation animationWithKeyPath:@"transform"];
        animation.fromValue = [NSValue valueWithCATransform3D:(layer.presentationLayer ?: layer).transform];
        animation.toValue = [NSValue valueWithCATransform3D:target];
        animation.duration = 0.16;
        animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.transform = target;
    if (animation != nil) {
        [layer addAnimation:animation forKey:LauncherIconScaleAnimationKey];
    } else {
        [layer removeAnimationForKey:LauncherIconScaleAnimationKey];
    }
    [CATransaction commit];
}

- (void)animateClick {
    CALayer *layer = self.iconView.layer;
    if (layer == nil || NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) return;

    NSValue *initial = [NSValue valueWithCATransform3D:(layer.presentationLayer ?: layer).transform];
    NSValue *pressed = [NSValue valueWithCATransform3D:CATransform3DMakeScale(0.88, 0.88, 1.0)];
    NSValue *resting = [NSValue valueWithCATransform3D:layer.transform];
    CAMediaTimingFunction *easeOut = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:@"transform"];
    animation.values = @[initial, pressed, resting, resting];
    animation.keyTimes = @[@0.0, @0.25, @0.78, @1.0];
    animation.timingFunctions = @[easeOut, easeOut, easeOut];
    animation.duration = 0.14;
    [layer addAnimation:animation forKey:LauncherIconScaleAnimationKey];
}

- (void)setHovered:(BOOL)hovered animated:(BOOL)animated {
    if (animated && self.hovered == hovered) return;
    self.hovered = hovered;
    [self updateIconScaleAnimated:animated];
}

- (void)setKeyboardSelected:(BOOL)keyboardSelected {
    if (_keyboardSelected == keyboardSelected) return;
    _keyboardSelected = keyboardSelected;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.borderWidth = keyboardSelected ? 2.0 : 0.0;
    self.layer.backgroundColor = keyboardSelected ? [NSColor colorWithWhite:0.0 alpha:0.24].CGColor : nil;
    [CATransaction commit];
    [self updateIconScaleAnimated:YES];
}

@end

@interface LauncherCollectionItem : NSCollectionViewItem
@property (strong) NSImageView *iconView;
@property (strong) NSTextField *nameLabel;
@property (strong) NSLayoutConstraint *iconSizeConstraint;
- (void)updateIconSize:(CGFloat)size;
@end

@implementation LauncherCollectionItem

- (LauncherItemView *)itemView {
    return (LauncherItemView *)self.view;
}

- (void)loadView {
    self.view = [[LauncherItemView alloc] initWithFrame:NSMakeRect(0, 0, LauncherItemWidth, LauncherItemHeight)];

    self.iconView = [[NSImageView alloc] initWithFrame:NSZeroRect];
    self.iconView.translatesAutoresizingMaskIntoConstraints = NO;
    self.iconView.imageScaling = NSImageScaleProportionallyUpOrDown;
    self.iconView.imageAlignment = NSImageAlignCenter;
    self.iconView.wantsLayer = YES;

    self.nameLabel = [NSTextField labelWithString:@""];
    self.nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.nameLabel.alignment = NSTextAlignmentCenter;
    self.nameLabel.font = [NSFont systemFontOfSize:14.0 weight:NSFontWeightMedium];
    self.nameLabel.textColor = [NSColor colorWithWhite:1.0 alpha:0.96];
    self.nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    self.nameLabel.maximumNumberOfLines = 1;
    self.nameLabel.cell.truncatesLastVisibleLine = YES;
    NSShadow *labelShadow = [[NSShadow alloc] init];
    labelShadow.shadowColor = [NSColor colorWithWhite:0.0 alpha:0.72];
    labelShadow.shadowBlurRadius = 3.0;
    labelShadow.shadowOffset = NSMakeSize(0, -1);
    self.nameLabel.shadow = labelShadow;

    [self.view addSubview:self.iconView];
    [self.view addSubview:self.nameLabel];
    self.itemView.iconView = self.iconView;
    self.iconSizeConstraint = [self.iconView.widthAnchor constraintEqualToConstant:LauncherIconSize];
    [NSLayoutConstraint activateConstraints:@[
        [self.iconView.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [self.iconView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        self.iconSizeConstraint,
        [self.iconView.heightAnchor constraintEqualToAnchor:self.iconView.widthAnchor],
        [self.nameLabel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:2.0],
        [self.nameLabel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-2.0],
        [self.nameLabel.topAnchor constraintEqualToAnchor:self.iconView.bottomAnchor constant:9.0]
    ]];
}

- (void)updateIconSize:(CGFloat)size {
    self.iconSizeConstraint.constant = size;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    self.iconView.image = nil;
    self.nameLabel.stringValue = @"";
    self.iconView.alphaValue = 1.0;
    self.itemView.keyboardSelected = NO;
    [self.itemView setHovered:NO animated:NO];
}

- (void)configureWithApplication:(LauncherApplication *)application {
    self.iconView.image = application.icon ?: LauncherPlaceholderIcon();
    self.nameLabel.stringValue = application.name;
    self.view.toolTip = application.name;
    self.itemView.keyboardSelected = self.isSelected;
}

- (void)setSelected:(BOOL)selected {
    [super setSelected:selected];
    self.itemView.keyboardSelected = selected;
}

- (NSRect)draggingFrameForSubview:(NSView *)subview {
    // Component frames use a bottom-left origin, even when the collection view is flipped.
    NSRect frame = [subview convertRect:subview.bounds toView:self.view];
    if (self.view.isFlipped) frame.origin.y = NSHeight(self.view.bounds) - NSMaxY(frame);
    return frame;
}

- (NSArray<NSDraggingImageComponent *> *)draggingImageComponents {
    // The default preview only includes the imageView and textField outlets. This
    // cell uses its own icon and label, so the drag image was empty while the
    // source cell was hidden.
    [self.view layoutSubtreeIfNeeded];
    NSMutableArray<NSDraggingImageComponent *> *components = [NSMutableArray array];
    if (self.iconView.image != nil) {
        NSDraggingImageComponent *icon = [NSDraggingImageComponent draggingImageComponentWithKey:NSDraggingImageComponentIconKey];
        icon.contents = self.iconView.image;
        NSRect frame = [self draggingFrameForSubview:self.iconView];
        if (NSIsEmptyRect(frame)) {
            frame = NSMakeRect((NSWidth(self.view.bounds) - LauncherIconSize) / 2.0,
                NSHeight(self.view.bounds) - LauncherIconSize, LauncherIconSize, LauncherIconSize);
        }
        icon.frame = frame;
        [components addObject:icon];
    }
    if (self.nameLabel.stringValue.length > 0 && !NSIsEmptyRect(self.nameLabel.bounds)) {
        NSRect labelBounds = self.nameLabel.bounds;
        NSImage *labelImage = [NSImage imageWithSize:labelBounds.size flipped:NO drawingHandler:^BOOL(NSRect dstRect) {
            NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
            style.alignment = NSTextAlignmentCenter;
            style.lineBreakMode = NSLineBreakByTruncatingTail;
            NSFont *font = self.nameLabel.font ?: [NSFont systemFontOfSize:14.0];
            NSColor *color = self.nameLabel.textColor ?: NSColor.whiteColor;
            [self.nameLabel.stringValue drawInRect:dstRect withAttributes:@{
                NSFontAttributeName: font,
                NSForegroundColorAttributeName: color,
                NSParagraphStyleAttributeName: style
            }];
            return YES;
        }];
        NSDraggingImageComponent *label = [NSDraggingImageComponent draggingImageComponentWithKey:NSDraggingImageComponentLabelKey];
        label.contents = labelImage;
        label.frame = [self draggingFrameForSubview:self.nameLabel];
        [components addObject:label];
    }
    return components;
}

@end

@interface LauncherSettingsCellView : NSTableCellView
@property (strong) NSImageView *appIconView;
@property (strong) NSTextField *appNameLabel;
@property (strong) NSButton *blockedCheckbox;
- (void)configureWithApplication:(LauncherApplication *)application blocked:(BOOL)blocked;
@end

@implementation LauncherSettingsCellView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self == nil) return nil;
    self.identifier = SettingsCellIdentifier;
    self.wantsLayer = YES;
    self.layer.cornerRadius = 10.0;

    self.appIconView = [[NSImageView alloc] initWithFrame:NSZeroRect];
    self.appIconView.translatesAutoresizingMaskIntoConstraints = NO;
    self.appIconView.imageScaling = NSImageScaleProportionallyUpOrDown;

    self.appNameLabel = [NSTextField labelWithString:@""];
    self.appNameLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.appNameLabel.font = [NSFont systemFontOfSize:14.0 weight:NSFontWeightMedium];
    self.appNameLabel.textColor = [NSColor colorWithWhite:1.0 alpha:0.92];
    self.appNameLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;

    self.blockedCheckbox = [NSButton checkboxWithTitle:@"屏蔽" target:nil action:nil];
    self.blockedCheckbox.translatesAutoresizingMaskIntoConstraints = NO;
    self.blockedCheckbox.font = [NSFont systemFontOfSize:12.0 weight:NSFontWeightRegular];
    self.blockedCheckbox.contentTintColor = [NSColor colorWithSRGBRed:0.45 green:0.72 blue:1.0 alpha:1.0];

    [self addSubview:self.appIconView];
    [self addSubview:self.appNameLabel];
    [self addSubview:self.blockedCheckbox];
    [NSLayoutConstraint activateConstraints:@[
        [self.appIconView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:12.0],
        [self.appIconView.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [self.appIconView.widthAnchor constraintEqualToConstant:LauncherSettingsIconSize],
        [self.appIconView.heightAnchor constraintEqualToConstant:LauncherSettingsIconSize],
        [self.appNameLabel.leadingAnchor constraintEqualToAnchor:self.appIconView.trailingAnchor constant:12.0],
        [self.appNameLabel.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [self.appNameLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.blockedCheckbox.leadingAnchor constant:-12.0],
        [self.blockedCheckbox.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-12.0],
        [self.blockedCheckbox.centerYAnchor constraintEqualToAnchor:self.centerYAnchor]
    ]];
    return self;
}

- (void)configureWithApplication:(LauncherApplication *)application blocked:(BOOL)blocked {
    self.appIconView.image = application.icon ?: LauncherPlaceholderIcon();
    self.appNameLabel.stringValue = application.name;
    self.blockedCheckbox.state = blocked ? NSControlStateValueOn : NSControlStateValueOff;
    self.toolTip = application.URL.path;
}

@end

@interface LauncherPageCollectionView : NSCollectionView
@property (copy) NSArray<LauncherApplication *> *applications;
@end
@implementation LauncherPageCollectionView
@end

@interface AppDelegate : NSObject <NSApplicationDelegate, NSCollectionViewDataSource, NSCollectionViewDelegate, NSSearchFieldDelegate, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate>
@property (strong) LauncherWindow *window;
@property (strong) LauncherWallpaperView *wallpaperView;
@property (strong) LauncherSearchPillView *searchPill;
@property (strong) NSSearchField *searchField;
@property (strong) NSButton *settingsButton;
@property (strong) LauncherPageCollectionView *collectionView;
@property (strong) LauncherPageCollectionView *outgoingCollectionView;
@property (strong) LauncherPageCollectionView *spareCollectionView;
@property (strong) NSView *pageContainer;
@property (strong) NSLayoutConstraint *gridWidthConstraint;
@property (strong) NSLayoutConstraint *gridHeightConstraint;
@property (strong) NSLayoutConstraint *gridCenterConstraint;
@property (strong) NSLayoutConstraint *searchWidthConstraint;
@property (strong) NSLayoutConstraint *settingsWidthConstraint;
@property (strong) NSLayoutConstraint *settingsHeightConstraint;
@property (strong) NSTextField *messageLabel;
@property (strong) LauncherPageDotsView *pageDots;
@property (strong) NSArray<LauncherApplication *> *allApplications;
@property (strong) NSDictionary<NSString *, LauncherApplication *> *applicationsByPath;
@property (strong) NSArray<LauncherApplication *> *filteredApplications;
@property (strong) NSArray<LauncherApplication *> *pageApplications;
@property (strong) NSArray<LauncherApplication *> *settingsApplications;
@property (strong) NSMutableSet<NSString *> *hiddenApplicationPaths;
@property (strong) NSMutableSet<NSString *> *hiddenApplicationBundleIdentifiers;
@property (copy) NSArray<NSString *> *applicationOrder;
@property (copy) NSString *reorderDragKey;
@property BOOL reorderDragActive;
@property (strong) NSMutableSet<NSString *> *loadingIconPaths;
@property (strong) NSMutableDictionary<NSString *, LauncherApplication *> *pendingIconApplications;
@property BOOL iconLoadScheduled;
@property BOOL iconWorkerBusy;
@property NSUInteger iconRequestGeneration;
@property (copy) NSArray *iconViewportKey;
@property (strong) NSCache<NSArray *, NSImage *> *iconCache;
@property (strong) dispatch_queue_t iconQueue;
@property (strong) NSView *settingsBackdrop;
@property (strong) NSVisualEffectView *settingsPanel;
@property (strong) NSSearchField *settingsSearchField;
@property (strong) NSTableView *settingsTableView;
@property (strong) NSTextField *settingsSummaryLabel;
@property (strong) NSPopUpButton *hotKeyPopup;
@property (strong) NSTextField *hotKeyStatusLabel;
@property EventHandlerRef hotKeyHandler;
@property EventHotKeyRef hotKeyRegistration;
@property NSInteger hotKeyChoice;
@property BOOL reopenAfterDismissal;
@property BOOL compactGrid;
@property NSInteger columns;
@property NSInteger rows;
@property NSInteger itemsPerPage;
@property NSInteger currentPage;
@property NSInteger selectedApplicationIndex;
@property BOOL finishedLoading;
@property NSPoint trackpadOffset;
@property BOOL trackpadPageTurned;
@property NSTimeInterval lastWheelPageChange;
@property BOOL pageTransitionInProgress;
@property NSUInteger pageTransitionGeneration;
@property NSInteger pendingPage;
@property BOOL isDismissing;
@property BOOL launchInProgress;
@property NSUInteger launchFeedbackToken;
// One discovery job runs at a time. A dropped filesystem event sets needsFullApplicationScan.
// pendingApplicationPaths holds the incremental paths until that job starts.
@property BOOL discoveryRefreshScheduled;
@property BOOL discoveryInProgress;
@property BOOL needsFullApplicationScan;
@property (strong) NSMutableSet<NSString *> *pendingApplicationPaths;
@property FSEventStreamRef applicationEventStream;
@property NSTimeInterval lastFullApplicationScan;
@property (strong) id keyMonitor;
@property (strong) id scrollMonitor;
@property (strong) id clickMonitor;
@property (strong) id hoverMonitor;
@property (weak) LauncherItemView *hoveredItemView;
// Seams used by the filesystem callback and the logic tests.
- (void)showPage:(NSInteger)page;
- (void)showAdjacentPage:(NSInteger)direction;
- (void)showLauncher;
- (void)activateFromGlobalHotKey;
- (void)applyLauncherFilter;
- (void)applyLauncherFilterPreservingSelection:(BOOL)preserveSelection;
- (void)selectApplicationAtIndex:(NSInteger)index;
- (void)moveSelectionInDirection:(LauncherMoveDirection)direction;
- (void)launchSelectedApplication;
- (void)launchApplication:(LauncherApplication *)application;
- (void)loadIconsForApplications:(NSArray<LauncherApplication *> *)applications;
- (NSImage *)readIconForApplication:(LauncherApplication *)application pixelSize:(NSUInteger)pixels;
- (BOOL)acceptLoadedIcon:(NSImage *)icon forApplication:(LauncherApplication *)application pixelSize:(NSUInteger)pixels;
- (NSArray<LauncherApplication *> *)visibleIconApplications;
- (NSUInteger)desiredIconPixelSize;
- (void)cancelIconRequests;
- (void)refreshVisibleApplicationIcons;
- (void)mergeDiscoveredApplications:(NSArray<LauncherApplication *> *)applications placeholderIcon:(NSImage *)placeholderIcon;
- (NSArray<NSURL *> *)applicationSearchRoots;
- (NSArray<NSURL *> *)applicationURLs;
- (void)recordApplicationPaths:(NSArray<NSString *> *)paths;
- (void)refreshApplicationsIfNeeded;
- (void)updateLayoutForFrame:(NSRect)frame;
@end

static OSStatus LauncherHandleHotKey(EventHandlerCallRef handler, EventRef event, void *context) {
    (void)handler;
    EventHotKeyID identifier;
    OSStatus status = GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID,
        NULL, sizeof(identifier), NULL, &identifier);
    AppDelegate *delegate = (__bridge AppDelegate *)context;
    if (status != noErr || identifier.signature != LauncherHotKeySignature || identifier.id != delegate.hotKeyChoice) {
        return eventNotHandledErr;
    }
    [delegate activateFromGlobalHotKey];
    return noErr;
}

static void LauncherApplicationFilesChanged(ConstFSEventStreamRef stream, void *info, size_t count, void *eventPaths,
    const FSEventStreamEventFlags flags[], const FSEventStreamEventId eventIDs[]) {
    (void)stream;
    (void)eventIDs;
    AppDelegate *delegate = (__bridge AppDelegate *)info;
    NSArray<NSString *> *paths = (__bridge NSArray *)eventPaths;
    NSMutableSet<NSString *> *changes = [NSMutableSet set];
    NSMutableDictionary<NSString *, NSString *> *rootPaths = [NSMutableDictionary dictionary];
    for (NSURL *root in [delegate applicationSearchRoots]) {
        NSString *canonical = root.URLByResolvingSymlinksInPath.standardizedURL.path;
        rootPaths[root.path.stringByStandardizingPath] = canonical;
        rootPaths[canonical] = canonical;
    }
    for (size_t index = 0; index < count; index++) {
        if (flags[index] & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
            | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped)) {
            delegate.needsFullApplicationScan = YES;
        }
        NSString *path = paths[index].stringByStandardizingPath;
        // A missing ~/Applications may require watching its parent. Ignore unrelated home changes
        // using string comparisons, before resolving any paths or touching the filesystem.
        for (NSString *root in rootPaths) {
            NSString *prefix = [root stringByAppendingString:@"/"];
            if (![path isEqual:root] && ![path hasPrefix:prefix]) continue;
            BOOL foundApplication = NO;
            if (path.length >= prefix.length) {
                NSString *applicationPath = LauncherOuterApplicationPath(rootPaths[root], [path substringFromIndex:prefix.length]);
                if (applicationPath != nil) {
                    [changes addObject:applicationPath];
                    foundApplication = YES;
                }
            }
            if (!foundApplication && (flags[index] & kFSEventStreamEventFlagItemIsDir)) delegate.needsFullApplicationScan = YES;
            break;
        }
    }
    [delegate recordApplicationPaths:changes.allObjects];
}

@implementation AppDelegate

#pragma mark Window

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    NSArray<NSString *> *savedHiddenPaths = [NSUserDefaults.standardUserDefaults stringArrayForKey:@"HiddenApplicationPaths"] ?: @[];
    self.hiddenApplicationPaths = [NSMutableSet setWithArray:savedHiddenPaths];
    NSArray<NSString *> *savedHiddenBundleIdentifiers = [NSUserDefaults.standardUserDefaults stringArrayForKey:@"HiddenApplicationBundleIdentifiers"] ?: @[];
    self.hiddenApplicationBundleIdentifiers = [NSMutableSet setWithArray:savedHiddenBundleIdentifiers];
    self.applicationOrder = [NSUserDefaults.standardUserDefaults stringArrayForKey:LauncherApplicationOrderDefaultsKey] ?: @[];
    self.loadingIconPaths = [NSMutableSet set];
    self.pendingIconApplications = [NSMutableDictionary dictionary];
    self.iconQueue = dispatch_queue_create("com.leon.maclauncher.icons", DISPATCH_QUEUE_SERIAL);
    self.pendingApplicationPaths = [NSMutableSet set];
    self.pendingPage = -1;
    self.applicationsByPath = @{};
    self.selectedApplicationIndex = -1;
    NSScreen *screen = NSScreen.mainScreen ?: NSScreen.screens.firstObject;
    NSRect frame = screen ? screen.frame : NSMakeRect(0, 0, 1440, 900);
    self.window = [[LauncherWindow alloc]
        initWithContentRect:frame
        styleMask:NSWindowStyleMaskBorderless
        backing:NSBackingStoreBuffered
        defer:NO];
    self.window.delegate = self;
    self.window.backgroundColor = NSColor.clearColor;
    self.window.opaque = NO;
    self.window.hasShadow = NO;
    self.window.acceptsMouseMovedEvents = YES;
    self.window.level = NSNormalWindowLevel + 1;
    self.window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces
        | NSWindowCollectionBehaviorFullScreenPrimary
        | NSWindowCollectionBehaviorStationary;
    [self buildInterfaceForScreen:screen frame:frame];
    self.window.alphaValue = 0.0;
    [self.window makeKeyAndOrderFront:nil];
    [self activateLauncherApplication];
    [NSApp setPresentationOptions:NSApplicationPresentationAutoHideDock | NSApplicationPresentationAutoHideMenuBar];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration = 0.26;
        context.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        self.window.animator.alphaValue = 1.0;
    } completionHandler:nil];
    [self.window makeFirstResponder:self.searchField];
    [self installInputHandlers];
    [self configureGlobalHotKey:[NSUserDefaults.standardUserDefaults integerForKey:LauncherGlobalHotKeyDefaultsKey]];
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(screenParametersDidChange:)
               name:NSApplicationDidChangeScreenParametersNotification
             object:nil];
    [[NSWorkspace.sharedWorkspace notificationCenter] addObserver:self selector:@selector(backgroundSettingsDidChange:)
        name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil];
    [[NSWorkspace.sharedWorkspace notificationCenter] addObserver:self selector:@selector(backgroundSettingsDidChange:)
        name:NSWorkspaceActiveSpaceDidChangeNotification object:nil];
    [self startApplicationMonitoring];
    [self startDiscoveringApplications];
}

#pragma mark Interface

- (void)buildInterfaceForScreen:(NSScreen *)screen frame:(NSRect)frame {
    LauncherWallpaperView *wallpaperView = [[LauncherWallpaperView alloc] initWithFrame:frame];
    wallpaperView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.wallpaperView = wallpaperView;
    self.window.contentView = wallpaperView;

    NSView *searchShadowView = [[NSView alloc] initWithFrame:NSZeroRect];
    searchShadowView.translatesAutoresizingMaskIntoConstraints = NO;
    searchShadowView.wantsLayer = YES;
    searchShadowView.layer.cornerRadius = 17.0;
    searchShadowView.layer.backgroundColor = [NSColor colorWithWhite:0.0 alpha:0.16].CGColor;
    searchShadowView.layer.shadowColor = NSColor.blackColor.CGColor;
    searchShadowView.layer.shadowOpacity = 0.34;
    searchShadowView.layer.shadowRadius = 18.0;
    searchShadowView.layer.shadowOffset = NSMakeSize(0, -5.0);
    [wallpaperView addSubview:searchShadowView];

    self.searchPill = [[LauncherSearchPillView alloc] initWithFrame:NSZeroRect];
    self.searchPill.translatesAutoresizingMaskIntoConstraints = NO;
    self.searchPill.material = NSVisualEffectMaterialHUDWindow;
    self.searchPill.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    self.searchPill.state = NSVisualEffectStateActive;
    self.searchPill.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    self.searchPill.wantsLayer = YES;
    self.searchPill.layer.cornerRadius = 17.0;
    self.searchPill.layer.masksToBounds = YES;
    self.searchPill.layer.borderWidth = 1.0;
    self.searchPill.layer.borderColor = [NSColor colorWithWhite:1.0 alpha:0.18].CGColor;
    self.searchPill.layer.backgroundColor = [NSColor colorWithWhite:0.04 alpha:0.13].CGColor;
    [wallpaperView addSubview:self.searchPill];

    self.searchField = [[NSSearchField alloc] initWithFrame:NSZeroRect];
    self.searchField.translatesAutoresizingMaskIntoConstraints = NO;
    self.searchField.delegate = self;
    self.searchField.bezeled = NO;
    self.searchField.drawsBackground = NO;
    self.searchField.focusRingType = NSFocusRingTypeNone;
    self.searchField.font = [NSFont systemFontOfSize:17.0 weight:NSFontWeightRegular];
    self.searchField.textColor = [NSColor colorWithWhite:1.0 alpha:0.96];
    self.searchField.alignment = NSTextAlignmentLeft;
    self.searchField.controlSize = NSControlSizeLarge;
    NSSearchFieldCell *searchCell = (NSSearchFieldCell *)self.searchField.cell;
    searchCell.alignment = NSTextAlignmentLeft;
    searchCell.placeholderString = @"搜索应用名称、拼音或首字母";
    searchCell.searchButtonCell = nil;
    [self.searchField setAccessibilityLabel:searchCell.placeholderString];
    [self.searchPill addSubview:self.searchField];
    self.searchPill.searchField = self.searchField;

    NSImage *settingsImage = [NSImage imageWithSystemSymbolName:@"gearshape.fill" accessibilityDescription:@"设置"];
    self.settingsButton = [NSButton buttonWithImage:settingsImage target:self action:@selector(openSettings:)];
    self.settingsButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.settingsButton.bordered = NO;
    self.settingsButton.bezelStyle = NSBezelStyleInline;
    self.settingsButton.imageScaling = NSImageScaleProportionallyDown;
    self.settingsButton.contentTintColor = [NSColor colorWithWhite:1.0 alpha:0.86];
    self.settingsButton.toolTip = @"启动器设置";
    self.settingsButton.enabled = NO;
    [wallpaperView addSubview:self.settingsButton];

    LauncherGridGeometry grid = LauncherGridForSize(frame.size);
    self.columns = grid.columns;
    self.rows = grid.rows;
    self.itemsPerPage = self.columns * self.rows;
    self.compactGrid = grid.compact;

    self.pageContainer = [[NSView alloc] initWithFrame:NSZeroRect];
    self.pageContainer.translatesAutoresizingMaskIntoConstraints = NO;
    self.pageContainer.wantsLayer = YES;
    self.pageContainer.layer.masksToBounds = YES;
    [wallpaperView addSubview:self.pageContainer];
    self.collectionView = [self makeCollectionView];
    [self installCollectionView:self.collectionView];

    self.messageLabel = [NSTextField labelWithString:@"正在读取应用程序…"];
    self.messageLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.messageLabel.alignment = NSTextAlignmentCenter;
    self.messageLabel.font = [NSFont systemFontOfSize:16.0 weight:NSFontWeightMedium];
    self.messageLabel.textColor = [NSColor colorWithWhite:1.0 alpha:0.68];
    NSShadow *messageShadow = [[NSShadow alloc] init];
    messageShadow.shadowColor = [NSColor colorWithWhite:0.0 alpha:0.65];
    messageShadow.shadowBlurRadius = 4.0;
    messageShadow.shadowOffset = NSMakeSize(0, -1);
    self.messageLabel.shadow = messageShadow;
    [wallpaperView addSubview:self.messageLabel];

    self.pageDots = [[LauncherPageDotsView alloc] initWithFrame:NSZeroRect];
    self.pageDots.translatesAutoresizingMaskIntoConstraints = NO;
    self.pageDots.hidden = YES;
    __weak typeof(self) weakSelf = self;
    self.pageDots.pageHandler = ^(NSInteger page) {
        [weakSelf showPage:page animated:YES];
    };
    [wallpaperView addSubview:self.pageDots];
    [self buildSettingsOverlayInView:wallpaperView frame:frame];

    self.gridWidthConstraint = [self.pageContainer.widthAnchor constraintEqualToConstant:grid.size.width];
    self.gridHeightConstraint = [self.pageContainer.heightAnchor constraintEqualToConstant:grid.size.height];
    self.gridCenterConstraint = [self.pageContainer.centerYAnchor constraintEqualToAnchor:wallpaperView.centerYAnchor constant:-5.0];
    self.searchWidthConstraint = [self.searchPill.widthAnchor constraintEqualToConstant:LauncherSearchFieldMaxWidth];
    [NSLayoutConstraint activateConstraints:@[
        [searchShadowView.centerXAnchor constraintEqualToAnchor:wallpaperView.centerXAnchor],
        [searchShadowView.centerYAnchor constraintEqualToAnchor:self.searchPill.centerYAnchor],
        [searchShadowView.widthAnchor constraintEqualToAnchor:self.searchPill.widthAnchor],
        [searchShadowView.heightAnchor constraintEqualToAnchor:self.searchPill.heightAnchor],
        [self.searchPill.topAnchor constraintEqualToAnchor:wallpaperView.topAnchor constant:54.0],
        [self.searchPill.centerXAnchor constraintEqualToAnchor:wallpaperView.centerXAnchor],
        self.searchWidthConstraint,
        [self.searchPill.heightAnchor constraintEqualToConstant:52.0],
        [self.searchField.leadingAnchor constraintEqualToAnchor:self.searchPill.leadingAnchor constant:22.0],
        [self.searchField.trailingAnchor constraintEqualToAnchor:self.searchPill.trailingAnchor constant:-22.0],
        [self.searchField.centerYAnchor constraintEqualToAnchor:self.searchPill.centerYAnchor],
        [self.searchField.heightAnchor constraintEqualToConstant:26.0],
        [self.settingsButton.topAnchor constraintEqualToAnchor:wallpaperView.topAnchor constant:38.0],
        [self.settingsButton.trailingAnchor constraintEqualToAnchor:wallpaperView.trailingAnchor constant:-42.0],
        [self.settingsButton.widthAnchor constraintEqualToConstant:44.0],
        [self.settingsButton.heightAnchor constraintEqualToConstant:44.0],
        [self.pageContainer.centerXAnchor constraintEqualToAnchor:wallpaperView.centerXAnchor],
        self.gridCenterConstraint,
        self.gridWidthConstraint,
        self.gridHeightConstraint,
        [self.messageLabel.centerXAnchor constraintEqualToAnchor:wallpaperView.centerXAnchor],
        [self.messageLabel.centerYAnchor constraintEqualToAnchor:wallpaperView.centerYAnchor],
        [self.pageDots.centerXAnchor constraintEqualToAnchor:wallpaperView.centerXAnchor],
        [self.pageDots.bottomAnchor constraintEqualToAnchor:wallpaperView.bottomAnchor constant:-30.0],
        [self.pageDots.heightAnchor constraintEqualToConstant:18.0]
    ]];
    [self updateLayoutForFrame:frame];
    [wallpaperView refreshForScreen:screen];
}

- (void)showLauncher {
    if (self.isDismissing || self.window.isVisible) return;

    self.searchField.stringValue = @"";
    self.settingsBackdrop.hidden = YES;
    self.settingsSearchField.stringValue = @"";
    [self applyLauncherFilter];

    self.window.alphaValue = 0.0;
    [NSApp unhide:nil];
    [NSApp setPresentationOptions:NSApplicationPresentationAutoHideDock | NSApplicationPresentationAutoHideMenuBar];
    [self.window makeKeyAndOrderFront:nil];
    [self activateLauncherApplication];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration = 0.26;
        context.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        self.window.animator.alphaValue = 1.0;
    } completionHandler:nil];
    [self.window makeFirstResponder:self.searchField];
    [self refreshApplicationsIfNeeded];
    [self loadIconsForApplications:self.pageApplications];
    [self.wallpaperView refreshForScreen:self.window.screen];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    if (!flag) [self showLauncher];
    return YES;
}

- (void)activateFromGlobalHotKey {
    if (self.isDismissing) {
        self.reopenAfterDismissal = YES;
        return;
    }
    NSPoint pointer = NSEvent.mouseLocation;
    NSScreen *screen = NSScreen.mainScreen ?: NSScreen.screens.firstObject;
    for (NSScreen *candidate in NSScreen.screens) {
        if (!NSPointInRect(pointer, candidate.frame)) continue;
        screen = candidate;
        break;
    }
    if (screen != nil && !NSEqualRects(self.window.frame, screen.frame)) {
        [self.window setFrame:screen.frame display:YES animate:NO];
        [self updateLayoutForFrame:screen.frame];
        [self.wallpaperView refreshForScreen:screen];
    }
    if (!self.window.isVisible) {
        [self showLauncher];
        return;
    }
    [self.window makeKeyAndOrderFront:nil];
    [self activateLauncherApplication];
    [self.window makeFirstResponder:self.settingsBackdrop.hidden ? self.searchField : self.settingsSearchField];
}

- (void)activateLauncherApplication {
    if (@available(macOS 14.0, *)) {
        [NSApp activate];
    } else {
        [NSApp activateIgnoringOtherApps:YES];
    }
}

- (void)screenParametersDidChange:(NSNotification *)notification {
    (void)notification;
    if (self.window == nil) return;
    NSScreen *screen = self.window.screen ?: NSScreen.mainScreen ?: NSScreen.screens.firstObject;
    if (screen == nil) return;
    if (!NSEqualRects(self.window.frame, screen.frame)) [self.window setFrame:screen.frame display:NO animate:NO];
    [self updateLayoutForFrame:screen.frame];
    [self loadIconsForApplications:self.pageApplications];
    [self.wallpaperView refreshForScreen:screen];
}

- (void)windowDidChangeScreen:(NSNotification *)notification {
    [self screenParametersDidChange:notification];
}

- (void)windowDidChangeBackingProperties:(NSNotification *)notification {
    [self screenParametersDidChange:notification];
}

- (void)backgroundSettingsDidChange:(NSNotification *)notification {
    (void)notification;
    [self.wallpaperView refreshForScreen:self.window.screen];
}

- (void)updateLayoutForFrame:(NSRect)frame {
    LauncherGridGeometry grid = LauncherGridForSize(frame.size);
    NSInteger anchor = self.selectedApplicationIndex >= 0 ? self.selectedApplicationIndex : self.currentPage * MAX(1, self.itemsPerPage);
    BOOL metricsChanged = self.compactGrid != grid.compact;
    BOOL changed = metricsChanged || self.columns != grid.columns || self.rows != grid.rows;
    self.columns = grid.columns;
    self.rows = grid.rows;
    self.itemsPerPage = grid.columns * grid.rows;
    self.compactGrid = grid.compact;
    self.gridWidthConstraint.constant = grid.size.width;
    // Extend the clipping area above the first row while keeping the grid in place.
    self.gridHeightConstraint.constant = grid.size.height + LauncherGridTopInset;
    self.gridCenterConstraint.constant = grid.centerYOffset + LauncherGridTopInset / 2.0;
    self.searchWidthConstraint.constant = MIN(LauncherSearchFieldMaxWidth, MAX(LauncherSearchFieldMinWidth, frame.size.width - LauncherChromeHorizontalMargin));
    self.settingsWidthConstraint.constant = MIN(LauncherSettingsPanelMaxWidth, frame.size.width - LauncherChromeHorizontalMargin);
    self.settingsHeightConstraint.constant = MIN(LauncherSettingsPanelMaxHeight, frame.size.height - LauncherSettingsPanelVerticalMargin);
    if (changed) {
        [self cancelPageTransition];
        if (metricsChanged) {
            [self updateCollectionLayout:self.collectionView];
            [self updateCollectionLayout:self.spareCollectionView];
        }
        [self showPage:anchor / self.itemsPerPage];
    }
}

- (void)installCollectionView:(LauncherPageCollectionView *)view {
    // NSCollectionView is flipped. An autoresizing mask inside this unflipped
    // container becomes a constant height of 0, so the icons never appear.
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [self.pageContainer addSubview:view];
    [NSLayoutConstraint activateConstraints:@[
        [view.leadingAnchor constraintEqualToAnchor:self.pageContainer.leadingAnchor],
        [view.trailingAnchor constraintEqualToAnchor:self.pageContainer.trailingAnchor],
        [view.topAnchor constraintEqualToAnchor:self.pageContainer.topAnchor],
        [view.bottomAnchor constraintEqualToAnchor:self.pageContainer.bottomAnchor]
    ]];
}

- (void)updateCollectionLayout:(LauncherPageCollectionView *)view {
    LauncherGridMetrics metrics = LauncherMetricsForGrid(self.compactGrid);
    NSCollectionViewFlowLayout *layout = (NSCollectionViewFlowLayout *)view.collectionViewLayout;
    layout.itemSize = metrics.itemSize;
    layout.minimumInteritemSpacing = metrics.columnSpacing;
    layout.minimumLineSpacing = metrics.rowSpacing;
    layout.sectionInset = NSEdgeInsetsMake(LauncherGridTopInset, 0.0, 0.0, 0.0);
    for (LauncherCollectionItem *item in view.visibleItems) [item updateIconSize:metrics.iconSize];
}

- (LauncherPageCollectionView *)makeCollectionView {
    LauncherPageCollectionView *view = [[LauncherPageCollectionView alloc] initWithFrame:NSZeroRect];
    view.translatesAutoresizingMaskIntoConstraints = NO;
    view.collectionViewLayout = [[NSCollectionViewFlowLayout alloc] init];
    [self updateCollectionLayout:view];
    view.dataSource = self;
    view.delegate = self;
    view.selectable = YES;
    view.allowsMultipleSelection = NO;
    view.focusRingType = NSFocusRingTypeNone;
    view.backgroundColors = @[NSColor.clearColor];
    view.wantsLayer = YES;
    view.layer.backgroundColor = NSColor.clearColor.CGColor;
    NSClickGestureRecognizer *activateGesture = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(activateClickedApplication:)];
    activateGesture.delaysPrimaryMouseButtonEvents = NO;
    [view addGestureRecognizer:activateGesture];
    [view registerForDraggedTypes:@[LauncherReorderPasteboardType]];
    [view setDraggingSourceOperationMask:NSDragOperationMove forLocal:YES];
    [view registerClass:LauncherCollectionItem.class forItemWithIdentifier:LauncherItemIdentifier];
    return view;
}

#pragma mark Settings

- (void)buildSettingsOverlayInView:(NSView *)rootView frame:(NSRect)frame {
    LauncherSettingsBackdropView *settingsBackdrop = [[LauncherSettingsBackdropView alloc] initWithFrame:NSZeroRect];
    self.settingsBackdrop = settingsBackdrop;
    self.settingsBackdrop.translatesAutoresizingMaskIntoConstraints = NO;
    self.settingsBackdrop.wantsLayer = YES;
    self.settingsBackdrop.layer.backgroundColor = [NSColor colorWithWhite:0.0 alpha:0.38].CGColor;
    self.settingsBackdrop.hidden = YES;
    __weak typeof(self) weakSelf = self;
    settingsBackdrop.dismissHandler = ^{
        [weakSelf closeSettings:nil];
    };
    [rootView addSubview:self.settingsBackdrop];

    self.settingsPanel = [[NSVisualEffectView alloc] initWithFrame:NSZeroRect];
    NSVisualEffectView *panel = self.settingsPanel;
    panel.translatesAutoresizingMaskIntoConstraints = NO;
    panel.material = NSVisualEffectMaterialHUDWindow;
    panel.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    panel.state = NSVisualEffectStateActive;
    panel.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    panel.wantsLayer = YES;
    panel.layer.cornerRadius = 22.0;
    panel.layer.masksToBounds = YES;
    panel.layer.borderWidth = 1.0;
    panel.layer.borderColor = [NSColor colorWithWhite:1.0 alpha:0.17].CGColor;
    [self.settingsBackdrop addSubview:panel];

    NSTextField *titleLabel = [NSTextField labelWithString:@"启动器设置"];
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    titleLabel.font = [NSFont systemFontOfSize:21.0 weight:NSFontWeightSemibold];
    titleLabel.textColor = NSColor.whiteColor;
    [panel addSubview:titleLabel];

    NSTextField *subtitleLabel = [NSTextField labelWithString:@"勾选要从启动器和搜索结果中隐藏的应用"];
    subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    subtitleLabel.font = [NSFont systemFontOfSize:12.0 weight:NSFontWeightRegular];
    subtitleLabel.textColor = [NSColor colorWithWhite:1.0 alpha:0.55];
    [panel addSubview:subtitleLabel];

    self.settingsSummaryLabel = [NSTextField labelWithString:@"已屏蔽 0 个应用"];
    self.settingsSummaryLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.settingsSummaryLabel.font = [NSFont systemFontOfSize:12.0 weight:NSFontWeightMedium];
    self.settingsSummaryLabel.textColor = [NSColor colorWithWhite:1.0 alpha:0.62];
    self.settingsSummaryLabel.alignment = NSTextAlignmentRight;
    [panel addSubview:self.settingsSummaryLabel];

    NSTextField *hotKeyLabel = [NSTextField labelWithString:@"全局唤起快捷键"];
    hotKeyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    hotKeyLabel.textColor = NSColor.whiteColor;
    [panel addSubview:hotKeyLabel];

    self.hotKeyPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.hotKeyPopup.translatesAutoresizingMaskIntoConstraints = NO;
    self.hotKeyPopup.target = self;
    self.hotKeyPopup.action = @selector(globalHotKeySelectionChanged:);
    [self.hotKeyPopup setAccessibilityLabel:hotKeyLabel.stringValue];
    for (NSUInteger index = 0; index < LauncherHotKeyCount; index++) {
        [self.hotKeyPopup addItemWithTitle:LauncherHotKeys[index].title];
    }
    [panel addSubview:self.hotKeyPopup];

    self.hotKeyStatusLabel = [NSTextField labelWithString:@""];
    self.hotKeyStatusLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.hotKeyStatusLabel.font = [NSFont systemFontOfSize:12.0];
    self.hotKeyStatusLabel.textColor = NSColor.systemOrangeColor;
    [panel addSubview:self.hotKeyStatusLabel];

    self.settingsSearchField = [[NSSearchField alloc] initWithFrame:NSZeroRect];
    self.settingsSearchField.translatesAutoresizingMaskIntoConstraints = NO;
    self.settingsSearchField.placeholderString = @"搜索应用";
    self.settingsSearchField.delegate = self;
    self.settingsSearchField.controlSize = NSControlSizeLarge;
    self.settingsSearchField.font = [NSFont systemFontOfSize:14.0 weight:NSFontWeightRegular];
    [panel addSubview:self.settingsSearchField];

    NSTableColumn *applicationColumn = [[NSTableColumn alloc] initWithIdentifier:@"Application"];
    applicationColumn.resizingMask = NSTableColumnAutoresizingMask;
    self.settingsTableView = [[NSTableView alloc] initWithFrame:NSZeroRect];
    [self.settingsTableView addTableColumn:applicationColumn];
    self.settingsTableView.headerView = nil;
    self.settingsTableView.dataSource = self;
    self.settingsTableView.delegate = self;
    self.settingsTableView.rowHeight = 54.0;
    self.settingsTableView.intercellSpacing = NSMakeSize(0, 4.0);
    self.settingsTableView.backgroundColor = NSColor.clearColor;
    self.settingsTableView.gridStyleMask = NSTableViewGridNone;
    self.settingsTableView.selectionHighlightStyle = NSTableViewSelectionHighlightStyleNone;

    NSScrollView *settingsScrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    settingsScrollView.translatesAutoresizingMaskIntoConstraints = NO;
    settingsScrollView.documentView = self.settingsTableView;
    settingsScrollView.drawsBackground = NO;
    settingsScrollView.borderType = NSNoBorder;
    settingsScrollView.hasVerticalScroller = YES;
    settingsScrollView.autohidesScrollers = YES;
    [panel addSubview:settingsScrollView];

    NSButton *showAllButton = [NSButton buttonWithTitle:@"全部显示" target:self action:@selector(showAllApplications:)];
    showAllButton.translatesAutoresizingMaskIntoConstraints = NO;
    showAllButton.bezelStyle = NSBezelStyleRounded;
    [panel addSubview:showAllButton];

    NSButton *doneButton = [NSButton buttonWithTitle:@"完成" target:self action:@selector(closeSettings:)];
    doneButton.translatesAutoresizingMaskIntoConstraints = NO;
    doneButton.bezelStyle = NSBezelStyleRounded;
    doneButton.keyEquivalent = @"\r";
    [panel addSubview:doneButton];

    CGFloat panelWidth = MIN(LauncherSettingsPanelMaxWidth, frame.size.width - LauncherChromeHorizontalMargin);
    CGFloat panelHeight = MIN(LauncherSettingsPanelMaxHeight, frame.size.height - LauncherSettingsPanelVerticalMargin);
    self.settingsWidthConstraint = [panel.widthAnchor constraintEqualToConstant:panelWidth];
    self.settingsHeightConstraint = [panel.heightAnchor constraintEqualToConstant:panelHeight];
    [NSLayoutConstraint activateConstraints:@[
        [self.settingsBackdrop.leadingAnchor constraintEqualToAnchor:rootView.leadingAnchor],
        [self.settingsBackdrop.trailingAnchor constraintEqualToAnchor:rootView.trailingAnchor],
        [self.settingsBackdrop.topAnchor constraintEqualToAnchor:rootView.topAnchor],
        [self.settingsBackdrop.bottomAnchor constraintEqualToAnchor:rootView.bottomAnchor],
        [panel.centerXAnchor constraintEqualToAnchor:self.settingsBackdrop.centerXAnchor],
        [panel.centerYAnchor constraintEqualToAnchor:self.settingsBackdrop.centerYAnchor],
        self.settingsWidthConstraint,
        self.settingsHeightConstraint,
        [titleLabel.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:26.0],
        [titleLabel.topAnchor constraintEqualToAnchor:panel.topAnchor constant:23.0],
        [hotKeyLabel.leadingAnchor constraintEqualToAnchor:titleLabel.leadingAnchor],
        [hotKeyLabel.centerYAnchor constraintEqualToAnchor:self.hotKeyPopup.centerYAnchor],
        [self.hotKeyPopup.leadingAnchor constraintEqualToAnchor:hotKeyLabel.trailingAnchor constant:12.0],
        [self.hotKeyPopup.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:12.0],
        [self.hotKeyPopup.widthAnchor constraintEqualToConstant:108.0],
        [self.hotKeyStatusLabel.leadingAnchor constraintEqualToAnchor:self.hotKeyPopup.trailingAnchor constant:12.0],
        [self.hotKeyStatusLabel.centerYAnchor constraintEqualToAnchor:hotKeyLabel.centerYAnchor],
        [self.hotKeyStatusLabel.trailingAnchor constraintLessThanOrEqualToAnchor:panel.trailingAnchor constant:-26.0],
        [subtitleLabel.leadingAnchor constraintEqualToAnchor:titleLabel.leadingAnchor],
        [subtitleLabel.topAnchor constraintEqualToAnchor:self.hotKeyPopup.bottomAnchor constant:14.0],
        [self.settingsSummaryLabel.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-26.0],
        [self.settingsSummaryLabel.centerYAnchor constraintEqualToAnchor:titleLabel.centerYAnchor],
        [self.settingsSummaryLabel.widthAnchor constraintEqualToConstant:170.0],
        [self.settingsSearchField.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:24.0],
        [self.settingsSearchField.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-24.0],
        [self.settingsSearchField.topAnchor constraintEqualToAnchor:subtitleLabel.bottomAnchor constant:8.0],
        [self.settingsSearchField.heightAnchor constraintEqualToConstant:36.0],
        [settingsScrollView.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:20.0],
        [settingsScrollView.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-20.0],
        [settingsScrollView.topAnchor constraintEqualToAnchor:self.settingsSearchField.bottomAnchor constant:14.0],
        [settingsScrollView.bottomAnchor constraintEqualToAnchor:showAllButton.topAnchor constant:-18.0],
        [showAllButton.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:24.0],
        [showAllButton.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor constant:-22.0],
        [doneButton.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-24.0],
        [doneButton.centerYAnchor constraintEqualToAnchor:showAllButton.centerYAnchor],
        [doneButton.widthAnchor constraintEqualToConstant:86.0]
    ]];
}

#pragma mark Discovery

- (void)startDiscoveringApplications {
    if (self.discoveryInProgress) {
        self.needsFullApplicationScan = YES;
        return;
    }
    self.discoveryInProgress = YES;
    self.needsFullApplicationScan = NO;
    [self.pendingApplicationPaths removeAllObjects];
    self.lastFullApplicationScan = NSDate.timeIntervalSinceReferenceDate;
    NSDictionary<NSString *, LauncherApplication *> *known = self.applicationsByPath;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        AppDelegate *strongSelf = weakSelf;
        if (strongSelf == nil) return;
        NSDictionary *applications = LauncherReadApplications([strongSelf applicationURLs], known);
        NSArray *sorted = LauncherSortedApplications(applications);
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf finishApplicationDiscovery:sorted];
        });
    });
}

- (void)recordApplicationPaths:(NSArray<NSString *> *)paths {
    if (self.pendingApplicationPaths == nil) self.pendingApplicationPaths = [NSMutableSet set];
    for (NSString *path in paths) {
        NSString *applicationPath = LauncherApplicationPath(path, [self applicationSearchRoots]);
        if (applicationPath != nil) [self.pendingApplicationPaths addObject:applicationPath];
    }
    [self scheduleApplicationRefresh];
}

- (void)refreshApplicationsIfNeeded {
    if (self.discoveryInProgress) return;
    // Recover if the filesystem monitor could not start, without rescanning on every reopen.
    if (self.applicationEventStream == NULL && NSDate.timeIntervalSinceReferenceDate - self.lastFullApplicationScan > 60.0) {
        self.needsFullApplicationScan = YES;
    }
    if (!self.finishedLoading || self.needsFullApplicationScan) {
        [self startDiscoveringApplications];
        return;
    }
    if (self.pendingApplicationPaths.count == 0) return;
    NSArray<NSString *> *paths = self.pendingApplicationPaths.allObjects;
    [self.pendingApplicationPaths removeAllObjects];
    self.discoveryInProgress = YES;
    NSDictionary<NSString *, LauncherApplication *> *known = self.applicationsByPath;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSMutableDictionary *applications = [known mutableCopy];
        for (NSString *path in paths) {
            @autoreleasepool {
                LauncherApplication *application = LauncherReadApplication([NSURL fileURLWithPath:path], known[path]);
                if (application != nil) applications[path] = application;
                else [applications removeObjectForKey:path];
            }
        }
        NSArray *sorted = LauncherSortedApplications(applications);
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf finishApplicationDiscovery:sorted];
        });
    });
}

- (void)finishApplicationDiscovery:(NSArray<LauncherApplication *> *)applications {
    BOOL changed = ![self.allApplications isEqualToArray:applications];
    if (changed) [self mergeDiscoveredApplications:applications placeholderIcon:LauncherPlaceholderIcon()];
    if (self.hiddenApplicationPaths.count > 0) [self migrateHiddenApplicationPaths];
    self.finishedLoading = YES;
    self.discoveryInProgress = NO;
    self.settingsButton.enabled = YES;
    if (self.window.isVisible && changed) {
        self.messageLabel.hidden = YES;
        if (!self.settingsBackdrop.hidden) {
            [self updateSettingsSearch];
            [self updateSettingsSummary];
        }
        [self applyLauncherFilterPreservingSelection:YES];
    }
    [self scheduleApplicationRefresh];
}

- (void)mergeDiscoveredApplications:(NSArray<LauncherApplication *> *)applications placeholderIcon:(NSImage *)placeholderIcon {
    NSMutableDictionary<NSString *, LauncherApplication *> *applicationsByPath = [NSMutableDictionary dictionary];
    for (LauncherApplication *application in applications) {
        LauncherApplication *cached = self.applicationsByPath[application.URL.path];
        NSImage *cachedIcon = cached.icon;
        BOOL sameRevision = LauncherSameIconRevision(application, cached);
        BOOL failed = cached.iconLoadFailed && sameRevision;
        BOOL loaded = cached.iconLoaded && sameRevision && (cachedIcon != nil || failed);
        application.icon = cachedIcon ?: placeholderIcon;
        application.iconLoaded = loaded;
        application.iconLoadFailed = failed;
        application.iconPixelSize = cached.iconPixelSize;
        applicationsByPath[application.URL.path] = application;
    }
    self.applicationsByPath = applicationsByPath;
    self.allApplications = applications;
}

#pragma mark Icons

- (NSUInteger)desiredIconPixelSize {
    BOOL showingSettings = self.settingsBackdrop != nil && !self.settingsBackdrop.hidden;
    CGFloat points = showingSettings ? LauncherSettingsIconSize : LauncherMetricsForGrid(self.compactGrid).iconSize;
    return (NSUInteger)ceil(points * MAX(1.0, self.window.backingScaleFactor));
}

- (void)prepareIconCache {
    if (self.iconCache != nil) return;
    self.iconCache = [[NSCache alloc] init];
    self.iconCache.name = @"com.leon.maclauncher.icons";
    self.iconCache.totalCostLimit = LauncherIconCacheBytes;
    self.iconCache.countLimit = 256;
}

- (NSArray *)iconCacheKeyForApplication:(LauncherApplication *)application pixelSize:(NSUInteger)pixels {
    return @[application.URL.path, application.iconRevision ?: @{}, @(pixels)];
}

- (BOOL)applicationNeedsIcon:(LauncherApplication *)application pixelSize:(NSUInteger)pixels {
    if (application.iconLoadFailed) return NO;
    if (application.iconLoaded && application.icon != nil && application.iconPixelSize >= pixels) return NO;
    NSImage *cached = [self.iconCache objectForKey:[self iconCacheKeyForApplication:application pixelSize:pixels]];
    if (cached == nil) return YES;
    application.icon = cached;
    application.iconPixelSize = pixels;
    application.iconLoaded = YES;
    return NO;
}

- (NSArray<LauncherApplication *> *)visibleIconApplications {
    if (!self.window.isVisible || self.isDismissing) return @[];
    NSMutableArray<LauncherApplication *> *visible = [NSMutableArray array];
    if (self.settingsBackdrop != nil && !self.settingsBackdrop.hidden) {
        NSRange rows = [self.settingsTableView rowsInRect:self.settingsTableView.visibleRect];
        if (rows.location != NSNotFound && NSMaxRange(rows) <= self.settingsApplications.count) {
            [visible addObjectsFromArray:[self.settingsApplications subarrayWithRange:rows]];
        }
    } else {
        [visible addObjectsFromArray:self.pageApplications ?: @[]];
    }
    NSMutableArray<LauncherApplication *> *current = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (LauncherApplication *application in visible) {
        NSString *path = application.URL.path;
        LauncherApplication *latest = self.applicationsByPath[path];
        if (latest == nil || [seen containsObject:path]) continue;
        [seen addObject:path];
        [current addObject:latest];
    }
    return current;
}

- (void)cancelIconRequests {
    self.iconRequestGeneration += 1;
    self.iconViewportKey = nil;
    [self.pendingIconApplications removeAllObjects];
}

- (void)loadIconsForApplications:(NSArray<LauncherApplication *> *)applications {
    (void)applications; // The viewport, rather than an old caller's models, owns the request list.
    [self prepareIconCache];
    if (self.loadingIconPaths == nil) self.loadingIconPaths = [NSMutableSet set];
    NSArray<LauncherApplication *> *visible = [self visibleIconApplications];
    NSUInteger pixels = [self desiredIconPixelSize];
    NSMutableArray *key = [NSMutableArray arrayWithCapacity:visible.count];
    for (LauncherApplication *application in visible) {
        [key addObject:[self iconCacheKeyForApplication:application pixelSize:pixels]];
    }
    if (![self.iconViewportKey isEqual:key]) {
        self.iconViewportKey = key;
        self.iconRequestGeneration += 1;
    }
    self.pendingIconApplications = [NSMutableDictionary dictionary];
    BOOL restored = NO;
    for (LauncherApplication *application in visible) {
        NSImage *previous = application.icon;
        BOOL needsIcon = [self applicationNeedsIcon:application pixelSize:pixels];
        restored |= previous != application.icon;
        if (needsIcon && ![self.loadingIconPaths containsObject:application.URL.path]) {
            self.pendingIconApplications[application.URL.path] = application;
        }
    }
    if (restored && self.window.isVisible && !self.isDismissing) [self refreshVisibleApplicationIcons];
    if (self.iconWorkerBusy || self.iconLoadScheduled || self.pendingIconApplications.count == 0) return;
    self.iconLoadScheduled = YES;
    __weak typeof(self) weakSelf = self;
    // Coalesce this turn's table rows, then choose a fresh viewport before each small batch.
    dispatch_async(dispatch_get_main_queue(), ^{
        AppDelegate *owner = weakSelf;
        if (owner == nil) return;
        owner.iconLoadScheduled = NO;
        NSMutableArray<LauncherApplication *> *batch = [NSMutableArray array];
        NSUInteger batchPixels = [owner desiredIconPixelSize];
        for (LauncherApplication *application in [owner visibleIconApplications]) {
            if ([owner applicationNeedsIcon:application pixelSize:batchPixels]) {
                [batch addObject:application];
                if (batch.count == LauncherIconBatchSize) break;
            }
        }
        if (batch.count == 0) return;
        owner.iconWorkerBusy = YES;
        NSUInteger generation = owner.iconRequestGeneration;
        for (LauncherApplication *application in batch) {
            [owner.loadingIconPaths addObject:application.URL.path];
            [owner.pendingIconApplications removeObjectForKey:application.URL.path];
        }
        dispatch_async(owner.iconQueue ?: dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            @autoreleasepool {
                NSMutableArray<LauncherApplication *> *completed = [NSMutableArray array];
                NSMutableArray *icons = [NSMutableArray array];
                for (LauncherApplication *application in batch) {
                    if (weakSelf == nil || weakSelf.iconRequestGeneration != generation) break;
                    NSImage *icon = [weakSelf readIconForApplication:application pixelSize:batchPixels];
                    [completed addObject:application];
                    [icons addObject:icon ?: (NSImage *)NSNull.null];
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    AppDelegate *current = weakSelf;
                    if (current == nil) return;
                    current.iconWorkerBusy = NO;
                    for (LauncherApplication *application in batch) [current.loadingIconPaths removeObject:application.URL.path];
                    for (NSUInteger index = 0; index < completed.count; index++) {
                        id icon = icons[index];
                        [current acceptLoadedIcon:icon == NSNull.null ? nil : icon forApplication:completed[index] pixelSize:batchPixels];
                    }
                    if (current.window.isVisible && !current.isDismissing) [current refreshVisibleApplicationIcons];
                    [current loadIconsForApplications:@[]];
                });
            }
        });
    });
}

- (NSImage *)readIconForApplication:(LauncherApplication *)application pixelSize:(NSUInteger)pixels {
    NSImage *source = [[NSWorkspace.sharedWorkspace iconForFile:application.URL.path] copy];
    return LauncherRasterizedIcon(source, pixels);
}

- (BOOL)acceptLoadedIcon:(NSImage *)icon forApplication:(LauncherApplication *)application pixelSize:(NSUInteger)pixels {
    LauncherApplication *current = self.applicationsByPath[application.URL.path];
    if (!LauncherSameIconRevision(current, application)) return NO;
    [self prepareIconCache];
    if (icon == nil && current.iconLoaded && current.icon != nil && current.iconPixelSize >= pixels) return YES;
    if (icon != nil) {
        [self.iconCache setObject:icon forKey:[self iconCacheKeyForApplication:current pixelSize:pixels]
            cost:pixels * pixels * 4];
        if (current.icon == nil || !current.iconLoaded || current.iconPixelSize <= pixels) {
            current.icon = icon;
            current.iconPixelSize = pixels;
        }
    }
    current.iconLoadFailed = icon == nil;
    current.iconLoaded = YES;
    return YES;
}

- (void)refreshVisibleApplicationIcons {
    for (LauncherCollectionItem *item in self.collectionView.visibleItems) {
        NSIndexPath *indexPath = [self.collectionView indexPathForItem:item];
        if (indexPath != nil && (NSUInteger)indexPath.item < self.pageApplications.count) {
            NSString *path = self.pageApplications[indexPath.item].URL.path;
            NSImage *image = self.applicationsByPath[path].icon ?: LauncherPlaceholderIcon();
            if (item.iconView.image != image) item.iconView.image = image;
        }
    }
    if (!self.settingsBackdrop.hidden) {
        [self.settingsTableView enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *rowView, NSInteger row) {
            (void)rowView;
            if (row < 0 || (NSUInteger)row >= self.settingsApplications.count) return;
            LauncherSettingsCellView *cell = [self.settingsTableView viewAtColumn:0 row:row makeIfNecessary:NO];
            LauncherApplication *application = self.settingsApplications[row];
            NSImage *image = self.applicationsByPath[application.URL.path].icon ?: LauncherPlaceholderIcon();
            if (cell.appIconView.image != image) cell.appIconView.image = image;
        }];
    }
}

- (NSArray<NSURL *> *)applicationURLs {
    NSFileManager *fileManager = NSFileManager.defaultManager;
    NSArray<NSURL *> *roots = [self applicationSearchRoots];
    NSMutableArray<NSURL *> *foundApplications = [NSMutableArray array];
    NSMutableSet<NSString *> *seenPaths = [NSMutableSet set];
    NSMutableSet *seenResourceIdentifiers = [NSMutableSet set];

    for (NSURL *root in roots) {
        BOOL isDirectory = NO;
        if (![fileManager fileExistsAtPath:root.path isDirectory:&isDirectory] || !isDirectory) continue;
        NSDirectoryEnumerator<NSURL *> *enumerator = [fileManager
            enumeratorAtURL:root
            includingPropertiesForKeys:@[NSURLIsDirectoryKey, NSURLFileResourceIdentifierKey]
            options:NSDirectoryEnumerationSkipsHiddenFiles | NSDirectoryEnumerationSkipsPackageDescendants
            errorHandler:^BOOL(NSURL *url, NSError *error) {
                (void)url;
                (void)error;
                return YES;
            }];
        for (NSURL *URL in enumerator) {
            if (![URL.pathExtension.lowercaseString isEqualToString:@"app"]) continue;
            NSNumber *isAppDirectory = nil;
            [URL getResourceValue:&isAppDirectory forKey:NSURLIsDirectoryKey error:nil];
            if (!isAppDirectory.boolValue) continue;
            [enumerator skipDescendants];

            NSURL *standardURL = URL.URLByResolvingSymlinksInPath.standardizedURL;
            if ([seenPaths containsObject:standardURL.path]) continue;
            NSDictionary *resourceValues = [standardURL resourceValuesForKeys:@[NSURLFileResourceIdentifierKey] error:nil];
            id resourceIdentifier = resourceValues[NSURLFileResourceIdentifierKey];
            if (resourceIdentifier != nil && [seenResourceIdentifiers containsObject:resourceIdentifier]) continue;
            [seenPaths addObject:standardURL.path];
            if (resourceIdentifier != nil) [seenResourceIdentifiers addObject:resourceIdentifier];
            [foundApplications addObject:standardURL];
        }
    }
    return foundApplications;
}

- (NSArray<NSURL *> *)applicationSearchRoots {
    return @[
        [NSURL fileURLWithPath:@"/Applications" isDirectory:YES],
        [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@"Applications"] isDirectory:YES],
        [NSURL fileURLWithPath:@"/System/Applications" isDirectory:YES]
    ];
}

- (void)startApplicationMonitoring {
    // FSEvents already reports the application directories. A live Spotlight query
    // would keep indexing the same folders for the whole time the app is open.
    NSMutableArray<NSString *> *watchPaths = [NSMutableArray array];
    for (NSURL *root in [self applicationSearchRoots]) {
        NSString *path = root.path;
        if (![NSFileManager.defaultManager fileExistsAtPath:path]) path = path.stringByDeletingLastPathComponent;
        if (![watchPaths containsObject:path]) [watchPaths addObject:path];
    }
    FSEventStreamContext context = {0, (__bridge void *)self, NULL, NULL, NULL};
    self.applicationEventStream = FSEventStreamCreate(NULL, LauncherApplicationFilesChanged, &context,
        (__bridge CFArrayRef)watchPaths, kFSEventStreamEventIdSinceNow, 1.0,
        kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot);
    if (self.applicationEventStream != NULL) {
        FSEventStreamSetDispatchQueue(self.applicationEventStream, dispatch_get_main_queue());
        if (!FSEventStreamStart(self.applicationEventStream)) {
            FSEventStreamInvalidate(self.applicationEventStream);
            FSEventStreamRelease(self.applicationEventStream);
            self.applicationEventStream = NULL;
        }
    }
}

- (void)scheduleApplicationRefresh {
    if (self.discoveryRefreshScheduled || self.discoveryInProgress || !self.window.isVisible
        || (!self.needsFullApplicationScan && self.pendingApplicationPaths.count == 0)) return;
    self.discoveryRefreshScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        AppDelegate *strongSelf = weakSelf;
        if (strongSelf == nil) return;
        strongSelf.discoveryRefreshScheduled = NO;
        if (strongSelf.window.isVisible) [strongSelf refreshApplicationsIfNeeded];
    });
}

- (void)openSettings:(id)sender {
    if (!self.finishedLoading) return;
    self.trackpadOffset = NSZeroPoint;
    self.trackpadPageTurned = NO;
    self.settingsSearchField.stringValue = @"";
    self.settingsApplications = self.allApplications;
    [self.settingsTableView reloadData];
    [self updateSettingsSummary];
    self.settingsBackdrop.hidden = NO;
    [self loadIconsForApplications:self.settingsApplications];
    [self.window makeFirstResponder:self.settingsSearchField];
}

- (void)closeSettings:(id)sender {
    self.settingsBackdrop.hidden = YES;
    self.settingsSearchField.stringValue = @"";
    [self applyLauncherFilterPreservingSelection:YES];
    [self.window makeFirstResponder:self.searchField];
}

- (BOOL)configureGlobalHotKey:(NSInteger)choice {
    if (choice < 0 || (NSUInteger)choice >= LauncherHotKeyCount) choice = 0;
    OSStatus status = noErr;
    if (choice != self.hotKeyChoice) {
        EventTargetRef target = GetApplicationEventTarget();
        EventHotKeyRef registration = NULL;
        if (choice != 0 && self.hotKeyHandler == NULL) {
            EventTypeSpec shortcutEvent = {kEventClassKeyboard, kEventHotKeyReleased};
            EventHandlerRef handler = NULL;
            status = InstallEventHandler(target, LauncherHandleHotKey, 1, &shortcutEvent, (__bridge void *)self, &handler);
            if (status == noErr) self.hotKeyHandler = handler;
        }
        if (choice != 0 && status == noErr) {
            EventHotKeyID identifier = {LauncherHotKeySignature, (UInt32)choice};
            status = RegisterEventHotKey(LauncherHotKeys[choice].keyCode, LauncherHotKeys[choice].modifiers,
                identifier, target, kEventHotKeyExclusive, &registration);
        }
        if (status == noErr) {
            if (self.hotKeyRegistration != NULL) UnregisterEventHotKey(self.hotKeyRegistration);
            self.hotKeyRegistration = registration;
            self.hotKeyChoice = choice;
        }
        if (self.hotKeyRegistration == NULL && self.hotKeyHandler != NULL) {
            RemoveEventHandler(self.hotKeyHandler);
            self.hotKeyHandler = NULL;
        }
    }
    [self.hotKeyPopup selectItemAtIndex:self.hotKeyChoice];
    self.hotKeyStatusLabel.stringValue = status == noErr ? @"" : @"该快捷键不可用，请换一个";
    return status == noErr;
}

- (void)globalHotKeySelectionChanged:(NSPopUpButton *)sender {
    if ([self configureGlobalHotKey:sender.indexOfSelectedItem]) {
        [NSUserDefaults.standardUserDefaults setInteger:self.hotKeyChoice forKey:LauncherGlobalHotKeyDefaultsKey];
    }
}

- (void)showAllApplications:(id)sender {
    [self.hiddenApplicationPaths removeAllObjects];
    [self.hiddenApplicationBundleIdentifiers removeAllObjects];
    [self persistHiddenApplications];
    [self.settingsTableView reloadData];
    [self updateSettingsSummary];
}

- (void)settingsCheckboxChanged:(NSButton *)sender {
    NSInteger row = sender.tag;
    if (row < 0 || (NSUInteger)row >= self.settingsApplications.count) return;
    LauncherApplication *application = self.settingsApplications[row];
    if (sender.state == NSControlStateValueOn) {
        if (application.bundleIdentifier.length > 0) {
            [self.hiddenApplicationBundleIdentifiers addObject:application.bundleIdentifier];
        } else if (application.URL.path.length > 0) {
            [self.hiddenApplicationPaths addObject:application.URL.path];
        }
    } else {
        [self.hiddenApplicationPaths removeObject:application.URL.path];
        if (application.bundleIdentifier.length > 0) {
            [self.hiddenApplicationBundleIdentifiers removeObject:application.bundleIdentifier];
        }
    }
    [self persistHiddenApplications];
    [self updateSettingsSummary];
}

- (void)persistHiddenApplications {
    [NSUserDefaults.standardUserDefaults setObject:self.hiddenApplicationPaths.allObjects forKey:@"HiddenApplicationPaths"];
    [NSUserDefaults.standardUserDefaults setObject:self.hiddenApplicationBundleIdentifiers.allObjects forKey:@"HiddenApplicationBundleIdentifiers"];
}

- (void)persistApplicationOrder {
    // Logic tests run as a bare executable. Skip defaults so they cannot write the global domain.
    if (NSBundle.mainBundle.bundleIdentifier.length == 0) return;
    if (self.applicationOrder.count == 0) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:LauncherApplicationOrderDefaultsKey];
    } else {
        [NSUserDefaults.standardUserDefaults setObject:self.applicationOrder forKey:LauncherApplicationOrderDefaultsKey];
    }
}

- (BOOL)isApplicationHidden:(LauncherApplication *)application {
    if (application.bundleIdentifier.length > 0
        && [self.hiddenApplicationBundleIdentifiers containsObject:application.bundleIdentifier]) {
        return YES;
    }
    return application.URL.path.length > 0
        && [self.hiddenApplicationPaths containsObject:application.URL.path];
}

- (void)migrateHiddenApplicationPaths {
    NSMutableSet<NSString *> *existingPaths = [NSMutableSet set];
    for (NSString *path in self.hiddenApplicationPaths.copy) {
        if ([[NSFileManager defaultManager] fileExistsAtPath:path]) {
            [existingPaths addObject:path];
        }
    }
    self.hiddenApplicationPaths = existingPaths;

    for (LauncherApplication *application in self.allApplications) {
        if (application.bundleIdentifier.length > 0
            && [self.hiddenApplicationPaths containsObject:application.URL.path]) {
            [self.hiddenApplicationBundleIdentifiers addObject:application.bundleIdentifier];
            [self.hiddenApplicationPaths removeObject:application.URL.path];
        }
    }
    [self persistHiddenApplications];
}

- (void)updateSettingsSummary {
    NSUInteger hiddenCount = 0;
    for (LauncherApplication *application in self.allApplications) {
        if ([self isApplicationHidden:application]) hiddenCount += 1;
    }
    if (self.allApplications == nil) {
        hiddenCount = self.hiddenApplicationPaths.count + self.hiddenApplicationBundleIdentifiers.count;
    }
    self.settingsSummaryLabel.stringValue = [NSString stringWithFormat:@"已屏蔽 %lu 个应用", (unsigned long)hiddenCount];
}

- (void)updateSettingsSearch {
    self.settingsApplications = LauncherRankedApplications(self.allApplications, self.settingsSearchField.stringValue);
    [self.settingsTableView reloadData];
}

- (void)applyLauncherFilter {
    [self applyLauncherFilterPreservingSelection:NO];
}

- (void)applyLauncherFilterPreservingSelection:(BOOL)preserveSelection {
    NSString *selectedPath = nil;
    if (preserveSelection && self.selectedApplicationIndex >= 0
        && (NSUInteger)self.selectedApplicationIndex < self.filteredApplications.count) {
        selectedPath = self.filteredApplications[self.selectedApplicationIndex].URL.path;
    }
    NSInteger page = preserveSelection ? self.currentPage : 0;
    NSPredicate *predicate = [NSPredicate predicateWithBlock:^BOOL(LauncherApplication *application, NSDictionary *bindings) {
        (void)bindings;
        return ![self isApplicationHidden:application];
    }];
    NSArray<LauncherApplication *> *visible = [self.allApplications filteredArrayUsingPredicate:predicate];
    if (self.applicationOrder.count > 0) visible = LauncherApplicationsInOrder(visible, self.applicationOrder);
    NSString *query = LauncherNormalizedSearch(self.searchField.stringValue);
    self.filteredApplications = LauncherRankedApplications(visible, query);
    self.selectedApplicationIndex = query.length > 0 && self.filteredApplications.count > 0 ? 0 : -1;
    if (selectedPath != nil) {
        NSUInteger index = [self.filteredApplications indexOfObjectPassingTest:^BOOL(LauncherApplication *application, NSUInteger idx, BOOL *stop) {
            (void)idx;
            (void)stop;
            return [application.URL.path isEqualToString:selectedPath];
        }];
        if (index != NSNotFound) {
            self.selectedApplicationIndex = (NSInteger)index;
            page = self.selectedApplicationIndex / self.itemsPerPage;
        }
    }
    [self showPage:page];
}

- (void)controlTextDidChange:(NSNotification *)notification {
    if (notification.object == self.settingsSearchField) {
        [self updateSettingsSearch];
        return;
    }
    [self applyLauncherFilter];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)commandSelector {
    BOOL isNewline = commandSelector == @selector(insertNewline:)
        || commandSelector == @selector(insertLineBreak:);
    if (control == self.searchField && isNewline && !textView.hasMarkedText) {
        [self launchSelectedApplication];
        return YES;
    }
    return NO;
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    return self.settingsApplications.count;
}

- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
    LauncherSettingsCellView *cell = [tableView makeViewWithIdentifier:SettingsCellIdentifier owner:self];
    if (cell == nil) {
        cell = [[LauncherSettingsCellView alloc] initWithFrame:NSMakeRect(0, 0, tableView.bounds.size.width, 54.0)];
    }
    LauncherApplication *application = self.settingsApplications[row];
    BOOL blocked = [self isApplicationHidden:application];
    [self loadIconsForApplications:@[application]];
    [cell configureWithApplication:application blocked:blocked];
    cell.blockedCheckbox.target = self;
    cell.blockedCheckbox.action = @selector(settingsCheckboxChanged:);
    cell.blockedCheckbox.tag = row;
    return cell;
}

- (void)cancelPageTransition {
    self.pageTransitionGeneration += 1;
    [self.collectionView.layer removeAnimationForKey:@"launcherPageSlide"];
    self.collectionView.layer.transform = CATransform3DIdentity;
    if (self.outgoingCollectionView != nil) {
        [self.outgoingCollectionView.layer removeAnimationForKey:@"launcherPageSlide"];
        [self.outgoingCollectionView removeFromSuperview];
        self.outgoingCollectionView.layer.transform = CATransform3DIdentity;
        self.spareCollectionView = self.outgoingCollectionView;
        self.outgoingCollectionView = nil;
    }
    self.pageTransitionInProgress = NO;
    self.pendingPage = -1;
}

#pragma mark Pages

- (void)showPage:(NSInteger)page {
    [self showPage:page animated:NO];
}

- (void)animatePageTransitionInDirection:(NSInteger)direction outgoing:(LauncherPageCollectionView *)outgoing {
    [self.collectionView layoutSubtreeIfNeeded];
    self.pageTransitionInProgress = YES;
    NSUInteger generation = self.pageTransitionGeneration;
    CGFloat distance = self.pageContainer.bounds.size.width + LauncherMetricsForGrid(self.compactGrid).columnSpacing;
    CATransform3D incomingStart = CATransform3DMakeTranslation(direction * distance, 0.0, 0.0);
    CATransform3D outgoingEnd = CATransform3DMakeTranslation(-direction * distance, 0.0, 0.0);
    CABasicAnimation *incomingAnimation = [CABasicAnimation animationWithKeyPath:@"transform"];
    incomingAnimation.fromValue = [NSValue valueWithCATransform3D:incomingStart];
    incomingAnimation.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
    incomingAnimation.duration = 0.32;
    incomingAnimation.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :0.72 :0.18 :1.0];
    CABasicAnimation *outgoingAnimation = [incomingAnimation copy];
    outgoingAnimation.fromValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
    outgoingAnimation.toValue = [NSValue valueWithCATransform3D:outgoingEnd];
    __weak typeof(self) weakSelf = self;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [CATransaction setCompletionBlock:^{
        dispatch_async(dispatch_get_main_queue(), ^{
            AppDelegate *owner = weakSelf;
            if (owner == nil || generation != owner.pageTransitionGeneration) return;
            NSInteger pending = owner.pendingPage;
            [owner cancelPageTransition];
            if (pending >= 0 && pending != owner.currentPage) [owner showPage:pending animated:YES];
        });
    }];
    self.collectionView.layer.transform = CATransform3DIdentity;
    outgoing.layer.transform = outgoingEnd;
    [self.collectionView.layer addAnimation:incomingAnimation forKey:@"launcherPageSlide"];
    [outgoing.layer addAnimation:outgoingAnimation forKey:@"launcherPageSlide"];
    [CATransaction commit];
}

- (void)showPage:(NSInteger)page animated:(BOOL)animated {
    NSInteger count = self.filteredApplications.count;
    NSInteger pageCount = LauncherPageCount(count, self.itemsPerPage);
    NSInteger target = pageCount == 0 ? 0 : MAX(0, MIN(pageCount - 1, page));
    if (animated && self.pageTransitionInProgress) {
        self.pendingPage = target;
        return;
    }
    NSInteger direction = target > self.currentPage ? 1 : (target < self.currentPage ? -1 : 0);
    BOOL animate = animated && direction != 0 && self.pageApplications.count > 0
        && self.collectionView.window != nil && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    [self cancelPageTransition];
    LauncherPageCollectionView *outgoing = nil;
    if (animate) {
        outgoing = self.collectionView;
        self.collectionView = self.spareCollectionView ?: [self makeCollectionView];
        self.spareCollectionView = nil;
        [self installCollectionView:self.collectionView];
        self.outgoingCollectionView = outgoing;
    }
    NSInteger start = target * MAX(1, self.itemsPerPage);
    NSArray<LauncherApplication *> *pageApplications = LauncherPageSlice(self.filteredApplications, target, self.itemsPerPage);
    BOOL pageChanged = ![pageApplications isEqualToArray:self.pageApplications];
    self.currentPage = target;
    self.pageApplications = pageApplications;
    self.collectionView.applications = pageApplications;
    [self loadIconsForApplications:pageApplications];
    NSInteger length = pageApplications.count;
    if (self.selectedApplicationIndex >= 0 && (self.selectedApplicationIndex < start || self.selectedApplicationIndex >= start + length)) {
        self.selectedApplicationIndex = length > 0 ? start : -1;
    }
    if (pageChanged) [self.collectionView reloadData];
    [self restoreCollectionSelection];
    [self.pageDots updateWithPageCount:pageCount currentPage:target];
    if (self.finishedLoading) {
        self.messageLabel.stringValue = count == 0 ? @"没有找到应用" : @"";
        self.messageLabel.hidden = count > 0;
    }
    if (animate) [self animatePageTransitionInDirection:direction outgoing:outgoing];
}

- (void)showAdjacentPage:(NSInteger)direction {
    NSInteger base = self.pageTransitionInProgress && self.pendingPage >= 0 ? self.pendingPage : self.currentPage;
    NSInteger nextPage = base + direction;
    NSInteger pages = LauncherPageCount(self.filteredApplications.count, self.itemsPerPage);
    if (nextPage < 0 || nextPage >= pages) return;
    [self showPage:nextPage animated:YES];
}

- (NSArray<LauncherApplication *> *)applicationsForCollectionView:(NSCollectionView *)collectionView {
    // Pages store their own array. The logic-test stub answers the same selector.
    return ((LauncherPageCollectionView *)collectionView).applications;
}

- (NSInteger)collectionView:(NSCollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    (void)section;
    return [self applicationsForCollectionView:collectionView].count;
}

- (NSCollectionViewItem *)collectionView:(NSCollectionView *)collectionView itemForRepresentedObjectAtIndexPath:(NSIndexPath *)indexPath {
    LauncherCollectionItem *item = (LauncherCollectionItem *)[collectionView makeItemWithIdentifier:LauncherItemIdentifier forIndexPath:indexPath];
    [item updateIconSize:LauncherMetricsForGrid(self.compactGrid).iconSize];
    [item configureWithApplication:[self applicationsForCollectionView:collectionView][indexPath.item]];
    return item;
}

- (void)collectionView:(NSCollectionView *)collectionView didSelectItemsAtIndexPaths:(NSSet<NSIndexPath *> *)indexPaths {
    if (self.collectionView != nil && collectionView != self.collectionView) return;
    NSIndexPath *indexPath = indexPaths.anyObject;
    if (indexPath == nil || (NSUInteger)indexPath.item >= self.pageApplications.count) return;
    self.selectedApplicationIndex = self.currentPage * self.itemsPerPage + indexPath.item;
}

- (void)collectionView:(NSCollectionView *)collectionView didDeselectItemsAtIndexPaths:(NSSet<NSIndexPath *> *)indexPaths {
    (void)indexPaths;
    if (self.collectionView != nil && collectionView != self.collectionView) return;
    if (collectionView.selectionIndexPaths.count == 0) self.selectedApplicationIndex = -1;
}

- (void)restoreCollectionSelection {
    NSInteger localIndex = self.selectedApplicationIndex - self.currentPage * self.itemsPerPage;
    if (self.selectedApplicationIndex >= 0 && localIndex >= 0 && (NSUInteger)localIndex < self.pageApplications.count) {
        self.collectionView.selectionIndexPaths = [NSSet setWithObject:[NSIndexPath indexPathForItem:localIndex inSection:0]];
    } else {
        self.collectionView.selectionIndexPaths = [NSSet set];
    }
}

- (void)selectApplicationAtIndex:(NSInteger)index {
    if (index < 0 || (NSUInteger)index >= self.filteredApplications.count) return;
    self.selectedApplicationIndex = index;
    NSInteger page = index / self.itemsPerPage;
    if (page != self.currentPage) {
        [self showPage:page];
    } else {
        [self restoreCollectionSelection];
    }
}

- (void)moveSelectionInDirection:(LauncherMoveDirection)direction {
    if (self.pageTransitionInProgress) return;
    NSInteger next = LauncherMovedSelection(self.selectedApplicationIndex, direction, self.columns,
        (NSInteger)self.filteredApplications.count, self.currentPage * self.itemsPerPage);
    [self selectApplicationAtIndex:next];
}

- (void)launchSelectedApplication {
    if (self.launchInProgress || self.pageTransitionInProgress || self.pageApplications.count == 0) return;
    NSInteger index = self.selectedApplicationIndex;
    if (index < 0 || (NSUInteger)index >= self.filteredApplications.count) {
        index = self.currentPage * self.itemsPerPage;
    }
    [self selectApplicationAtIndex:index];
    [self launchApplication:self.filteredApplications[index]];
}

- (BOOL)canReorderApplications {
    if (self.pageTransitionInProgress || self.isDismissing) return NO;
    if (self.settingsBackdrop != nil && !self.settingsBackdrop.hidden) return NO;
    return LauncherNormalizedSearch(self.searchField.stringValue).length == 0;
}

- (id<NSPasteboardWriting>)collectionView:(NSCollectionView *)collectionView pasteboardWriterForItemAtIndexPath:(NSIndexPath *)indexPath {
    if (collectionView != self.collectionView || ![self canReorderApplications]) return nil;
    if (indexPath == nil || (NSUInteger)indexPath.item >= self.pageApplications.count) return nil;
    NSPasteboardItem *item = [[NSPasteboardItem alloc] init];
    [item setString:LauncherOrderKey(self.pageApplications[indexPath.item]) forType:LauncherReorderPasteboardType];
    return item;
}

- (void)collectionView:(NSCollectionView *)collectionView draggingSession:(NSDraggingSession *)session willBeginAtPoint:(NSPoint)screenPoint forItemsAtIndexPaths:(NSSet<NSIndexPath *> *)indexPaths {
    (void)session;
    (void)screenPoint;
    self.reorderDragActive = YES;
    [self.hoveredItemView setHovered:NO animated:NO];
    self.hoveredItemView = nil;
    NSIndexPath *indexPath = indexPaths.anyObject;
    if (collectionView == self.collectionView && indexPath != nil && (NSUInteger)indexPath.item < self.pageApplications.count) {
        self.reorderDragKey = LauncherOrderKey(self.pageApplications[indexPath.item]);
    }
    [collectionView setDraggingSourceOperationMask:NSDragOperationMove forLocal:YES];
}

- (void)clearDragHighlight {
    // Reset both inputs so a dropped icon returns to its normal size immediately.
    self.selectedApplicationIndex = -1;
    self.collectionView.selectionIndexPaths = [NSSet set];
    for (NSCollectionViewItem *item in self.collectionView.visibleItems) {
        if (item.isSelected) item.selected = NO;
        if ([item.view isKindOfClass:LauncherItemView.class]) {
            LauncherItemView *itemView = (LauncherItemView *)item.view;
            itemView.keyboardSelected = NO;
            [itemView setHovered:NO animated:NO];
        }
    }
    [self.hoveredItemView setHovered:NO animated:NO];
    self.hoveredItemView = nil;
}

- (void)collectionView:(NSCollectionView *)collectionView draggingSession:(NSDraggingSession *)session endedAtPoint:(NSPoint)screenPoint dragOperation:(NSDragOperation)operation {
    (void)collectionView;
    (void)session;
    (void)screenPoint;
    (void)operation;
    [self clearDragHighlight];
    // The click recognizer fires on this same mouse-up. Clear the flag next turn.
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        AppDelegate *owner = weakSelf;
        owner.reorderDragActive = NO;
        owner.reorderDragKey = nil;
    });
}

- (NSDragOperation)collectionView:(NSCollectionView *)collectionView validateDrop:(id<NSDraggingInfo>)draggingInfo proposedIndexPath:(NSIndexPath **)proposedDropIndexPath dropOperation:(NSCollectionViewDropOperation *)proposedDropOperation {
    (void)proposedDropIndexPath;
    if (collectionView != self.collectionView || ![self canReorderApplications]) return NSDragOperationNone;
    NSString *key = self.reorderDragKey;
    if (key.length == 0) key = [draggingInfo.draggingPasteboard stringForType:LauncherReorderPasteboardType];
    if (key.length == 0) return NSDragOperationNone;
    *proposedDropOperation = NSCollectionViewDropBefore;
    return NSDragOperationMove;
}

- (BOOL)reorderApplicationWithKey:(NSString *)key toDropGap:(NSInteger)dropGap {
    if (![self canReorderApplications] || key.length == 0) return NO;
    NSUInteger from = [self.filteredApplications indexOfObjectPassingTest:^BOOL(LauncherApplication *application, NSUInteger idx, BOOL *stop) {
        (void)idx;
        BOOL match = [LauncherOrderKey(application) isEqualToString:key];
        if (match) *stop = YES;
        return match;
    }];
    if (from == NSNotFound) return NO;
    NSInteger destination = LauncherDropIndex((NSInteger)from, dropGap, (NSInteger)self.filteredApplications.count);
    if (destination == NSNotFound) return NO;
    if (destination != (NSInteger)from) {
        self.applicationOrder = LauncherOrderAfterMove(self.filteredApplications, (NSInteger)from, destination, self.applicationOrder);
        [self persistApplicationOrder];
        self.selectedApplicationIndex = (NSInteger)from;
        [self applyLauncherFilterPreservingSelection:YES];
    } else {
        [self showPage:self.currentPage];
    }
    return YES;
}

- (BOOL)collectionView:(NSCollectionView *)collectionView acceptDrop:(id<NSDraggingInfo>)draggingInfo indexPath:(NSIndexPath *)indexPath dropOperation:(NSCollectionViewDropOperation)dropOperation {
    (void)dropOperation;
    if (collectionView != self.collectionView || indexPath == nil) return NO;
    NSString *key = self.reorderDragKey;
    if (key.length == 0) key = [draggingInfo.draggingPasteboard stringForType:LauncherReorderPasteboardType];
    return [self reorderApplicationWithKey:key toDropGap:self.currentPage * MAX(1, self.itemsPerPage) + indexPath.item];
}

- (void)activateClickedApplication:(NSClickGestureRecognizer *)recognizer {
    if (self.reorderDragActive) return;
    if (recognizer.view != self.collectionView) return;
    if (self.launchInProgress || self.pageTransitionInProgress || self.isDismissing || !self.settingsBackdrop.hidden) return;
    NSIndexPath *indexPath = [self.collectionView indexPathForItemAtPoint:[recognizer locationInView:self.collectionView]];
    if (indexPath == nil || (NSUInteger)indexPath.item >= self.pageApplications.count) return;
    LauncherApplication *application = self.pageApplications[indexPath.item];
    NSInteger index = self.currentPage * self.itemsPerPage + indexPath.item;
    [self selectApplicationAtIndex:index];
    LauncherCollectionItem *item = (LauncherCollectionItem *)[self.collectionView itemAtIndexPath:indexPath];
    [item.itemView animateClick];
    [self launchApplication:application];
}

- (void)launchApplication:(LauncherApplication *)application {
    if (application.URL == nil || self.launchInProgress || self.isDismissing) return;
    self.launchInProgress = YES;
    NSUInteger request = ++self.launchFeedbackToken;
    NSWorkspaceOpenConfiguration *configuration = NSWorkspaceOpenConfiguration.configuration;
    configuration.activates = YES;
    __weak typeof(self) weakSelf = self;
    [NSWorkspace.sharedWorkspace
        openApplicationAtURL:application.URL
        configuration:configuration
        completionHandler:^(NSRunningApplication *runningApplication, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                AppDelegate *strongSelf = weakSelf;
                if (strongSelf == nil || strongSelf.launchFeedbackToken != request) return;
                strongSelf.launchInProgress = NO;
                if (runningApplication != nil && error == nil) {
                    [strongSelf dismissLauncher];
                } else {
                    [strongSelf showLaunchFailureForApplication:application];
                }
            });
        }];
}

- (void)showLaunchFailureForApplication:(LauncherApplication *)application {
    self.launchFeedbackToken += 1;
    NSUInteger feedbackToken = self.launchFeedbackToken;
    self.messageLabel.stringValue = [NSString stringWithFormat:@"无法打开「%@」", application.name];
    self.messageLabel.hidden = NO;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        AppDelegate *strongSelf = weakSelf;
        if (strongSelf == nil || strongSelf.launchFeedbackToken != feedbackToken) return;
        [strongSelf applyLauncherFilterPreservingSelection:YES];
    });
}

#pragma mark Input

- (BOOL)hitView:(NSView *)hitView belongsToView:(NSView *)view {
    return hitView == view || [hitView isDescendantOf:view];
}

- (NSEvent *)handleKeyDown:(NSEvent *)event {
    if (event.window != self.window) return event;
    if (self.isDismissing) return nil;
    NSResponder *responder = self.window.firstResponder;
    BOOL composingText = [responder isKindOfClass:NSTextView.class] && [(NSTextView *)responder hasMarkedText];
    if (composingText && !(event.modifierFlags & NSEventModifierFlagCommand)) return event;
    if (event.keyCode == LauncherKeyEscape) {
        if (!self.settingsBackdrop.hidden) [self closeSettings:nil];
        else [self dismissLauncher];
        return nil;
    }
    NSString *characters = event.charactersIgnoringModifiers.lowercaseString;
    BOOL command = (event.modifierFlags & NSEventModifierFlagCommand) != 0;
    if (command && [characters isEqualToString:@"q"]) {
        [NSApp terminate:nil];
        return nil;
    }
    if (command && [characters isEqualToString:@"k"]) {
        [self.window makeFirstResponder:self.settingsBackdrop.hidden ? self.searchField : self.settingsSearchField];
        return nil;
    }
    if (!self.settingsBackdrop.hidden) return event;
    NSEventModifierFlags navigationModifiers = event.modifierFlags
        & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagShift);
    if (navigationModifiers == 0) {
        switch (event.keyCode) {
            case LauncherKeyLeftArrow: [self moveSelectionInDirection:LauncherMoveLeft]; return nil;
            case LauncherKeyRightArrow: [self moveSelectionInDirection:LauncherMoveRight]; return nil;
            case LauncherKeyDownArrow: [self moveSelectionInDirection:LauncherMoveDown]; return nil;
            case LauncherKeyUpArrow: [self moveSelectionInDirection:LauncherMoveUp]; return nil;
            case LauncherKeyReturn:
            case LauncherKeyKeypadEnter: [self launchSelectedApplication]; return nil;
        }
    }
    if (event.keyCode == LauncherKeyPageUp) {
        [self showAdjacentPage:-1];
        return nil;
    }
    if (event.keyCode == LauncherKeyPageDown) {
        [self showAdjacentPage:1];
        return nil;
    }
    return event;
}

- (NSEvent *)handleScrollWheel:(NSEvent *)event {
    static const NSTimeInterval wheelCooldown = 0.35;
    static const CGFloat trackpadThreshold = 70.0;
    if (event.window != self.window) return event;
    if (self.isDismissing) return nil;
    if (!self.settingsBackdrop.hidden) return event;
    if (event.momentumPhase != NSEventPhaseNone) return nil;

    NSEventPhase phase = event.phase;
    if (phase & (NSEventPhaseBegan | NSEventPhaseEnded | NSEventPhaseCancelled)) {
        self.trackpadOffset = NSZeroPoint;
        self.trackpadPageTurned = NO;
    }
    if (phase & (NSEventPhaseEnded | NSEventPhaseCancelled | NSEventPhaseMayBegin)) return nil;

    CGFloat horizontalDelta = event.scrollingDeltaX;
    CGFloat verticalDelta = event.scrollingDeltaY;
    if (!event.hasPreciseScrollingDeltas || phase == NSEventPhaseNone) {
        CGFloat delta = fabs(horizontalDelta) > fabs(verticalDelta) ? horizontalDelta : verticalDelta;
        if (fabs(delta) >= 0.01 && event.timestamp - self.lastWheelPageChange >= wheelCooldown) {
            [self showAdjacentPage:delta < 0 ? 1 : -1];
            self.lastWheelPageChange = event.timestamp;
        }
        return nil;
    }

    if (!self.trackpadPageTurned) {
        NSPoint offset = self.trackpadOffset;
        offset.x += horizontalDelta;
        offset.y += verticalDelta;
        self.trackpadOffset = offset;
        CGFloat delta = fabs(offset.x) > fabs(offset.y) ? offset.x : offset.y;
        if (fabs(delta) >= trackpadThreshold) {
            self.trackpadPageTurned = YES;
            [self showAdjacentPage:delta < 0 ? 1 : -1];
        }
    }
    return nil;
}

- (NSEvent *)handleBackgroundMouseDown:(NSEvent *)event {
    if (event.window != self.window) return event;
    if (self.isDismissing || self.pageTransitionInProgress) return nil;
    if (!self.settingsBackdrop.hidden) return event;

    NSView *contentView = self.window.contentView;
    NSPoint point = [contentView convertPoint:event.locationInWindow fromView:nil];
    NSView *hitView = [contentView hitTest:point];
    if ([self hitView:hitView belongsToView:self.searchPill]
        || [self hitView:hitView belongsToView:self.settingsButton]
        || [self hitView:hitView belongsToView:self.pageDots]) {
        return event;
    }
    for (NSCollectionViewItem *item in self.collectionView.visibleItems) {
        if ([self hitView:hitView belongsToView:item.view]) return event;
    }
    [self dismissLauncher];
    return nil;
}

- (void)installInputHandlers {
    __weak typeof(self) weakSelf = self;
    self.keyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
        AppDelegate *owner = weakSelf;
        return owner == nil ? event : [owner handleKeyDown:event];
    }];
    self.scrollMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskScrollWheel handler:^NSEvent *(NSEvent *event) {
        AppDelegate *owner = weakSelf;
        return owner == nil ? event : [owner handleScrollWheel:event];
    }];
    self.clickMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown handler:^NSEvent *(NSEvent *event) {
        AppDelegate *owner = weakSelf;
        return owner == nil ? event : [owner handleBackgroundMouseDown:event];
    }];
    self.hoverMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskMouseMoved handler:^NSEvent *(NSEvent *event) {
        AppDelegate *owner = weakSelf;
        if (owner != nil) [owner updateHoverForMouseEvent:event];
        return event;
    }];
}

- (void)updateHoverForMouseEvent:(NSEvent *)event {
    if (self.reorderDragActive) {
        [self.hoveredItemView setHovered:NO animated:NO];
        self.hoveredItemView = nil;
        return;
    }
    LauncherItemView *hoveredView = nil;
    if (event.window == self.window && !self.isDismissing && self.settingsBackdrop.hidden) {
        NSPoint point = [self.window.contentView convertPoint:event.locationInWindow fromView:nil];
        NSView *view = [self.window.contentView hitTest:point];
        while (view != nil && ![view isKindOfClass:LauncherItemView.class]) view = view.superview;
        if (view == nil) {
            NSPoint gridPoint = [self.collectionView convertPoint:event.locationInWindow fromView:nil];
            NSIndexPath *indexPath = [self.collectionView indexPathForItemAtPoint:gridPoint];
            if (indexPath != nil) view = [(LauncherCollectionItem *)[self.collectionView itemAtIndexPath:indexPath] itemView];
        }
        hoveredView = (LauncherItemView *)view;
    }
    if (hoveredView == self.hoveredItemView) {
        [hoveredView setHovered:YES animated:YES];
        return;
    }
    [self.hoveredItemView setHovered:NO animated:YES];
    self.hoveredItemView = hoveredView;
    [hoveredView setHovered:YES animated:YES];
}

- (void)dismissLauncher {
    if (self.isDismissing) return;
    self.launchInProgress = NO;
    self.launchFeedbackToken += 1;
    self.trackpadOffset = NSZeroPoint;
    self.trackpadPageTurned = NO;
    [self cancelPageTransition];
    self.isDismissing = YES;
    [self cancelIconRequests];
    __weak typeof(self) weakSelf = self;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration = 0.22;
        context.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
        self.window.animator.alphaValue = 0.0;
    } completionHandler:^{
        AppDelegate *strongSelf = weakSelf;
        [NSApp setPresentationOptions:NSApplicationPresentationDefault];
        [strongSelf.window orderOut:nil];
        strongSelf.window.alphaValue = 1.0;
        strongSelf.isDismissing = NO;
        [NSApp hide:nil];
        if (strongSelf.reopenAfterDismissal) {
            strongSelf.reopenAfterDismissal = NO;
            [strongSelf activateFromGlobalHotKey];
        }
    }];
}

- (void)windowWillClose:(NSNotification *)notification {
    [NSApp setPresentationOptions:NSApplicationPresentationDefault];
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    [self configureGlobalHotKey:0];
    if (self.applicationEventStream != NULL) {
        FSEventStreamStop(self.applicationEventStream);
        FSEventStreamInvalidate(self.applicationEventStream);
        FSEventStreamRelease(self.applicationEventStream);
        self.applicationEventStream = NULL;
    }
    [[NSWorkspace.sharedWorkspace notificationCenter] removeObserver:self];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (self.keyMonitor != nil) [NSEvent removeMonitor:self.keyMonitor];
    if (self.scrollMonitor != nil) [NSEvent removeMonitor:self.scrollMonitor];
    if (self.clickMonitor != nil) [NSEvent removeMonitor:self.clickMonitor];
    if (self.hoverMonitor != nil) [NSEvent removeMonitor:self.hoverMonitor];
}

@end

int main(int argc, const char *argv[]) {
    (void)argc;
    (void)argv;
    @autoreleasepool {
        NSApplication *application = NSApplication.sharedApplication;
        AppDelegate *delegate = [[AppDelegate alloc] init];
        application.delegate = delegate;
        [application setActivationPolicy:NSApplicationActivationPolicyRegular];
        [application run];
    }
    return 0;
}
