// CarPlay for ReMuzik.
//
// CarPlay can't host a web view, so this is a native scene built from Apple's templates. It owns
// no data and no player: it asks the Rust side (src/carplay.rs, `remuzik_cp_request`) for the same
// pages the web UI shows and sends taps back the same way. Now Playing is the system template,
// fed by MPNowPlayingInfoCenter, which media.rs already updates.
//
// Screens:
//   Home     Recently played, then one shelf per home section, as CPListImageRowItem (cards on iOS 26+)
//   Library  Liked Music / Recently played / Playlists / Albums / Artists, each with its own page
//   Browse   moods and genres: a preview shelf per group plus a full list behind it
//   Page     a playlist or album: Play, Shuffle, then its tracks (a tap plays from that track)
//   Playing  CPNowPlayingTemplate with shuffle, repeat and like, plus an Up Next list
//
// Typed search is not offered: CarPlay audio apps get voice only, through Siri.

#import <CarPlay/CarPlay.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

// Implemented in Rust (src/carplay.rs). The callback gets a NUL-terminated JSON string that is
// only valid for the duration of the call.
typedef void (*LMCallback)(void *ctx, const char *json);
extern void remuzik_cp_request(const char *kind, const char *arg, LMCallback cb, void *ctx);

typedef void (^LMJSONHandler)(id json);

static void LMTrampoline(void *ctx, const char *json) {
    LMJSONHandler handler = (LMJSONHandler)CFBridgingRelease(ctx);
    id parsed = nil;
    if (json) {
        NSData *data = [NSData dataWithBytes:json length:strlen(json)];
        parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    }
    dispatch_async(dispatch_get_main_queue(), ^{ handler(parsed); });
}

/// Ask Rust for `kind`; `handler` runs on the main queue with the parsed JSON (nil on failure).
static void LMRequest(NSString *kind, NSString *arg, LMJSONHandler handler) {
    void *ctx = (void *)CFBridgingRetain([handler copy]);
    remuzik_cp_request(kind.UTF8String, (arg ?: @"").UTF8String, LMTrampoline, ctx);
}

static NSString *LMString(id v) { return [v isKindOfClass:NSString.class] && [v length] ? v : nil; }
static NSDictionary *LMDict(id v) { return [v isKindOfClass:NSDictionary.class] ? v : nil; }
static NSArray *LMArray(id v) { return [v isKindOfClass:NSArray.class] ? v : @[]; }
static CPListSection *LMSection(NSArray *items) { return [[CPListSection alloc] initWithItems:items]; }
static CPListSection *LMSectionTitled(NSArray *items, NSString *header) {
    return [[CPListSection alloc] initWithItems:items header:header sectionIndexTitle:nil];
}
static BOOL LMFailed(id json) { return json == nil || LMDict(json)[@"error"] != nil; }

static NSString *LMJSON(NSDictionary *d) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

#pragma mark - Artwork

// Sizes are chosen to match the slot they fill. CarPlay stretches an image to its slot, so a square
// image in a portrait card came out squashed; each slot now gets an image of its own aspect, cropped
// from the centre (aspect-fill) rather than scaled.
static const CGSize LMCardSize   = {300, 400}; // portrait home card, iOS 26+
static const CGSize LMSquareSize = {240, 240}; // image-row cell before iOS 26, mood tiles
static const CGSize LMRowSize    = {160, 160}; // list row artwork

static UIGraphicsImageRendererFormat *LMFormat(void) {
    UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat preferredFormat];
    f.scale = 1; // the size above is already in pixels; the screen scale would triple it
    return f;
}

static UIColor *LMColor(CGFloat hue, CGFloat sat, CGFloat bri) {
    return [UIColor colorWithHue:fmod(hue, 1) saturation:sat brightness:bri alpha:1];
}

/// A tile in a deterministic colour for `seed`, drawn while the real artwork loads (and kept if it
/// never does), so a row is never blank. `label`, when given, is set on it (mood tiles).
static UIImage *LMPlaceholder(NSString *seed, CGSize size, NSString *label) {
    CGFloat hue = (seed.hash % 360) / 360.0;
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:size format:LMFormat()];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        NSArray *colors = @[(id)LMColor(hue, 0.70, 0.92).CGColor,
                            (id)LMColor(hue + 0.10, 0.85, 0.34).CGColor];
        CGGradientRef g = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)colors, NULL);
        CGContextDrawLinearGradient(ctx.CGContext, g, CGPointZero, CGPointMake(size.width, size.height), 0);
        CGGradientRelease(g);
        CGColorSpaceRelease(cs);
        if (label.length) {
            NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
            p.alignment = NSTextAlignmentCenter;
            p.lineBreakMode = NSLineBreakByWordWrapping;
            CGFloat edge = MIN(size.width, size.height);
            CGFloat pad = edge * 0.1;
            NSDictionary *attrs = @{
                NSFontAttributeName: [UIFont systemFontOfSize:edge * 0.15 weight:UIFontWeightHeavy],
                NSForegroundColorAttributeName: UIColor.whiteColor,
                NSParagraphStyleAttributeName: p,
            };
            CGRect box = CGRectInset((CGRect){CGPointZero, size}, pad, pad);
            CGRect used = [label boundingRectWithSize:box.size
                                              options:NSStringDrawingUsesLineFragmentOrigin
                                           attributes:attrs context:nil];
            box.origin.y += MAX(0, (box.size.height - used.size.height) / 2);
            [label drawInRect:box withAttributes:attrs];
        }
    }];
}

/// Aspect-fill `image` into `size`: YouTube covers are square but a video thumbnail is 16:9, and
/// either has to fill a portrait card without being stretched.
static UIImage *LMFit(UIImage *image, CGSize size) {
    if (image.size.width <= 0 || image.size.height <= 0) return image;
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:size format:LMFormat()];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextSetInterpolationQuality(ctx.CGContext, kCGInterpolationHigh);
        CGFloat s = MAX(size.width / image.size.width, size.height / image.size.height);
        CGSize d = CGSizeMake(image.size.width * s, image.size.height * s);
        [image drawInRect:CGRectMake((size.width - d.width) / 2, (size.height - d.height) / 2, d.width, d.height)];
    }];
}

static NSCache<NSString *, UIImage *> *LMImageCache(void) {
    static NSCache *c; static dispatch_once_t once;
    dispatch_once(&once, ^{
        c = [NSCache new];
        c.countLimit = 300;
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidReceiveMemoryWarningNotification
                                                        object:nil queue:nil
                                                    usingBlock:^(NSNotification *n) { [c removeAllObjects]; }];
    });
    return c;
}

