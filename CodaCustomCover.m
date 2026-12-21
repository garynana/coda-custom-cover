// CodaCustomCover v0.1.0
// 长按播放页右上角「…」按钮 → 更换/恢复自定义封面（按单曲生效）
// 播放页大封面 + 锁屏/灵动岛 artwork 同步替换。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>
#import <objc/runtime.h>
#import <CommonCrypto/CommonDigest.h>
#import <PhotosUI/PhotosUI.h>

static NSString *CCCVersion = @"0.3.2";
static NSString *gCurrentSongKey = nil;
static NSDictionary *gLastInfo = nil;
static BOOL gApplying = NO;
static NSString *gAppliedKey = nil;
static void *kCCCGestureMark = &kCCCGestureMark;
static void *kCCCReplacedMark = &kCCCReplacedMark;

static NSString *CCCMD5(NSString *s) {
    const char *c = [s UTF8String];
    unsigned char d[CC_MD5_DIGEST_LENGTH];
    CC_MD5(c, (CC_LONG)strlen(c), d);
    NSMutableString *out = [NSMutableString string];
    for (int i = 0; i < CC_MD5_DIGEST_LENGTH; i++) [out appendFormat:@"%02x", d[i]];
    return out;
}
static NSString *CCCDir(void) {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    NSString *dir = [docs stringByAppendingPathComponent:@"CustomCovers"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}
static NSString *CCCPathForKey(NSString *key) {
    if (key.length == 0) return nil;
    return [CCCDir() stringByAppendingPathComponent:[CCCMD5(key) stringByAppendingString:@".jpg"]];
}
static NSString *gCachedKey = nil;
static UIImage *gCachedImage = nil;
static UIImage *CCCImageForKey(NSString *key) {
    if (key.length == 0) return nil;
    if ([gCachedKey isEqualToString:key]) return gCachedImage;
    NSString *p = CCCPathForKey(key);
    UIImage *img = (p && [[NSFileManager defaultManager] fileExistsAtPath:p]) ? [UIImage imageWithContentsOfFile:p] : nil;
    gCachedKey = [key copy]; gCachedImage = img;
    return img;
}
static void CCCInvalidateCache(void) { gCachedKey = nil; gCachedImage = nil; }
static void CCCLog(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSLog(@"[CodaCustomCover] %@", msg);
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    NSString *path = [docs stringByAppendingPathComponent:@"CodaCustomCoverLog.txt"];
    NSString *line = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], msg];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!fh) { [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]; return; }
    [fh seekToEndOfFile]; [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]]; [fh closeFile];
}

