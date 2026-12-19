//
//  ISBBridge.m
//  IoSBosed —— 稳定门面（实现 · S2）
//
//  门面现在是「选路 + 授权缓存」的唯一归属：openPath: 做归一化、缓存命中、祖先授权复用，
//  然后按 priority 遍历已装配的 provider（canHandlePath: + grantPath:），命中即缓存返回。
//  这段逻辑连同三个内置 provider，逐字节对应原 ZBBackend.grantAccess:；ZBBackend.grantAccess:
//  在本切片退化为对本门面的委托，现存调用点一行不改、行为等价。
//
//  容器定位 / App Group 仍委托 ZBBackend（它们不属于逃逸路由，留待后续切片按需迁移）。
//

#import "ISBBridge.h"
#import "ZBBackend.h"   // ZBNormalizePath / 容器定位 / App Group 委托
#import "Hotd0gShim.h"          // hd_prereq_status / hd_set_logger
#import "worse_query_legacy.h"  // probeSandboxStatus 实测 worse_query

extern int sandbox_extension_release(int64_t handle);

#pragma mark - ISBScope

@interface ISBScope ()
- (instancetype)initWithPath:(NSString *)path route:(NSString *)route handle:(int64_t)handle;
@end

@implementation ISBScope

- (instancetype)initWithPath:(NSString *)path route:(NSString *)route handle:(int64_t)handle {
    if ((self = [super init])) {
        _path = [path copy];
        _routeUsed = [route copy];
        _handle = handle;
    }
    return self;
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<ISBScope route=%@ handle=%lld path=%@>",
            _routeUsed, (long long)_handle, _path];
}

@end

#pragma mark - ISBBridge

@implementation ISBBridge {
    NSMutableArray<id<ISBEscapeProvider>> *_providers;
    dispatch_once_t _assembleOnce;

    id _cacheToken;                                     // @synchronized 令牌
    NSMutableDictionary<NSString *, NSNumber *> *_grantCache;   // path -> handle(>=0)
    NSMutableArray<NSString *> *_grantedPaths;          // 已授权路径（供子路径复用）
    NSMutableArray<NSString *> *_refused;               // 记录被拒（不短路，保持原语义）
    NSString *_lastRoute;                               // 最近一次成功命中的通道
}

+ (instancetype)shared {
    static ISBBridge *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [ISBBridge new]; });
    return inst;
}

- (instancetype)init {
    if ((self = [super init])) {
        _providers = [NSMutableArray array];
        _cacheToken = [NSObject new];
        _grantCache = [NSMutableDictionary dictionary];
        _grantedPaths = [NSMutableArray array];
        _refused = [NSMutableArray array];
    }
    return self;
}

#pragma mark Provider 装配

- (void)registerProvider:(id<ISBEscapeProvider>)provider {
    if (!provider) return;
    @synchronized (_providers) {
        [_providers addObject:provider];
        [_providers sortUsingComparator:^NSComparisonResult(id<ISBEscapeProvider> a,
                                                            id<ISBEscapeProvider> b) {
            NSInteger pa = a.priority, pb = b.priority;
            if (pa == pb) return NSOrderedSame;
            return pa > pb ? NSOrderedAscending : NSOrderedDescending;   // priority 降序
        }];
    }
}

- (NSArray<id<ISBEscapeProvider>> *)providers {
    [self ensureBuiltinProviders];
    @synchronized (_providers) {
        return [_providers copy];
    }
}

/// 首次使用时装配三个内置 provider（photos=100 / fid=90 / worse_query=10）。
- (void)ensureBuiltinProviders {
    dispatch_once(&_assembleOnce, ^{
        [self registerProvider:[ISBHotd0gPhotosProvider new]];
        [self registerProvider:[ISBHotd0gFidProvider new]];
        [self registerProvider:[ISBWorseQueryProvider new]];
    });
}

#pragma mark 授权