/// Fetch `url`, fit it to `size`, and call `done` on the main queue. Nothing is called when the URL
/// is missing or the download fails; the placeholder stays.
static void LMLoadImage(NSString *url, CGSize size, void (^done)(UIImage *)) {
    if (!url.length) return;
    NSString *key = [NSString stringWithFormat:@"%@@%.0fx%.0f", url, size.width, size.height];
    UIImage *hit = [LMImageCache() objectForKey:key];
    if (hit) { done(hit); return; }
    NSURL *u = [NSURL URLWithString:url];
    if (!u) return;
    [[NSURLSession.sharedSession dataTaskWithURL:u completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        UIImage *img = data ? [UIImage imageWithData:data] : nil;
        if (!img) return;
        UIImage *fit = LMFit(img, size);
        [LMImageCache() setObject:fit forKey:key];
        dispatch_async(dispatch_get_main_queue(), ^{ done(fit); });
    }] resume];
}

/// The cover's average colour, darkened: the card's tint, so each card takes a glass-like wash of its
/// own artwork instead of the system's flat grey. Alpha stays under 1 so the system's blur still
/// reads through the colour.
static UIColor *LMCoverTint(UIImage *image) {
    unsigned char px[4] = {0, 0, 0, 0};
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(px, 1, 1, 8, 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!c || !image.CGImage) { if (c) CGContextRelease(c); return [UIColor colorWithWhite:1 alpha:0.3]; }
    CGContextSetInterpolationQuality(c, kCGInterpolationMedium);
    CGContextDrawImage(c, CGRectMake(0, 0, 1, 1), image.CGImage);
    CGContextRelease(c);
    UIColor *avg = [UIColor colorWithRed:px[0] / 255.0 green:px[1] / 255.0 blue:px[2] / 255.0 alpha:1];
    CGFloat h, s, b, a;
    if (![avg getHue:&h saturation:&s brightness:&b alpha:&a]) return [UIColor colorWithWhite:1 alpha:0.3];
    // Kept rich but dark enough for white text; a near-white cover would otherwise wash the card out.
    return [UIColor colorWithHue:h saturation:MIN(1, s * 1.15) brightness:MIN(b, 0.55) alpha:0.72];
}

/// A thumbnail URL asks for a size in its own path (`=w544-h544`, `=s226`); ask for one close to
/// what's drawn so a card isn't built from a 60 px thumbnail stretched four times over.
static NSString *LMSizedURL(NSString *url, CGSize size) {
    if (!url.length) return url;
    NSRange eq = [url rangeOfString:@"=" options:NSBackwardsSearch];
    if (eq.location == NSNotFound || ![url containsString:@"googleusercontent"] ||
        [url hasSuffix:@"/"]) return url;
    CGFloat edge = MAX(size.width, size.height);
    return [[url substringToIndex:eq.location] stringByAppendingFormat:@"=w%.0f-h%.0f-l90-rj", edge, edge];
}

#pragma mark - Delegate

@interface ReMuzikCarPlayDelegate : UIResponder <CPTemplateApplicationSceneDelegate, CPNowPlayingTemplateObserver>
@property (nonatomic, strong) CPInterfaceController *controller;
@property (nonatomic, strong) CPListTemplate *home;
@property (nonatomic, strong) CPListTemplate *library;
@property (nonatomic, strong) CPListTemplate *browse;
@property (nonatomic, strong) NSTimer *nowTimer;
@property (nonatomic, copy) NSArray *homeChips;      // [{title, params}] of the mood filter
@property (nonatomic, copy) NSDictionary *homeMood;  // the chip filtering Home, nil for All
@property (nonatomic, copy) NSDictionary *nowState; // {videoId, liked, shuffle, repeat}
@end

@implementation ReMuzikCarPlayDelegate {
    NSUInteger _homeGeneration;
}

#pragma mark Scene

- (CPListTemplate *)tab:(NSString *)title icon:(NSString *)symbol {
    CPListTemplate *t = [[CPListTemplate alloc] initWithTitle:title sections:@[]];
    t.tabTitle = title;
    t.tabImage = [UIImage systemImageNamed:symbol];
    t.emptyViewTitleVariants = @[@"Loading…"];
    return t;
}

- (void)templateApplicationScene:(CPTemplateApplicationScene *)scene
   didConnectInterfaceController:(CPInterfaceController *)controller {
    self.controller = controller;

    self.home = [self tab:@"Home" icon:@"house.fill"];
    self.library = [self tab:@"Library" icon:@"books.vertical.fill"];
    self.browse = [self tab:@"Browse" icon:@"square.grid.2x2.fill"];

    CPTabBarTemplate *tabs = [[CPTabBarTemplate alloc]
        initWithTemplates:@[self.home, self.library, self.browse]];
    [controller setRootTemplate:tabs animated:NO completion:nil];

    [self configureNowPlaying];
    [self loadHome];
    [self loadLibrary];
    [self loadMoods];
}

- (void)templateApplicationScene:(CPTemplateApplicationScene *)scene
didDisconnectInterfaceController:(CPInterfaceController *)controller {
    [CPNowPlayingTemplate.sharedTemplate removeObserver:self];
    [self stopNowTimer];
    self.controller = nil;
    self.home = nil;
    self.library = nil;
    self.browse = nil;
}

#pragma mark Home

/// Shelves Home doesn't carry: "Today's hits" is a chart of the moment, not something to pick
/// from in a car, and it crowds out the shelves that are about the driver.
static BOOL LMDropShelf(NSDictionary *section) {
    NSString *title = [LMString(section[@"title"]) lowercaseString] ?: @"";
    return [title containsString:@"today's"] || [title containsString:@"today’s"];
}

/// Where a shelf goes on Home: Quick picks, then Mixes for you, then everything else.
static NSInteger LMShelfRank(NSDictionary *section) {
    NSString *kind = LMString(section[@"kind"]);
    if ([kind isEqualToString:@"quick_picks"]) return 0;
    if ([kind isEqualToString:@"mixed_for_you"]) return 1;
    return 3;
}

/// Pages of shelves to follow after the first. YouTube answers home with a handful of shelves and a
/// continuation token for the rest; stopping at the first page is what left Home looking short.
static const NSUInteger LMHomePages = 4;
static const NSUInteger LMHomeMaxShelves = 20;