#pragma mark - 认歌
static NSString *CCCSongKeyFromInfo(NSDictionary *info) {
    NSString *title = [info[MPMediaItemPropertyTitle] isKindOfClass:NSString.class] ? info[MPMediaItemPropertyTitle] : @"";
    NSString *artist = [info[MPMediaItemPropertyArtist] isKindOfClass:NSString.class] ? info[MPMediaItemPropertyArtist] : @"";
    NSString *song = title, *singer = artist;
    NSRange r = [artist rangeOfString:@" · "];
    if (r.location != NSNotFound) {
        song = [[artist substringToIndex:r.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        singer = [[artist substringFromIndex:r.location + r.length] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    }
    if (song.length == 0) return nil;
    return [NSString stringWithFormat:@"%@|%@", song, singer];
}

#pragma mark - 锁屏替换
static IMP orig_setNowPlayingInfo = NULL;
static void ccc_setNowPlayingInfo(id self, SEL _cmd, NSDictionary *info) {
    if (![info isKindOfClass:NSDictionary.class] || gApplying) {
        if (orig_setNowPlayingInfo) ((void (*)(id, SEL, NSDictionary *))orig_setNowPlayingInfo)(self, _cmd, info);
        return;
    }
    NSString *key = CCCSongKeyFromInfo(info);
    if (key) { gCurrentSongKey = [key copy]; gLastInfo = [info copy]; }
    NSMutableDictionary *mod = [info mutableCopy];
    UIImage *custom = key ? CCCImageForKey(key) : nil;
    if (custom) {
        mod[MPMediaItemPropertyArtwork] = [[MPMediaItemArtwork alloc] initWithBoundsSize:custom.size requestHandler:^UIImage * _Nonnull(CGSize s) { return custom; }];
        [mod removeObjectForKey:@"MPNowPlayingInfoProperty3x4AnimatedArtwork"];
        [mod removeObjectForKey:@"MPNowPlayingInfoProperty1x1AnimatedArtwork"];
    }
    if (orig_setNowPlayingInfo) ((void (*)(id, SEL, NSDictionary *))orig_setNowPlayingInfo)(self, _cmd, mod);
}
static void CCCRefreshNowPlaying(void) { gAppliedKey = nil; }


#pragma mark - 封面缓存替换
#import <dlfcn.h>
static NSData *CCCFingerprint(UIImage *img) {
    if (!img) return nil;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(16, 16), YES, 1.0);
    [img drawInRect:CGRectMake(0, 0, 16, 16)];
    UIImage *small = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    if (!small) return nil;
    // dlsym 取像素（编译命令没链接 CoreGraphics）
    typedef const void *(*CGImageGetDataProviderFn)(const void *);
    typedef const void *(*CGDataProviderCopyDataFn)(const void *);
    typedef const unsigned char *(*CFDataGetBytePtrFn)(const void *);
    typedef long (*CFDataGetLengthFn)(const void *);
    CGImageGetDataProviderFn getProvider = (CGImageGetDataProviderFn)dlsym(RTLD_DEFAULT, "CGImageGetDataProvider");
    CGDataProviderCopyDataFn copyData = (CGDataProviderCopyDataFn)dlsym(RTLD_DEFAULT, "CGDataProviderCopyData");
    CFDataGetBytePtrFn bytePtr = (CFDataGetBytePtrFn)dlsym(RTLD_DEFAULT, "CFDataGetBytePtr");
    CFDataGetLengthFn dataLen = (CFDataGetLengthFn)dlsym(RTLD_DEFAULT, "CFDataGetLength");
    if (!getProvider || !copyData || !bytePtr || !dataLen) return nil;
    const void *provider = getProvider((const void *)small.CGImage);
    if (!provider) return nil;
    const void *data = copyData(provider);
    if (!data) return nil;
    long len = dataLen(data);
    const unsigned char *bytes = bytePtr(data);
    NSMutableData *gray = [NSMutableData dataWithLength:256];
    unsigned char *out = gray.mutableBytes;
    long px = len / 256;
    if (px < 3) return nil;
    for (int i = 0; i < 256; i++) {
        const unsigned char *pxl = bytes + i * px;
        out[i] = (unsigned char)((pxl[0] + pxl[1] + pxl[2]) / 3);
    }
    return gray;
}
static double CCCFingerprintDiff(NSData *a, NSData *b) {
    if (a.length != 256 || b.length != 256) return 999;
    const unsigned char *x = a.bytes, *y = b.bytes;
    double sum = 0;
    for (int i = 0; i < 256; i++) sum += fabs((double)x[i] - y[i]);
    return sum / 256.0;
}
static NSString *CCCImageCacheDir(void) {
    NSString *caches = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject];
    return [caches stringByAppendingPathComponent:@"wow.caicai.coda/images"];
}
static void CCCApplyToCache(NSString *key, UIImage *custom, UIImage *original) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSData *target = CCCFingerprint(original);
        if (!target) { CCCLog(@"缓存替换失败：无原封面指纹"); return; }
        NSString *dir = CCCImageCacheDir();
        NSArray *all = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil];
        // 只扫最近修改的 150 个（当前封面刚被播放器读过，mtime 最新），避免全量解码卡死
        CCCLog(@"缓存替换开始 %@ 共 %lu 个文件", key, (unsigned long)all.count);
        NSMutableDictionary *dates = [NSMutableDictionary dictionary];
        for (NSString *name in all) {
            NSDate *d = [[NSFileManager defaultManager] attributesOfItemAtPath:[dir stringByAppendingPathComponent:name] error:nil][NSFileModificationDate];
            dates[name] = d ?: [NSDate distantPast];
        }
        NSArray *sorted = [all sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            return [dates[b] compare:dates[a]];
        }];
        NSArray *files = [sorted subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)150, sorted.count))];
        CCCLog(@"缓存替换扫描 %lu 个", (unsigned long)files.count);
        NSData *jpg = UIImageJPEGRepresentation(custom, 0.92);
        NSString *backupDir = [CCCDir() stringByAppendingPathComponent:@"backup"];
        [[NSFileManager defaultManager] createDirectoryAtPath:backupDir withIntermediateDirectories:YES attributes:nil error:nil];
        NSMutableArray *matched = [NSMutableArray array];
        for (NSString *name in files) {
            NSString *path = [dir stringByAppendingPathComponent:name];
            UIImage *img = [UIImage imageWithContentsOfFile:path];
            if (!img) continue;
            double diff = CCCFingerprintDiff(target, CCCFingerprint(img));
            if (diff < 12) {
                NSString *backup = [backupDir stringByAppendingPathComponent:name];
                if (![[NSFileManager defaultManager] fileExistsAtPath:backup])
                    [[NSFileManager defaultManager] copyItemAtPath:path toPath:backup error:nil];
                [jpg writeToFile:path atomically:YES];
                [matched addObject:name];
            }
        }
        NSString *mapPath = [CCCDir() stringByAppendingPathComponent:[CCCMD5(key) stringByAppendingString:@".plist"]];
        [matched writeToFile:mapPath atomically:YES];
        CCCLog(@"缓存替换 %@ 命中 %lu 个文件（共 %lu）", key, (unsigned long)matched.count, (unsigned long)files.count);
    });
}
static void CCCRestoreCache(NSString *key) {
    NSString *mapPath = [CCCDir() stringByAppendingPathComponent:[CCCMD5(key) stringByAppendingString:@".plist"]];
    NSArray *matched = [NSArray arrayWithContentsOfFile:mapPath];
    NSString *dir = CCCImageCacheDir();
    NSString *backupDir = [CCCDir() stringByAppendingPathComponent:@"backup"];
    for (NSString *name in matched) {
        NSString *backup = [backupDir stringByAppendingPathComponent:name];
        NSString *path = [dir stringByAppendingPathComponent:name];
        if ([[NSFileManager defaultManager] fileExistsAtPath:backup]) {
            [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
            [[NSFileManager defaultManager] copyItemAtPath:backup toPath:path error:nil];
        }
    }
    CCCLog(@"缓存恢复 %@ %lu 个文件", key, (unsigned long)matched.count);
}

#pragma mark - 选图
@interface CCCPickerDelegate : NSObject <PHPickerViewControllerDelegate>
@end
@implementation CCCPickerDelegate
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    PHPickerResult *r = results.firstObject;
    if (!r || !gCurrentSongKey) return;
    NSString *key = [gCurrentSongKey copy];
    [r.itemProvider loadObjectOfClass:UIImage.class completionHandler:^(id<NSItemProviderReading> obj, NSError *err) {
        if (![obj isKindOfClass:UIImage.class]) return;
        UIImage *img = (UIImage *)obj;
        // 居中裁方，限 1200px
        CGFloat side = MIN(img.size.width, img.size.height);
        CGFloat out = MIN(side * img.scale, 1200.0);
        CGFloat scale = out / side;
        UIGraphicsBeginImageContextWithOptions(CGSizeMake(out, out), YES, 1.0);
        [img drawInRect:CGRectMake(-(img.size.width - side) / 2 * scale, -(img.size.height - side) / 2 * scale,
                                   img.size.width * scale, img.size.height * scale)];
        UIImage *final = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
        NSData *jpg = UIImageJPEGRepresentation(final, 0.92);
        [jpg writeToFile:CCCPathForKey(key) atomically:YES]; CCCInvalidateCache();
        CCCLog(@"已保存自定义封面 %@ (%lu KB)", key, (unsigned long)jpg.length / 1024);
        dispatch_async(dispatch_get_main_queue(), ^{
            CCCRefreshNowPlaying();
            NSDictionary *cur = [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;
            UIImage *orig = nil;
            @try { orig = [(MPMediaItemArtwork *)cur[MPMediaItemPropertyArtwork] imageWithSize:CGSizeMake(300, 300)]; } @catch (__unused NSException *e) {}
            // 若锁屏已被自定义图替换，orig 会是自定义图；用备份判断：仅当与 final 指纹不同才替换
            CCCApplyToCache(key, final, orig);
        });
    }];
}
@end
static CCCPickerDelegate *gPickerDelegate = nil;

static UIViewController *CCCTopVC(void) {
    UIWindow *win = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) if (w.isKeyWindow) win = w;
    }
    UIViewController *vc = win.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