- (ISBScope *)openPath:(NSString *)rawPath {
    NSString *path = ZBNormalizePath(rawPath);
    if (path.length == 0) return nil;
    [self ensureBuiltinProviders];

    @synchronized (_cacheToken) {
        NSNumber *cached = _grantCache[path];
        if (cached) {
            return [[ISBScope alloc] initWithPath:path route:@"cache" handle:cached.longLongValue];
        }
        // 已有祖先目录的授权（sandbox extension 覆盖整棵子树）时直接复用。
        for (NSInteger i = (NSInteger)_grantedPaths.count - 1; i >= 0; i--) {
            NSString *granted = _grantedPaths[(NSUInteger)i];
            NSString *prefix = [granted hasSuffix:@"/"] ? granted : [granted stringByAppendingString:@"/"];
            if ([path isEqualToString:granted] || [path hasPrefix:prefix]) {
                NSNumber *h = _grantCache[granted];
                if (h && h.longLongValue >= 0)
                    return [[ISBScope alloc] initWithPath:path route:@"ancestor" handle:h.longLongValue];
            }
        }

        // 用户可在「关于」里把利用链降级为只用 worse_query（跳过 hotd0g）。
        BOOL worseQueryOnly = [self isWorseQueryOnly];
        if (worseQueryOnly) ZBDebugLog(@"route mode=worse_query-only path=%@", path);

        for (id<ISBEscapeProvider> provider in self.providers) {
            if (worseQueryOnly && ![provider.identifier isEqualToString:@"worse_query"]) continue;
            if (![provider canHandlePath:path]) continue;
            int64_t handle = [provider grantPath:path];
            if (handle >= 0) {
                _grantCache[path] = @(handle);
                [_grantedPaths addObject:path];
                _lastRoute = [provider.identifier copy];
                return [[ISBScope alloc] initWithPath:path route:provider.identifier handle:handle];
            }
        }

        ZBDebugLog(@"grant failed path=%@ (providers=%lu)", path, (unsigned long)self.providers.count);
        [_refused addObject:path];
        return nil;
    }
}

- (BOOL)canAccessPath:(NSString *)path {
    return [self openPath:path] != nil;
}

#pragma mark - 降级 / 缓存与诊断

- (BOOL)isWorseQueryOnly {
    return [NSUserDefaults.standardUserDefaults boolForKey:@"ZBPreferWorseQuery"];
}

- (NSString *)lastRoute {
    @synchronized (_cacheToken) {
        return _lastRoute ?: @"none";
    }
}

- (void)resetGrantCache {
    NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
    NSUInteger released = 0;
    @synchronized (_cacheToken) {
        for (NSString *p in _grantedPaths) {
            NSNumber *h = _grantCache[p];
            if (h.longLongValue < 0 || [seen containsObject:h]) continue;
            [seen addObject:h];
            if (sandbox_extension_release(h.longLongValue) == 0) released++;
        }
        [_grantCache removeAllObjects];
        [_grantedPaths removeAllObjects];
        [_refused removeAllObjects];
        _lastRoute = nil;
    }
    ZBDebugLog(@"grant cache cleared (handles=%lu released=%lu)", (unsigned long)seen.count, (unsigned long)released);
}

- (NSArray<NSDictionary<NSString *, id> *> *)grantedEntries {
    NSMutableArray<NSDictionary<NSString *, id> *> *out = [NSMutableArray array];
    @synchronized (_cacheToken) {
        for (NSString *p in _grantedPaths) {
            NSNumber *h = _grantCache[p];
            [out addObject:@{ @"path": p, @"handle": h ?: @(-1) }];
        }
    }
    return out;
}

- (NSDictionary<NSString *, id> *)hotd0gPrereqStatus {
    return hd_prereq_status();
}

/// wcduoglass 优先，其余随后（原 ZBBackend.candidateGroups 的顺序）。
- (NSArray<NSString *> *)candidateGroups {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSArray<NSString *> *groups = [self entitledAppGroups];
    for (NSString *g in groups) {
        if ([g rangeOfString:@"wcduoglass" options:NSCaseInsensitiveSearch].location != NSNotFound) [out addObject:g];
    }
    for (NSString *g in groups) {
        if (![out containsObject:g]) [out addObject:g];
    }
    return out;
}