- (void)loadHome {
    __weak typeof(self) weak = self;
    NSString *mood = LMString(self.homeMood[@"params"]);
    NSUInteger generation = ++_homeGeneration; // a mood change abandons the load still in flight
    // Recently played follows the first two shelves; it is what a driver most often wants to carry
    // on with. It arrives separately and is merged in, whichever lands first. A mood-filtered feed
    // is just that mood's shelves.
    __block NSArray *recent = nil;
    __block NSDictionary *layout = nil; // Edit home on the phone: order, hidden, chips
    __block NSMutableArray *raw = [NSMutableArray array]; // every shelf received, in feed order
    __block BOOL firstDone = NO, historyDone = (mood != nil), layoutDone = (mood != nil), firstFailed = NO;

    void (^render)(void) = ^{
        typeof(self) me = weak;
        if (!me || generation != me->_homeGeneration || !firstDone || !historyDone || !layoutDone) return;
        if (firstFailed && !recent.count && !raw.count) { [me showRetry:me.home reload:^{ [me loadHome]; }]; return; }

        // Home as the phone has it: the order and the hidden sections come from Edit home, keyed the
        // same way ("@recent" for Jump back in, a shelf's kind or else its title). A mood feed is the
        // chip's own, in YouTube's order, as on the phone. Untouched, Quick picks and Mixes lead.
        NSArray *order = mood ? @[] : LMArray(layout[@"order"]);
        NSSet *hidden = mood ? [NSSet set] : [NSSet setWithArray:LMArray(layout[@"hidden"])];
        BOOL arranged = order.count > 0;
        NSMutableArray *entries = [NSMutableArray array]; // @[rank, seq, section-or-NSNull]
        for (NSUInteger i = 0; i < raw.count; i++) {
            NSDictionary *sec = raw[i];
            NSString *key = LMString(sec[@"kind"]) ?: LMString(sec[@"title"]);
            if ([hidden containsObject:key]) continue;
            NSUInteger at = [order indexOfObject:key];
            NSInteger rank = arranged ? (at == NSNotFound ? 1000 : (NSInteger)at) : LMShelfRank(sec);
            [entries addObject:@[@(rank), @(i), sec]];
        }
        if (recent.count && ![hidden containsObject:@"@recent"]) {
            NSUInteger at = [order indexOfObject:@"@recent"];
            NSInteger rank = arranged ? (at == NSNotFound ? 999 : (NSInteger)at) : 2;
            [entries addObject:@[@(rank), @(-1), [NSNull null]]];
        }
        // Stable: rank first, the feed's own order within a rank.
        [entries sortUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
            NSComparisonResult r = [a[0] compare:b[0]];
            return r != NSOrderedSame ? r : [a[1] compare:b[1]];
        }];

        NSMutableArray *sections = [NSMutableArray array];
        if (mood || [layout[@"chips"] boolValue] || !layout[@"chips"]) {
            [sections addObject:LMSection(@[[me moodFilterRow]])];
        }
        NSUInteger shelves = 0;
        for (NSArray *e in entries) {
            if (shelves >= LMHomeMaxShelves) break;
            if (e[2] == NSNull.null) {
                [sections addObject:LMSection(@[[me shelfRow:@"Recently played" items:recent]])];
            } else {
                NSDictionary *sec = e[2];
                [sections addObject:LMSection(@[[me shelfRow:LMString(sec[@"title"]) items:LMArray(sec[@"items"])]])];
            }
            shelves++;
        }
        [me.home updateSections:sections];
    };

    __block void (^page)(id json, NSUInteger n);
    page = ^(id json, NSUInteger n) {
        typeof(self) me = weak;
        if (!me || generation != me->_homeGeneration) { page = nil; return; }
        if (n == 0) {
            firstFailed = LMFailed(json);
            NSArray *chips = LMArray(LMDict(json)[@"chips"]);
            if (chips.count && !mood) me.homeChips = chips;
        }
        for (NSDictionary *s in LMArray(LMDict(json)[@"sections"])) {
            if (!LMArray(s[@"items"]).count || !LMString(s[@"title"]) || LMDropShelf(s)) continue;
            [raw addObject:s];
        }
        firstDone = YES;
        render();
        NSString *token = LMString(LMDict(json)[@"continuation"]);
        if (token && n + 1 <= LMHomePages && raw.count < LMHomeMaxShelves && !LMFailed(json)) {
            LMRequest(@"home_more", token, ^(id more) { page(more, n + 1); });
        } else {
            page = nil; // break the block's own retain cycle
        }
    };

    LMRequest(mood ? @"mood_home" : @"home", mood, ^(id json) { page(json, 0); });
    if (!mood) {
        LMRequest(@"home_layout", nil, ^(id json) {
            layout = LMFailed(json) ? @{} : LMDict(json);
            layoutDone = YES;
            render();
        });
        LMRequest(@"history", nil, ^(id json) {
            typeof(self) me = weak;
            NSMutableArray *songs = [NSMutableArray array];
            if (me && !LMFailed(json)) {
                for (NSDictionary *it in LMArray(LMDict(json)[@"items"])) [songs addObject:[me songCard:it]];
            }
            recent = songs;
            historyDone = YES;
            render();
        });
    }
}

/// The first row of Home: the mood the feed is filtered to, and the way to change it.
- (CPListItem *)moodFilterRow {
    NSString *current = LMString(self.homeMood[@"title"]) ?: @"All";
    __weak typeof(self) weak = self;
    CPListItem *row = [[CPListItem alloc] initWithText:@"Mood" detailText:current
                                                 image:[UIImage systemImageNamed:@"face.smiling"]
                                        accessoryImage:nil
                                         accessoryType:CPListItemAccessoryTypeDisclosureIndicator];
    row.handler = ^(id<CPSelectableListItem> s, dispatch_block_t done) { [weak pushMoodFilter]; done(); };
    return row;
}

/// Home's mood chips (Energize, Relax, Workout…) as a list; picking one reloads Home from it.
- (void)pushMoodFilter {
    NSMutableArray *rows = [NSMutableArray array];
    __weak typeof(self) weak = self;
    NSMutableArray *options = [NSMutableArray arrayWithObject:@{@"title": @"All"}];
    [options addObjectsFromArray:self.homeChips ?: @[]];
    NSString *currentTitle = LMString(self.homeMood[@"title"]) ?: @"All";
    for (NSDictionary *chip in options) {
        NSString *name = LMString(chip[@"title"]) ?: @"";
        BOOL on = [name isEqualToString:currentTitle];
        CPListItem *row = [[CPListItem alloc] initWithText:name detailText:on ? @"Showing" : nil
                                                     image:[UIImage systemImageNamed:on ? @"checkmark.circle.fill" : @"circle"]];
        row.handler = ^(id<CPSelectableListItem> s, dispatch_block_t done) {
            typeof(self) me = weak;
            me.homeMood = LMString(chip[@"params"]) ? chip : nil;
            [me.controller popTemplateAnimated:YES completion:nil];
            me.home.emptyViewTitleVariants = @[@"Loading…"];
            [me.home updateSections:@[]];
            [me loadHome];
            done();
        };
        [rows addObject:row];
    }
    CPListTemplate *t = [[CPListTemplate alloc] initWithTitle:@"Mood" sections:@[LMSection(rows)]];
    [self.controller pushTemplate:t animated:YES completion:nil];
}