static void CCCShowMenu(void) {
    if (!gCurrentSongKey) { CCCLog(@"无当前歌曲，忽略长按"); return; }
    NSString *key = [gCurrentSongKey copy];
    BOOL has = CCCImageForKey(key) != nil;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"自定义封面"
        message:[key stringByReplacingOccurrencesOfString:@"|" withString:@" · "]
        preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:@"更换自定义封面" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        PHPickerConfiguration *cfg = [[PHPickerConfiguration alloc] init];
        cfg.selectionLimit = 1;
        cfg.filter = [PHPickerFilter imagesFilter];
        PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:cfg];
        if (!gPickerDelegate) gPickerDelegate = [[CCCPickerDelegate alloc] init];
        picker.delegate = gPickerDelegate;
        [CCCTopVC() presentViewController:picker animated:YES completion:nil];
    }]];
    if (has) {
        [ac addAction:[UIAlertAction actionWithTitle:@"恢复原封面" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            [[NSFileManager defaultManager] removeItemAtPath:CCCPathForKey(key) error:nil]; CCCInvalidateCache();
            CCCRestoreCache(key);
            CCCLog(@"已恢复原封面 %@", key);
            CCCRefreshNowPlaying();
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"导出日志" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
        NSString *path = [docs stringByAppendingPathComponent:@"CodaCustomCoverLog.txt"];
        NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"无日志";
        UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[text] applicationActivities:nil];
        [CCCTopVC() presentViewController:share animated:YES completion:nil];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    UIViewController *top = CCCTopVC();
    if (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad) {
        ac.popoverPresentationController.sourceView = top.view;
        ac.popoverPresentationController.sourceRect = CGRectMake(top.view.bounds.size.width - 60, 80, 44, 44);
    }
    [top presentViewController:ac animated:YES completion:nil];
}

@interface CCCGestureTarget : NSObject <UIGestureRecognizerDelegate>
@end
@implementation CCCGestureTarget
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other { return YES; }
- (void)cccLongPress:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    CGPoint pt = [g locationInView:g.view];
    CGFloat w = g.view.bounds.size.width;
    CGFloat h = g.view.bounds.size.height;
    BOOL onEllipsis = pt.x > w - 90 && pt.y > h * 0.50 && pt.y < h * 0.70;
    BOOL onCover = pt.y > 110 && pt.y < h * 0.52 && pt.x > 24 && pt.x < w - 24;
    if (onEllipsis || onCover) CCCShowMenu();
}
@end
static CCCGestureTarget *gGestureTarget = nil;