- (NSDictionary<NSString *, id> *)probeSandboxStatus {
    if ([self isWorseQueryOnly]) {
        NSArray<NSString *> *groups = [self candidateGroups];
        if (!groups.count) {
            return @{ @"ok": @NO, @"route": @"worse_query", @"detail": @"当前签名不含 App Group" };
        }
        // 真正调用一次 worse_query 授权（成功后立即释放）来确认漏洞仍可用；
        // 只检查 App Group 是否存在会在 iOS 27.3 beta 2+ 上误报「已连接」。
        NSString *probeTarget = NSHomeDirectory();
        NSString *lastGroup = groups.firstObject;
        int64_t lastRet = -1;
        for (NSString *group in groups) {
            lastGroup = group;
            for (int alt = 0; alt <= 1; alt++) {
                int64_t h = worse_query_legacy(probeTarget, group, alt != 0, false);
                lastRet = h;
                if (h >= 0) {
                    worse_query_legacy_release(h);
                    ZBDebugLog(@"probe worse_query ok group=%@ alt=%d", group, alt);
                    return @{ @"ok": @YES, @"route": @"worse_query",
                              @"detail": [NSString stringWithFormat:@"group=%@ alt=%d（实测授权成功）", group, alt] };
                }
            }
        }
        BOOL groupAvailable = [[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:lastGroup] != nil;
        NSString *detail = groupAvailable
            ? [NSString stringWithFormat:@"group=%@ wqRet=%lld（worse_query 不可用，可能已被系统修补）", lastGroup, (long long)lastRet]
            : [NSString stringWithFormat:@"App Group 不可用：%@（wqRet=%lld）", lastGroup, (long long)lastRet];
        ZBDebugLog(@"probe worse_query failed: %@", detail);
        return @{ @"ok": @NO, @"route": @"worse_query", @"detail": detail };
    }
    // hotd0g 不仅需要 VoiceShortcuts XPC 响应，还需要 iCloud 云盘目录作为书签载体（见 FPCarrier）。
    // 只测 hd_connect 会在「未开启 iCloud 云盘」时误报已连接，实际授权全部 no carrier。
    NSDictionary *st = [self hotd0gPrereqStatus];
    BOOL ok = [st[@"ok"] boolValue];
    NSString *detail;
    if (ok) {
        detail = @"xpc=ok iCloud云盘=ok";
    } else if (![st[@"xpc"] boolValue]) {
        detail = [NSString stringWithFormat:@"VoiceShortcuts 未响应：%@", st[@"error"] ?: @"连接失败"];
    } else {
        detail = st[@"error"] ?: @"iCloud 云盘未开启或不可用";
    }
    if (!ok) ZBDebugLog(@"probe hotd0g failed: %@", detail);
    return @{ @"ok": @(ok), @"route": @"hotd0g", @"detail": detail };
}

#pragma mark 容器定位（委托 ZBBackend）

- (NSString *)containerForBundle:(NSString *)bundleID log:(NSMutableString *)log {
    return [ZBBackend.shared containerForBundle:bundleID log:log];
}

- (NSString *)fastContainerForBundle:(NSString *)bundleID log:(NSMutableString *)log {
    return [ZBBackend.shared fastContainerForBundle:bundleID log:log];
}

#pragma mark App Group（委托 ZBBackend）

- (NSArray<NSString *> *)entitledAppGroups { return [ZBBackend.shared entitledAppGroups]; }
- (NSString *)resolvedAppGroup { return [ZBBackend.shared resolvedAppGroup]; }

#pragma mark 诊断

- (NSString *)diagnostic {
    return [NSString stringWithFormat:@"IoSBosed(S2) providers=%lu · %@",
            (unsigned long)self.providers.count, [ZBBackend.shared diagnostic]];
}

@end