/// A history row (SongItem) as the card shape the shelves use (BrowseItem).
- (NSDictionary *)songCard:(NSDictionary *)song {
    return @{@"kind": @"song",
             @"id": LMString(song[@"videoId"]) ?: @"",
             @"title": LMString(song[@"title"]) ?: @"",
             @"subtitle": LMString(song[@"artists"]) ?: @"",
             @"thumbnail": LMString(song[@"thumbnail"]) ?: @""};
}

/// One shelf: a title and a row of covers that open or play what they show.
- (CPListImageRowItem *)shelfRow:(NSString *)title items:(NSArray *)items {
    NSArray *all = items;
    // CarPlay shows only a few cards per row; more would just be dropped.
    items = [items subarrayWithRange:NSMakeRange(0, MIN(items.count, (NSUInteger)CPMaximumNumberOfGridImages))];
    BOOL cards = NO;
    // The title sits under the cover, not over it, so a cover is a square: over a portrait cover the
    // text ran into the artwork and was hard to read.
    CGSize size = LMSquareSize;
    if (@available(iOS 26.0, *)) { cards = YES; }

    NSMutableArray<UIImage *> *images = [NSMutableArray array];
    for (NSDictionary *it in items) {
        [images addObject:LMPlaceholder(LMString(it[@"id"]) ?: @"?", size, nil)];
    }

    CPListImageRowItem *row = nil;
    NSMutableArray *elements = nil; // CPListImageRowItemCardElement, iOS 26+
    if (@available(iOS 26.0, *)) {
        elements = [NSMutableArray array];
        for (NSUInteger i = 0; i < items.count; i++) {
            NSDictionary *it = items[i];
            [elements addObject:[[CPListImageRowItemCardElement alloc]
                initWithImage:images[i] showsImageFullHeight:NO
                        title:LMString(it[@"title"]) subtitle:LMString(it[@"subtitle"])
                    tintColor:[UIColor colorWithWhite:1 alpha:0.3]]];
        }
        row = [[CPListImageRowItem alloc] initWithText:title cardElements:elements allowsMultipleLines:NO];
    }
    if (!row) row = [[CPListImageRowItem alloc] initWithText:title images:images];

    __weak typeof(self) weak = self;
    row.listImageRowHandler = ^(CPListImageRowItem *item, NSInteger index, dispatch_block_t done) {
        if (index >= 0 && (NSUInteger)index < items.count) [weak open:items[index]];
        done();
    };
    // Tapping the title opens the whole shelf as a list: what the chevron beside it promises.
    row.handler = ^(id<CPSelectableListItem> item, dispatch_block_t done) {
        [weak pushItems:all title:title];
        done();
    };

    // Real artwork replaces each placeholder as it lands.
    for (NSUInteger i = 0; i < items.count; i++) {
        NSString *url = LMSizedURL(LMString(items[i][@"thumbnail"]), size);
        LMLoadImage(url, size, ^(UIImage *img) {
            if (cards) {
                if (@available(iOS 26.0, *)) {
                    if (i < elements.count) {
                        CPListImageRowItemCardElement *el = elements[i];
                        el.image = img;
                        el.tintColor = LMCoverTint(img);
                    }
                }
            } else {
                NSMutableArray *next = [row.gridImages mutableCopy];
                if (i < next.count) { next[i] = img; [row updateImages:next]; }
            }
        });
    }
    return row;
}

#pragma mark Library

- (CPListItem *)libraryRow:(NSString *)title detail:(NSString *)detail symbol:(NSString *)symbol
                    action:(void (^)(void))action {
    CPListItem *row = [[CPListItem alloc] initWithText:title detailText:detail
                                                 image:[UIImage systemImageNamed:symbol]
                                        accessoryImage:nil
                                         accessoryType:CPListItemAccessoryTypeDisclosureIndicator];
    row.handler = ^(id<CPSelectableListItem> item, dispatch_block_t done) { action(); done(); };
    return row;
}

static NSString *LMCount(NSUInteger n, NSString *one, NSString *many) {
    return [NSString stringWithFormat:@"%lu %@", (unsigned long)n, n == 1 ? one : many];
}

- (void)loadLibrary {
    __weak typeof(self) weak = self;
    LMRequest(@"library", nil, ^(id json) {
        typeof(self) me = weak;
        if (!me) return;
        NSDictionary *lib = LMDict(json);
        if (LMFailed(json) || !lib) { [me showRetry:me.library reload:^{ [me loadLibrary]; }]; return; }
        NSMutableArray *rows = [NSMutableArray array];

        // Liked Music and history are always offered; they fill in when the page opens.
        [rows addObject:[me libraryRow:@"Liked Music" detail:@"Songs you've liked" symbol:@"heart.fill"
                                action:^{ [me openPageKind:@"playlist" itemId:@"VLLM" title:@"Liked Music"]; }]];
        [rows addObject:[me libraryRow:@"Recently Played" detail:@"Pick up where you left off"
                                symbol:@"clock.fill" action:^{ [me openHistory]; }]];

        NSArray *groups = @[
            @[@"Playlists", @"playlists", @"music.note.list", @"playlist", @"playlist", @"playlists"],
            @[@"Albums", @"albums", @"square.stack.fill", @"album", @"album", @"albums"],
            @[@"Artists", @"artists", @"music.mic", @"artist", @"artist", @"artists"],
        ];
        for (NSArray *g in groups) {
            NSArray *items = LMArray(lib[g[1]]);
            if (!items.count) continue;
            NSString *detail = LMCount(items.count, g[3], g[5]);
            [rows addObject:[me libraryRow:g[0] detail:detail symbol:g[2]
                                    action:^{ [me pushItems:items title:g[0]]; }]];
        }
        [me.library updateSections:@[LMSection(rows)]];
    });
}