#pragma mark - 巡检：挂长按 + 换播放页封面
static UIImage *gSweepCustom = nil;
static UIImageView *gOverlay = nil;
static CGRect gBestBox;
static UIWindow *gBestWindow = nil;
static void CCCWalk(UIView *view, UIWindow *win, NSInteger depth, NSInteger *visited) {
    if (!view || depth > 30 || *visited > 1500) return;
    *visited += 1;
    CGSize size = view.bounds.size;
    if (size.width > 280 && view != gOverlay) {
        CGRect box = [view convertRect:view.bounds toView:nil];
        if (box.origin.y > 60 && box.origin.y < 220 && box.origin.x > 0 && box.origin.x < 80 &&
            box.size.height > 200 && box.size.width > gBestBox.size.width) {
            gBestBox = box;
            gBestWindow = view.window;
        }
    }
    for (UIView *child in view.subviews) CCCWalk(child, win, depth + 1, visited);
}
static void CCCSweep(void) {
    if (!NSThread.isMainThread) return;
    // 不 hook，轮询当前歌曲（hook 与歌词/动态封面冲突会卡死播放页）
    NSDictionary *cur = [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;
    NSString *key = cur ? CCCSongKeyFromInfo(cur) : nil;
    if (key && ![key isEqualToString:gCurrentSongKey]) {
        gCurrentSongKey = [key copy]; gLastInfo = [cur copy]; gAppliedKey = nil;
        CCCLog(@"当前歌曲 %@", key);
    }
    // 确保每个 window 都有长按手势（播放页可能是新 window）
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (objc_getAssociatedObject(w, kCCCGestureMark)) continue;
            if (!gGestureTarget) gGestureTarget = [[CCCGestureTarget alloc] init];
            UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:gGestureTarget action:@selector(cccLongPress:)];
            lp.minimumPressDuration = 0.45;
            lp.cancelsTouchesInView = YES;
            lp.delegate = gGestureTarget;
            [w addGestureRecognizer:lp];
            objc_setAssociatedObject(w, kCCCGestureMark, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            CCCLog(@"长按手势已挂 window %@", NSStringFromCGRect(w.bounds));
        }
    }
    UIImage *custom0 = gCurrentSongKey ? CCCImageForKey(gCurrentSongKey) : nil;
    if (custom0 && cur && ![gAppliedKey isEqualToString:gCurrentSongKey]) {
        NSMutableDictionary *mod = [cur mutableCopy];
        mod[MPMediaItemPropertyArtwork] = [[MPMediaItemArtwork alloc] initWithBoundsSize:custom0.size requestHandler:^UIImage * _Nonnull(CGSize sz) { return custom0; }];
        [mod removeObjectForKey:@"MPNowPlayingInfoProperty3x4AnimatedArtwork"];
        [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = mod;
        gAppliedKey = [gCurrentSongKey copy];
        CCCLog(@"锁屏封面已替换 %@", gCurrentSongKey);
    }
    UIWindow *win = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) if (w.isKeyWindow) win = w;
    }
    if (!win) return;
    gOverlay.hidden = YES;
}


#pragma mark - 插件收纳入口
static IMP orig_shelf_viewWillAppear = NULL;
static IMP orig_shelf_didSelect = NULL;
static void ccc_shelf_viewWillAppear(id self, SEL _cmd, BOOL animated) {
    if (orig_shelf_viewWillAppear) ((void (*)(id, SEL, BOOL))orig_shelf_viewWillAppear)(self, _cmd, animated);
    @try {
        NSArray *sections = [self valueForKey:@"sections"];
        if (![sections isKindOfClass:NSArray.class] || sections.count == 0) return;
        for (NSArray *rows in sections) for (id row in rows) {
            NSString *t = [row valueForKey:@"title"];
            if ([t isKindOfClass:NSString.class] && [t containsString:@"自定义封面"]) return;
        }
        Class rowClass = NSClassFromString(@"CodaShelfRow");
        if (!rowClass) return;
        id row = [[rowClass alloc] init];
        [row setValue:@"自定义封面  v0.3.2" forKey:@"title"];
        [row setValue:@"长按播放页封面，或点这里更换当前歌曲封面" forKey:@"detail"];
        [row setValue:@"garynana/coda-custom-cover" forKey:@"repoKey"];
        NSMutableArray *newSections = [sections mutableCopy];
        NSMutableArray *first = [newSections[0] mutableCopy];
        [first addObject:row];
        newSections[0] = [first copy];
        [self setValue:[newSections copy] forKey:@"sections"];
        [[self valueForKey:@"tableView"] reloadData];
    } @catch (__unused NSException *e) {}
}
static void ccc_shelf_didSelect(id self, SEL _cmd, UITableView *tableView, NSIndexPath *indexPath) {
    @try {
        UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
        if ([cell.textLabel.text containsString:@"自定义封面"]) {
            [tableView deselectRowAtIndexPath:indexPath animated:YES];
            CCCShowMenu();
            return;
        }
    } @catch (__unused NSException *e) {}
    if (orig_shelf_didSelect) ((void (*)(id, SEL, UITableView *, NSIndexPath *))orig_shelf_didSelect)(self, _cmd, tableView, indexPath);
}
static void CCCInstallShelfHook(void) {
    static BOOL installed = NO;
    if (installed) return;
    Class cls = NSClassFromString(@"CodaShelfListVC");
    if (!cls) return;
    Method m1 = class_getInstanceMethod(cls, @selector(viewWillAppear:));
    Method m2 = class_getInstanceMethod(cls, @selector(tableView:didSelectRowAtIndexPath:));
    if (!m1 || !m2) return;
    orig_shelf_viewWillAppear = method_setImplementation(m1, (IMP)ccc_shelf_viewWillAppear);
    orig_shelf_didSelect = method_setImplementation(m2, (IMP)ccc_shelf_didSelect);
    installed = YES;
}

#pragma mark - 入口
__attribute__((constructor))
static void CCCInit(void) {
    @try {
        // 诊断版：不 hook setNowPlayingInfo，认歌改读当前 info
        NSDictionary *cur = [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;
        if (cur) { gCurrentSongKey = [CCCSongKeyFromInfo(cur) copy]; gLastInfo = [cur copy]; }
        dispatch_async(dispatch_get_main_queue(), ^{
            // 长按手势挂在 window 上一次，不巡检找按钮
            for (int i = 0; i < 5; i++) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((1 + i * 2) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    static BOOL installed = NO;
                    if (installed) return;
                    UIWindow *win = nil;
                    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
                        if (![scene isKindOfClass:UIWindowScene.class]) continue;
                        for (UIWindow *w in ((UIWindowScene *)scene).windows) if (w.isKeyWindow) win = w;
                    }
                    if (!win) return;
                    if (!gGestureTarget) gGestureTarget = [[CCCGestureTarget alloc] init];
                    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:gGestureTarget action:@selector(cccLongPress:)];
                    lp.minimumPressDuration = 0.45;
                    lp.cancelsTouchesInView = YES;
                    [win addGestureRecognizer:lp];
                    installed = YES;
                    CCCLog(@"长按手势已挂到 window");
                });
            }
            NSTimer *t = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
                @try { CCCSweep(); } @catch (__unused NSException *e) {}
            }];
            [NSRunLoop.mainRunLoop addTimer:t forMode:NSRunLoopCommonModes];
        });
        CCCInstallShelfHook();
        CCCLog(@"=== 插件初始化成功 CodaVer|CustomCover|%@ ===", CCCVersion);
    } @catch (__unused NSException *e) {}
}