/// A list of cards (playlists, albums, artists, mood playlists); a tap opens or plays it.
- (void)pushItems:(NSArray *)items title:(NSString *)title {
    NSMutableArray *rows = [NSMutableArray array];
    NSUInteger cap = MIN(items.count, (NSUInteger)100); // CarPlay trims long lists anyway
    for (NSUInteger i = 0; i < cap; i++) {
        NSDictionary *it = items[i];
        [rows addObject:[self cardRow:it]];
    }
    CPListTemplate *t = [[CPListTemplate alloc] initWithTitle:title sections:@[LMSection(rows)]];
    t.emptyViewTitleVariants = @[@"Nothing here yet"];
    [self.controller pushTemplate:t animated:YES completion:nil];
}

/// A BrowseItem as a list row with its cover.
- (CPListItem *)cardRow:(NSDictionary *)it {
    NSString *kind = LMString(it[@"kind"]) ?: @"song";
    BOOL opens = [kind isEqualToString:@"playlist"] || [kind isEqualToString:@"album"];
    CPListItem *row = [[CPListItem alloc]
        initWithText:LMString(it[@"title"]) ?: @""
          detailText:LMString(it[@"subtitle"])
               image:LMPlaceholder(LMString(it[@"id"]) ?: @"?", LMRowSize, nil)
      accessoryImage:nil
       accessoryType:opens ? CPListItemAccessoryTypeDisclosureIndicator : CPListItemAccessoryTypeNone];
    __weak typeof(self) weak = self;
    row.handler = ^(id<CPSelectableListItem> sel, dispatch_block_t done) {
        [weak open:it];
        done();
    };
    LMLoadImage(LMSizedURL(LMString(it[@"thumbnail"]), LMRowSize), LMRowSize, ^(UIImage *img) { [row setImage:img]; });
    return row;
}

/// Playing history as a flat list.
- (void)openHistory {
    CPListTemplate *t = [[CPListTemplate alloc] initWithTitle:@"Recently Played" sections:@[]];
    t.emptyViewTitleVariants = @[@"Loading…"];
    [self.controller pushTemplate:t animated:YES completion:nil];
    __weak typeof(self) weak = self;
    LMRequest(@"history", nil, ^(id json) {
        typeof(self) me = weak;
        if (!me) return;
        if (LMFailed(json)) { [me showRetry:t reload:^{ [me.controller popTemplateAnimated:NO completion:nil]; [me openHistory]; }]; return; }
        NSMutableArray *rows = [NSMutableArray array];
        for (NSDictionary *s in LMArray(LMDict(json)[@"items"])) [rows addObject:[me cardRow:[me songCard:s]]];
        t.emptyViewTitleVariants = @[@"No history yet"];
        [t updateSections:@[LMSection(rows)]];
    });
}

#pragma mark Playlist / album page

/// Open the page of a playlist or album: Play and Shuffle, then its tracks. A tap on a track plays
/// the list from that track, not the track on its own.
- (void)openPageKind:(NSString *)kind itemId:(NSString *)itemId title:(NSString *)title {
    CPListTemplate *t = [[CPListTemplate alloc] initWithTitle:title ?: @"" sections:@[]];
    t.emptyViewTitleVariants = @[@"Loading…"];
    [self.controller pushTemplate:t animated:YES completion:nil];

    __weak typeof(self) weak = self;
    NSString *reqKind = [itemId isEqualToString:@"VLLM"] ? @"liked" : @"tracks";
    NSString *arg = LMJSON(@{@"kind": kind, @"id": itemId});
    LMRequest(reqKind, arg, ^(id json) {
        typeof(self) me = weak;
        if (!me) return;
        NSDictionary *page = LMDict(json);
        if (LMFailed(json) || !page) {
            [me showRetry:t reload:^{ [me.controller popTemplateAnimated:NO completion:nil]; [me openPageKind:kind itemId:itemId title:title]; }];
            return;
        }
        NSArray *songs = LMArray(page[@"items"]);
        NSString *name = LMString(page[@"title"]) ?: title;
        NSMutableArray *rows = [NSMutableArray array];

        void (^playAll)(BOOL) = ^(BOOL shuffle) {
            [me play:@{@"kind": kind, @"id": itemId, @"title": name ?: @"", @"shuffle": @(shuffle)}];
        };
        CPListItem *play = [[CPListItem alloc] initWithText:@"Play" detailText:LMCount(songs.count, @"song", @"songs")
                                                      image:[UIImage systemImageNamed:@"play.fill"]];
        play.handler = ^(id<CPSelectableListItem> s, dispatch_block_t done) { playAll(NO); done(); };
        CPListItem *shuffle = [[CPListItem alloc] initWithText:@"Shuffle" detailText:nil
                                                         image:[UIImage systemImageNamed:@"shuffle"]];
        shuffle.handler = ^(id<CPSelectableListItem> s, dispatch_block_t done) { playAll(YES); done(); };
        NSMutableArray *actions = [NSMutableArray array];
        if (songs.count) [actions addObjectsFromArray:@[play, shuffle]];

        NSUInteger cap = MIN(songs.count, (NSUInteger)100);
        for (NSUInteger i = 0; i < cap; i++) {
            NSDictionary *song = songs[i];
            NSString *artist = LMString(song[@"artists"]);
            NSString *dur = LMString(song[@"duration"]);
            NSString *detail = (artist && dur) ? [NSString stringWithFormat:@"%@ · %@", artist, dur] : (artist ?: dur);
            CPListItem *row = [[CPListItem alloc] initWithText:LMString(song[@"title"]) ?: @""
                                                    detailText:detail
                                                         image:LMPlaceholder(LMString(song[@"videoId"]) ?: @"?", LMRowSize, nil)];
            NSUInteger index = i;
            row.handler = ^(id<CPSelectableListItem> s, dispatch_block_t done) {
                [me play:@{@"kind": kind, @"id": itemId, @"title": name ?: @"", @"index": @(index)}];
                done();
            };
            [rows addObject:row];
            LMLoadImage(LMSizedURL(LMString(song[@"thumbnail"]), LMRowSize), LMRowSize, ^(UIImage *img) { [row setImage:img]; });
        }
        t.emptyViewTitleVariants = @[@"Nothing here yet"];
        NSMutableArray *sections = [NSMutableArray array];
        if (actions.count) [sections addObject:LMSection(actions)];
        if (rows.count) [sections addObject:LMSectionTitled(rows, @"Songs")];
        [t updateSections:sections];
    });
}

#pragma mark Browse (moods)

- (void)loadMoods {
    __weak typeof(self) weak = self;
    LMRequest(@"moods", nil, ^(id json) {
        typeof(self) me = weak;
        if (!me) return;
        if (LMFailed(json)) { [me showRetry:me.browse reload:^{ [me loadMoods]; }]; return; }
        // One preview shelf per group ("Moods & moments", "Genres"…) and a row to the whole group:
        // a grid holds only eight buttons and YouTube sends dozens.
        NSMutableArray *sections = [NSMutableArray array];
        for (NSDictionary *group in LMArray(json)) {
            NSArray *items = LMArray(group[@"items"]);
            if (!items.count) continue;
            NSString *title = LMString(group[@"title"]) ?: @"Browse";
            CPListImageRowItem *shelf = [me moodShelf:title moods:items];
            CPListItem *all = [[CPListItem alloc]
                initWithText:[NSString stringWithFormat:@"All %@", title]
                  detailText:LMCount(items.count, @"category", @"categories")
                       image:[UIImage systemImageNamed:@"square.grid.2x2.fill"]
              accessoryImage:nil accessoryType:CPListItemAccessoryTypeDisclosureIndicator];
            all.handler = ^(id<CPSelectableListItem> s, dispatch_block_t done) { [me pushMoods:items title:title]; done(); };
            [sections addObject:LMSection(@[shelf, all])];
        }
        if (!sections.count) return;
        me.browse.emptyViewTitleVariants = @[@"Nothing to browse"];
        [me.browse updateSections:sections];
    });
}

- (CPListImageRowItem *)moodShelf:(NSString *)title moods:(NSArray *)moods {
    NSArray *shown = [moods subarrayWithRange:NSMakeRange(0, MIN(moods.count, (NSUInteger)CPMaximumNumberOfGridImages))];
    // Same aspect as the slot, or the tile is stretched: a portrait card from iOS 26, a square before.
    CGSize tile = LMSquareSize;
    if (@available(iOS 26.0, *)) tile = LMCardSize;
    NSMutableArray *images = [NSMutableArray array];
    for (NSDictionary *m in shown) {
        NSString *name = LMString(m[@"title"]) ?: @"";
        [images addObject:LMPlaceholder(name, tile, name)];
    }
    CPListImageRowItem *row;
    if (@available(iOS 26.0, *)) {
        NSMutableArray *cards = [NSMutableArray array];
        for (NSUInteger i = 0; i < shown.count; i++) {
            [cards addObject:[[CPListImageRowItemCardElement alloc]
                initWithImage:images[i] showsImageFullHeight:YES
                        title:@"" subtitle:nil tintColor:nil]];
        }
        row = [[CPListImageRowItem alloc] initWithText:title cardElements:cards allowsMultipleLines:NO];
    } else {
        row = [[CPListImageRowItem alloc] initWithText:title images:images];
    }
    __weak typeof(self) weak = self;
    row.listImageRowHandler = ^(CPListImageRowItem *item, NSInteger index, dispatch_block_t done) {
        if (index >= 0 && (NSUInteger)index < shown.count) [weak openMood:shown[index]];
        done();
    };
    row.handler = ^(id<CPSelectableListItem> item, dispatch_block_t done) {
        [weak pushMoods:moods title:title];
        done();
    };
    return row;
}

/// Every mood of a group as a list, each tile coloured like its shelf cell.
- (void)pushMoods:(NSArray *)moods title:(NSString *)title {
    NSMutableArray *rows = [NSMutableArray array];
    __weak typeof(self) weak = self;
    for (NSDictionary *m in [moods subarrayWithRange:NSMakeRange(0, MIN(moods.count, (NSUInteger)100))]) {
        NSString *name = LMString(m[@"title"]) ?: @"";
        CPListItem *row = [[CPListItem alloc] initWithText:name detailText:nil
                                                     image:LMPlaceholder(name, LMRowSize, nil)
                                            accessoryImage:nil
                                             accessoryType:CPListItemAccessoryTypeDisclosureIndicator];
        row.handler = ^(id<CPSelectableListItem> s, dispatch_block_t done) { [weak openMood:m]; done(); };
        [rows addObject:row];
    }
    [self.controller pushTemplate:[[CPListTemplate alloc] initWithTitle:title sections:@[LMSection(rows)]]
                         animated:YES completion:nil];
}

- (void)openMood:(NSDictionary *)mood {
    NSString *params = LMString(mood[@"params"]);
    if (!params) return;
    __weak typeof(self) weak = self;
    LMRequest(@"mood_playlists", params, ^(id json) {
        typeof(self) me = weak;
        if (!me) return;
        if (LMFailed(json)) { [me showError:@"Couldn't open this category."]; return; }
        [me pushItems:LMArray(json) title:LMString(mood[@"title"]) ?: @"Browse"];
    });
}

#pragma mark Playing

/// Tap on a card or row: a playlist or album opens its page, a song plays itself, an artist starts
/// its radio.
- (void)open:(NSDictionary *)item {
    NSString *kind = LMString(item[@"kind"]) ?: @"song";
    NSString *itemId = LMString(item[@"id"]) ?: @"";
    if ([kind isEqualToString:@"playlist"] || [kind isEqualToString:@"album"]) {
        [self openPageKind:kind itemId:itemId title:LMString(item[@"title"])];
        return;
    }
    [self play:@{@"kind": kind, @"id": itemId, @"title": LMString(item[@"title"]) ?: @""}];
}

/// Send a play request, then bring up the system Now Playing screen. A failure says so on the car
/// screen instead of leaving the driver tapping at nothing.
- (void)play:(NSDictionary *)arg {
    __weak typeof(self) weak = self;
    LMRequest(@"play", LMJSON(arg), ^(id json) {
        typeof(self) me = weak;
        if (!me) return;
        if (LMFailed(json)) { [me showError:@"Couldn't play that. Check the connection and try again."]; return; }
        [me showNowPlaying];
    });
}

- (void)showNowPlaying {
    CPNowPlayingTemplate *np = CPNowPlayingTemplate.sharedTemplate;
    [self refreshNowButtons];
    [self startNowTimer];
    if (self.controller.topTemplate == np) return;
    [self.controller pushTemplate:np animated:YES completion:nil];
}

- (CPNowPlayingImageButton *)nowButton:(NSString *)symbol selected:(BOOL)selected
                               handler:(void (^)(void))handler {
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithWeight:UIImageSymbolWeightSemibold];
    UIImage *img = [[UIImage systemImageNamed:symbol withConfiguration:cfg]
        imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    CPNowPlayingImageButton *b = [[CPNowPlayingImageButton alloc]
        initWithImage:img handler:^(__kindof CPNowPlayingButton *button) { handler(); }];
    b.selected = selected;
    return b;
}

/// Shuffle, repeat and like, drawn from the queue's own state so each shows what is actually on.
- (void)applyNowButtons {
    __weak typeof(self) weak = self;
    NSDictionary *s = self.nowState;
    BOOL shuffle = [s[@"shuffle"] boolValue];
    BOOL liked = [s[@"liked"] boolValue];
    NSString *repeat = LMString(s[@"repeat"]) ?: @"off";

    CPNowPlayingImageButton *shuffleB = [self nowButton:@"shuffle" selected:shuffle handler:^{
        LMRequest(@"shuffle", nil, ^(id j) { [weak refreshNowButtons]; });
    }];
    CPNowPlayingImageButton *repeatB = [self nowButton:[repeat isEqualToString:@"one"] ? @"repeat.1" : @"repeat"
                                              selected:![repeat isEqualToString:@"off"] handler:^{
        LMRequest(@"repeat_cycle", nil, ^(id j) { [weak refreshNowButtons]; });
    }];
    CPNowPlayingImageButton *likeB = [self nowButton:liked ? @"heart.fill" : @"heart" selected:liked handler:^{
        LMRequest(@"like_toggle", nil, ^(id j) {
            if (LMFailed(j)) { [weak showError:@"Couldn't update your like. Are you signed in?"]; }
            [weak refreshNowButtons];
        });
    }];
    [CPNowPlayingTemplate.sharedTemplate updateNowPlayingButtons:@[shuffleB, repeatB, likeB]];
}

- (void)refreshNowButtons {
    __weak typeof(self) weak = self;
    LMRequest(@"now", nil, ^(id json) {
        typeof(self) me = weak;
        if (!me || LMFailed(json)) return;
        NSDictionary *next = LMDict(json);
        if ([next isEqualToDictionary:me.nowState]) return;
        me.nowState = next;
        [me applyNowButtons];
    });
}

/// The track changes on its own (autoplay, the car's skip button), and the heart has to follow.
- (void)startNowTimer {
    if (self.nowTimer) return;
    __weak typeof(self) weak = self;
    self.nowTimer = [NSTimer scheduledTimerWithTimeInterval:3 repeats:YES block:^(NSTimer *t) {
        typeof(self) me = weak;
        if (!me || !me.controller) { [t invalidate]; return; }
        if (me.controller.topTemplate == CPNowPlayingTemplate.sharedTemplate) [me refreshNowButtons];
    }];
}

- (void)stopNowTimer {
    [self.nowTimer invalidate];
    self.nowTimer = nil;
}

- (void)configureNowPlaying {
    CPNowPlayingTemplate *np = CPNowPlayingTemplate.sharedTemplate;
    [np addObserver:self];
    np.upNextButtonEnabled = YES;
    np.upNextTitle = @"Up Next";
    np.albumArtistButtonEnabled = YES; // taps through to the album, or the artist's radio
    if (@available(iOS 27.0, *)) {
        np.allowsMiniPlayer = YES; // the system's own mini player on the tab screens
    }
    self.nowState = nil;
    [self refreshNowButtons];
    [self startNowTimer];
}

/// The album/artist line under the title: opens the album when the track has one, else starts the
/// artist's radio.
- (void)nowPlayingTemplateAlbumArtistButtonTapped:(CPNowPlayingTemplate *)nowPlayingTemplate {
    __weak typeof(self) weak = self;
    LMRequest(@"queue", nil, ^(id json) {
        typeof(self) me = weak;
        NSDictionary *q = LMDict(json);
        NSArray *items = LMArray(q[@"items"]);
        NSInteger i = [q[@"currentIndex"] integerValue];
        if (!me || LMFailed(json) || i < 0 || i >= (NSInteger)items.count) return;
        NSDictionary *song = items[i];
        NSString *albumId = LMString(song[@"albumId"]);
        if (albumId) { [me openPageKind:@"album" itemId:albumId title:LMString(song[@"album"])]; return; }
        NSString *artistId = LMString(song[@"artistId"]);
        if (artistId) [me play:@{@"kind": @"artist", @"id": artistId, @"title": LMString(song[@"artists"]) ?: @""}];
    });
}

/// The queue from the playing track on, in two parts: what's playing, and what's next. Rows carry
/// the artist and length, and the playing one the system's equaliser mark.
- (void)nowPlayingTemplateUpNextButtonTapped:(CPNowPlayingTemplate *)nowPlayingTemplate {
    __weak typeof(self) weak = self;
    LMRequest(@"queue", nil, ^(id json) {
        typeof(self) me = weak;
        NSDictionary *q = LMDict(json);
        if (!me || LMFailed(json) || !q) return;
        NSArray *items = LMArray(q[@"items"]);
        NSInteger current = MAX([q[@"currentIndex"] integerValue], 0);
        NSMutableArray *playing = [NSMutableArray array], *next = [NSMutableArray array];
        // From the playing track on: what's behind it is no use in a car.
        for (NSInteger i = current; i < (NSInteger)items.count && (playing.count + next.count) < 50; i++) {
            NSDictionary *it = items[i];
            NSString *artist = LMString(it[@"artists"]);
            NSString *dur = LMString(it[@"duration"]);
            NSString *detail = (artist && dur) ? [NSString stringWithFormat:@"%@ · %@", artist, dur] : (artist ?: dur);
            CPListItem *row = [[CPListItem alloc]
                initWithText:LMString(it[@"title"]) ?: @""
                  detailText:detail
                       image:LMPlaceholder(LMString(it[@"videoId"]) ?: @"?", LMRowSize, nil)];
            BOOL isCurrent = (i == current);
            row.playing = isCurrent;
            row.playingIndicatorLocation = CPListItemPlayingIndicatorLocationTrailing;
            NSInteger index = i;
            row.handler = ^(id<CPSelectableListItem> sel, dispatch_block_t done) {
                if (!isCurrent) LMRequest(@"play_index", [NSString stringWithFormat:@"%ld", (long)index], ^(id j) {});
                [weak.controller popTemplateAnimated:YES completion:nil];
                done();
            };
            [isCurrent ? playing : next addObject:row];
            LMLoadImage(LMSizedURL(LMString(it[@"thumbnail"]), LMRowSize), LMRowSize, ^(UIImage *img) { [row setImage:img]; });
        }
        NSString *source = LMString(q[@"sourceName"]);
        NSMutableArray *sections = [NSMutableArray array];
        if (playing.count) {
            [sections addObject:LMSectionTitled(playing, source ? [NSString stringWithFormat:@"Playing from %@", source] : @"Now playing")];
        }
        if (next.count) [sections addObject:LMSectionTitled(next, LMCount(next.count, @"song up next", @"songs up next"))];
        CPListTemplate *t = [[CPListTemplate alloc] initWithTitle:@"Up Next" sections:sections];
        t.emptyViewTitleVariants = @[@"Nothing queued"];
        [me.controller pushTemplate:t animated:YES completion:nil];
    });
}

#pragma mark Errors

/// A failed load leaves a single row that tries again, so a dead signal at a tunnel exit doesn't
/// strand the driver on an empty screen.
- (void)showRetry:(CPListTemplate *)template reload:(void (^)(void))reload {
    CPListItem *row = [[CPListItem alloc] initWithText:@"Couldn't load. Tap to retry." detailText:nil
                                                 image:[UIImage systemImageNamed:@"arrow.clockwise"]];
    row.handler = ^(id<CPSelectableListItem> sel, dispatch_block_t done) { reload(); done(); };
    [template updateSections:@[LMSection(@[row])]];
}

/// A short message over whatever is showing; the driver dismisses it with one tap.
- (void)showError:(NSString *)message {
    if (!self.controller || self.controller.presentedTemplate) return;
    __weak typeof(self) weak = self;
    CPAlertAction *ok = [[CPAlertAction alloc] initWithTitle:@"OK" style:CPAlertActionStyleDefault
                                                     handler:^(CPAlertAction *a) {
        [weak.controller dismissTemplateAnimated:YES completion:nil];
    }];
    CPAlertTemplate *alert = [[CPAlertTemplate alloc] initWithTitleVariants:@[message] actions:@[ok]];
    [self.controller presentTemplate:alert animated:YES completion:nil];
}

@end

#pragma mark - Scene routing

// tao's app delegate (tao 0.35) answers every scene request with its own window-scene
// configuration, whatever the session's role, so a CarPlay connection would be given
// TaoSceneDelegate and never reach the class above. Wrap its answer: CarPlay sessions get ours,
// everything else goes to tao untouched. The delegate class doesn't exist at +load (tao declares
// it from main), so the wrap is installed once the app has launched.
//
// If tao one day stops implementing the method, there is nothing to wrap: ours is added instead and
// hands window-scene sessions the configuration Info.plist declares for them, so CarPlay keeps
// working. Either way the outcome is logged, since a silent miss shows up only as a car screen that
// never connects.

static IMP LMOriginalConfig;

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"

// Links and Spotlight taps go to ReMuzikLinkHandler (LinkHandler.swift), looked up by name so this
// file needs no Swift header.
static void LMDeliverLink(NSURL *url, NSUserActivity *activity) {
    Class h = NSClassFromString(@"ReMuzikLinkHandler");
    if (!h) return;
    if (url) [h performSelector:@selector(receiveURL:) withObject:url];
    if (activity) [h performSelector:@selector(receiveActivity:) withObject:activity];
}

// A launch the link caused: the scene's connection options carry it.
static void LMDeliverOptions(UISceneConnectionOptions *options) {
    for (NSUserActivity *a in options.userActivities) LMDeliverLink(nil, a);
    for (UIOpenURLContext *c in options.URLContexts) LMDeliverLink(c.URL, nil);
}

#pragma clang diagnostic pop

static IMP LMOriginalContinue;
static IMP LMOriginalOpenURLs;

// While the app runs: the same two events, on the window scene's delegate (tao's), wrapped once.
static void LMSceneContinue(id self, SEL cmd, UIScene *scene, NSUserActivity *activity) {
    LMDeliverLink(nil, activity);
    if (LMOriginalContinue) ((void (*)(id, SEL, id, id))LMOriginalContinue)(self, cmd, scene, activity);
}

static void LMSceneOpenURLs(id self, SEL cmd, UIScene *scene, NSSet<UIOpenURLContext *> *contexts) {
    for (UIOpenURLContext *c in contexts) LMDeliverLink(c.URL, nil);
    if (LMOriginalOpenURLs) ((void (*)(id, SEL, id, id))LMOriginalOpenURLs)(self, cmd, scene, contexts);
}

static void LMHookSceneDelegate(Class cls) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Method m = class_getInstanceMethod(cls, @selector(scene:continueUserActivity:));
        if (m) {
            LMOriginalContinue = method_getImplementation(m);
            method_setImplementation(m, (IMP)LMSceneContinue);
        }
        Method u = class_getInstanceMethod(cls, @selector(scene:openURLContexts:));
        if (u) {
            LMOriginalOpenURLs = method_getImplementation(u);
            method_setImplementation(u, (IMP)LMSceneOpenURLs);
        }
        NSLog(@"[Links] scene delegate %@ wrapped (continue=%d, url=%d)", NSStringFromClass(cls), m != NULL, u != NULL);
    });
}

static UISceneConfiguration *LMSceneConfig(id self, SEL cmd, UIApplication *app,
                                           UISceneSession *session, UISceneConnectionOptions *options) {
    if ([session.role isEqualToString:CPTemplateApplicationSceneSessionRoleApplication]) {
        UISceneConfiguration *c = [[UISceneConfiguration alloc] initWithName:@"CarPlay" sessionRole:session.role];
        c.delegateClass = ReMuzikCarPlayDelegate.class;
        return c;
    }
    LMDeliverOptions(options);
    if (LMOriginalConfig) {
        UISceneConfiguration *c =
            ((UISceneConfiguration *(*)(id, SEL, id, id, id))LMOriginalConfig)(self, cmd, app, session, options);
        if (c.delegateClass) LMHookSceneDelegate(c.delegateClass);
        return c;
    }
    return session.configuration; // the plist's own entry for this role
}

@interface ReMuzikCarPlayRouter : NSObject
@end

@implementation ReMuzikCarPlayRouter

+ (void)load {
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                    object:nil queue:nil
                                                usingBlock:^(NSNotification *note) { [self install]; }];
}

+ (void)install {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class cls = [UIApplication.sharedApplication.delegate class];
        if (!cls) { NSLog(@"[CarPlay] no app delegate; scene routing not installed"); return; }
        SEL sel = @selector(application:configurationForConnectingSceneSession:options:);
        Method m = class_getInstanceMethod(cls, sel);
        const char *types = "@@:@@@";
        if (m) {
            LMOriginalConfig = method_getImplementation(m);
            method_setImplementation(m, (IMP)LMSceneConfig);
            NSLog(@"[CarPlay] scene routing wrapped on %@", NSStringFromClass(cls));
        } else if (class_addMethod(cls, sel, (IMP)LMSceneConfig, types)) {
            NSLog(@"[CarPlay] scene routing added to %@", NSStringFromClass(cls));
        } else {
            NSLog(@"[CarPlay] could not install scene routing on %@", NSStringFromClass(cls));
        }
    });
}

@end
