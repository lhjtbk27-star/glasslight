//
//  ZBTikTokStore.m
//  直板也要玻璃 —— TikTok 液态玻璃（com.zhiliaoapp.musically，按 48.2.0 MusicallyCore 字符串与反汇编整理）
//
//  当前版本只读：inspect 仅扫描容器内配置并写入操作日志，不写目标文件，也不向本 App
//  复制样本或报告。旧版本留下的原始配置备份仍可通过 restore 还原。
//

#import "ZBStores.h"
#import "ZBBackend.h"
#import <sys/stat.h>
#import <sqlite3.h>

static NSString *const kTTBundle = @"com.zhiliaoapp.musically";
static NSString *const kTTBackupName = @"TikTok";
static NSString *const kTTABDomain = @"com.aweme.AWEStorage.foundation";
static NSString *const kTTRowKeyPersist = @"com.aweme.abtestManager.persistDataKey";
static NSString *const kTTRowKeySettings = @"aweme.snssdk.com.v1.settings";
static NSString *const kTTRowKeyLibraGroup = @"com.aweme.TTKLibraCommonManager.groupData";
static NSString *const kTTLibraChunkRel = @"Documents/infra-filestorage/ab_chunk/regular/com.aweme.TTKLibraCommonManager.groupData.chunk";
static NSString *const kTTLibraMetaRel = @"Documents/infra-filestorage/ab_chunk/regular/__metadata";
#define TT_SQLITE_TRANSIENT ((sqlite3_destructor_type)-1)

static NSArray<NSString *> *TTMarkers(void) {
    return @[@"ttk_tabbar_liquid_glass", @"tux_liquid_glass", @"liquid_glass_tabbar",
             @"uses_liquid_glass_tabbar", @"is_liquid_glass_tab_bar_allowed", @"ttk_tabbar_"];
}

#pragma mark - 只读查找

/// 递归收集字典中所有命中键（key 名包含 liquid_glass 的键及其路径）。
static void TTCollectGlassKeys(id obj, NSString *path, NSMutableArray<NSString *> *out, NSUInteger depth) {
    if (depth > 8 || out.count > 400) return;
    if ([obj isKindOfClass:NSDictionary.class]) {
        NSDictionary *d = (NSDictionary *)obj;
        for (id k in d) {
            if (![k isKindOfClass:NSString.class]) continue;
            NSString *ks = (NSString *)k;
            NSString *sub = path.length ? [NSString stringWithFormat:@"%@.%@", path, ks] : ks;
            if ([ks.lowercaseString containsString:@"liquid_glass"] || [ks.lowercaseString containsString:@"liquidglass"]) {
                id v = d[k];
                if ([v isKindOfClass:NSNumber.class] || [v isKindOfClass:NSString.class]) {
                    [out addObject:[NSString stringWithFormat:@"%@=%@", sub, v]];
                } else {
                    [out addObject:[NSString stringWithFormat:@"%@=<%@>", sub, NSStringFromClass([v class])]];
                }
                if (out.count > 400) return;
            }
            id v = d[k];
            if ([v isKindOfClass:NSDictionary.class] || [v isKindOfClass:NSArray.class]) {
                TTCollectGlassKeys(v, sub, out, depth + 1);
            }
        }
    } else if ([obj isKindOfClass:NSArray.class]) {
        NSArray *a = (NSArray *)obj;
        NSUInteger i = 0;
        for (id v in a) {
            if (i >= 50) break;
            if ([v isKindOfClass:NSDictionary.class] || [v isKindOfClass:NSArray.class]) {
                TTCollectGlassKeys(v, [NSString stringWithFormat:@"%@[%lu]", path, (unsigned long)i], out, depth + 1);
            }
            i++;
        }
    }
}

static BOOL TTDataContainsAny(NSData *data, NSArray<NSData *> *markers) {
    if (!data.length) return NO;
    for (NSData *m in markers) {
        if ([data rangeOfData:m options:0 range:NSMakeRange(0, data.length)].location != NSNotFound) return YES;
    }
    return NO;
}

static NSData *TTMarkerData(NSString *s) { return [s dataUsingEncoding:NSUTF8StringEncoding]; }

/// 按扩展名/魔数解析 plist 或 JSON，返回容器对象（失败返回 nil，类型通过 kindOut 给出）。
static id TTParseConfig(NSData *data, NSString *ext, NSString **kindOut) {
    if (!data.length) return nil;
    const uint8_t *b = data.bytes;
    BOOL looksPlist = (data.length >= 6 && memcmp(b, "bplist", 6) == 0);
    BOOL looksXML = (data.length >= 5 && memcmp(b, "<?xml", 5) == 0);
    if (looksPlist || looksXML || [ext isEqualToString:@"plist"]) {
        NSError *err = nil;
        id obj = [NSPropertyListSerialization propertyListWithData:data
                                                           options:0
                                                            format:NULL error:&err];
        if (obj && ([obj isKindOfClass:NSDictionary.class] || [obj isKindOfClass:NSArray.class])) {
            if (kindOut) *kindOut = looksPlist ? @"bplist" : @"plist";
            return obj;
        }
        if (looksPlist || looksXML) return nil;
    }
    id js = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if ([js isKindOfClass:NSDictionary.class] || [js isKindOfClass:NSArray.class]) {
        if (kindOut) *kindOut = @"json";
        return js;
    }
    return nil;
}

static BOOL TTFileIsRegular(NSString *path, unsigned long long *sizeOut) {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) return NO;
    if ((st.st_mode & S_IFMT) != S_IFREG) return NO;
    if (sizeOut) *sizeOut = (unsigned long long)st.st_size;
    return YES;
}

#pragma mark - Store

@implementation ZBTikTokStore

+ (void)grantSubpaths:(NSString *)container backend:(ZBBackend *)be {
    [be grantAccess:container];
    for (NSString *rel in @[@"Documents", @"Library", @"Library/Preferences", @"Library/Caches", @"Library/Application Support",
                            @"Library/AWEStorage", @"Library/AWEDataLayer", @"Library/PIAMMKV", @"Library/TTMStrategyPlatform", @"tmp"]) {
        [be grantAccess:[container stringByAppendingPathComponent:rel]];
    }
}

/// 只读扫描容器：返回匹配文件数组（每项：rel/size/kind/keys），不写任何文件。
+ (NSArray<NSDictionary *> *)scanContainer:(NSString *)container log:(NSMutableString *)log {
    ZBBackend *be = [ZBBackend shared];
    [self grantSubpaths:container backend:be];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSDictionary *> *results = [NSMutableArray array];
    NSMutableString *report = [NSMutableString string];
    [report appendFormat:@"TikTok 扫描 %@\ncontainer=%@\n", ZBTimestamp(), container];

    NSArray *rootItems = [fm contentsOfDirectoryAtPath:container error:nil];
    [report appendFormat:@"root: %@\n", [[rootItems sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "]];
    NSArray *libItems = [fm contentsOfDirectoryAtPath:[container stringByAppendingPathComponent:@"Library"] error:nil];
    [report appendFormat:@"Library: %@\n", [[libItems sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "]];

    // 1) Library/Preferences：逐个解析，找玻璃键
    NSString *prefsDir = [container stringByAppendingPathComponent:@"Library/Preferences"];
    NSArray *prefFiles = [fm contentsOfDirectoryAtPath:prefsDir error:nil];
    [report appendFormat:@"Preferences files: %@\n", [[prefFiles sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "]];
    for (NSString *name in prefFiles) {
        if (![name hasSuffix:@".plist"]) continue;
        NSString *path = [prefsDir stringByAppendingPathComponent:name];
        unsigned long long sz = 0;
        if (!TTFileIsRegular(path, &sz) || sz > 8 * 1024 * 1024) continue;
        NSData *data = ZBReadData(path, nil);
        NSString *kind = nil;
        id obj = TTParseConfig(data, @"plist", &kind);
        if (!obj) { [report appendFormat:@"  %@: 解析失败 (%llu bytes)\n", name, sz]; continue; }
        NSMutableArray<NSString *> *glass = [NSMutableArray array];
        TTCollectGlassKeys(obj, @"", glass, 0);
        NSDictionary *dict = [obj isKindOfClass:NSDictionary.class] ? (NSDictionary *)obj : @{};
        NSArray *topKeys = [[dict allKeys] sortedArrayUsingSelector:@selector(compare:)];
        [report appendFormat:@"  %@: kind=%@ keys=%lu size=%llu\n", name, kind ?: @"?", (unsigned long)topKeys.count, sz];
        if (topKeys.count <= 400) [report appendFormat:@"    top: %@\n", [topKeys componentsJoinedByString:@", "]];
        else [report appendFormat:@"    top(first400): %@ ...\n", [[topKeys subarrayWithRange:NSMakeRange(0, 400)] componentsJoinedByString:@", "]];
        if ([name isEqualToString:@"com.zhiliaoapp.musically.plist"]) {
            id hy = dict[@"__hybrid.swift.abtest.storage.key__"];
            if ([hy isKindOfClass:NSData.class]) {
                NSData *hd = (NSData *)hy;
                BOOL contains = TTDataContainsAny(hd, @[TTMarkerData(@"liquid_glass")]);
                [report appendFormat:@"    hybridAB.storage: %lu bytes, contains liquid_glass=%d\n", (unsigned long)hd.length, contains];
            }
        }
        if (glass.count) {
            [report appendFormat:@"    glassKeys(%lu): %@\n", (unsigned long)glass.count, [[glass subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)40, glass.count))] componentsJoinedByString:@", "]];
            NSDictionary *item = @{@"rel": [@"Library/Preferences" stringByAppendingPathComponent:name],
                                   @"size": @(sz), @"kind": kind ?: @"plist", @"keys": glass};
            [results addObject:item];
        }
    }

    // 2) 遍历设置类文件
    NSMutableArray<NSData *> *markers = [NSMutableArray array];
    for (NSString *mk in TTMarkers()) [markers addObject:TTMarkerData(mk)];
    NSSet *mediaExt = [NSSet setWithArray:@[@"jpg", @"jpeg", @"png", @"gif", @"webp", @"heic", @"mp4", @"mov", @"m4v", @"mp3", @"m4a", @"aac", @"caf", @"wav", @"ttf", @"otf", @"ttc", @"car", @"nib", @"metallib", @"zip", @"gz", @"7z", @"apk", @"ipa", @"pdf"]];
    NSSet *skipDirs = [NSSet setWithArray:@[@"Gecko", @"WebKit", @"Snapshots", @"HTTPStorages", @"Cookies", @"SplashBoard",
                                            @"Saved Application State", @"Heimdallr", @"IESWebViewMonitorX", @"alog", @"Jato", @"TTEGKHome", @"Minis", @"TouchPoint", @"Pitaya"]];
    NSArray *roots = @[@"Documents", @"Library/Preferences", @"Library/Caches", @"Library/Application Support", @"Library/AWEStorage", @"Library/AWEDataLayer", @"Library/AWEResource", @"Library/PIAMMKV", @"Library/TTMStrategyPlatform", @"Library/ttnet_storage", @"Library/TTKImitatorDB", @"Library/passportStorage", @"Library/TTKDirectoryForBDUGSync"];
    __block NSUInteger visited = 0, candidates = 0, scanned = 0;
    __block unsigned long long scannedBytes = 0;
    NSMutableSet<NSString *> *seenPaths = [NSMutableSet set];
    for (NSDictionary *existing in results) {
        NSString *rel = existing[@"rel"];
        if (rel.length) [seenPaths addObject:rel];
    }

    for (NSString *rootRel in roots) {
        NSString *root = [container stringByAppendingPathComponent:rootRel];
        if (!ZBFileExists(root)) continue;
        NSMutableArray<NSArray *> *stack = [NSMutableArray arrayWithObject:@[root, @0]];
        while (stack.count && visited < 12000 && scannedBytes < 400ULL * 1024 * 1024) {
            NSArray *top = stack.lastObject; [stack removeLastObject];
            NSString *dir = top[0]; NSUInteger depth = [top[1] unsignedIntegerValue];
            NSArray *items = [fm contentsOfDirectoryAtPath:dir error:nil];
            if (!items) continue;
            for (NSString *name in items) {
                if (visited++ > 12000) break;
                if ([name hasPrefix:@"."]) continue;
                NSString *p = [dir stringByAppendingPathComponent:name];
                unsigned long long sz = 0;
                BOOL reg = TTFileIsRegular(p, &sz);
                NSString *rel = [p substringFromIndex:container.length + 1];
                if (!reg) {
                    if (depth < 6 && ![skipDirs containsObject:name]) {
                        [stack addObject:@[p, @(depth + 1)]];
                    }
                    continue;
                }
                if (sz < 8 || sz > 20 * 1024 * 1024) continue;
                NSString *lower = name.lowercaseString;
                NSString *ext = [lower pathExtension];
                if ([mediaExt containsObject:ext]) continue;
                BOOL nameHit = [lower containsString:@"setting"] || [lower containsString:@"config"] ||
                               [lower containsString:@"abtest"] || [lower containsString:@"feature"] ||
                               [lower containsString:@"experiment"] || [lower containsString:@"preference"] ||
                               [lower containsString:@"liquid"] || [lower containsString:@"mmkv"] || [lower containsString:@"storage"];
                NSSet *candExt = [NSSet setWithArray:@[@"plist", @"json", @"txt", @"dat", @"config", @"cfg", @"conf", @"kv", @"mmkv", @"xml", @"ini", @"storage", @"bin", @"cache", @"db", @"sqlite"]];
                if (sz > 3 * 1024 * 1024 && ![candExt containsObject:ext] && !nameHit) continue;
                if (candidates >= 2500) continue;
                candidates++;
                NSData *data = ZBReadData(p, nil);
                if (!data.length) continue;
                scanned++; scannedBytes += data.length;
                BOOL hit = NO;
                for (NSData *mk in markers) {
                    if ([data rangeOfData:mk options:0 range:NSMakeRange(0, data.length)].location != NSNotFound) { hit = YES; break; }
                }
                if (!hit) continue;
                if ([seenPaths containsObject:rel]) continue;
                [seenPaths addObject:rel];
                NSString *kind = nil;
                id obj = TTParseConfig(data, ext, &kind);
                NSMutableArray<NSString *> *glass = [NSMutableArray array];
                if (obj) TTCollectGlassKeys(obj, @"", glass, 0);
                [report appendFormat:@"MATCH %@ size=%llu kind=%@ parsed=%@ glassKeys=%lu\n", rel, sz, kind ?: @"?", obj ? @"yes" : @"no", (unsigned long)glass.count];
                if (glass.count) [report appendFormat:@"    keys: %@\n", [[glass subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)30, glass.count))] componentsJoinedByString:@", "]];
                NSDictionary *item = @{@"rel": rel, @"size": @(sz), @"kind": kind ?: @"binary", @"keys": glass};
                [results addObject:item];
            }
        }
    }
    [report appendFormat:@"visited=%lu candidates=%lu scanned=%lu scannedBytes=%llu matches=%lu\n", (unsigned long)visited, (unsigned long)candidates, (unsigned long)scanned, scannedBytes, (unsigned long)results.count];
    ZBDebugLog(@"TikTok scan: visited=%lu candidates=%lu scanned=%lu bytes=%llu matches=%lu", (unsigned long)visited, (unsigned long)candidates, (unsigned long)scanned, scannedBytes, (unsigned long)results.count);
    [log appendString:report];
    return results;
}

+ (ZBResult *)inspectWithLog:(NSMutableString *)log {
    [log appendString:@"正在检查 TikTok 配置（只读，不写入任何文件）…\n"];
    ZBBackend *be = [ZBBackend shared];
    NSString *container = [be containerForBundle:kTTBundle log:log];
    if (!container) {
        return ZBRes(NO, @"未找到 TikTok（com.zhiliaoapp.musically），请先安装并打开一次。", log, @{});
    }
    [log appendFormat:@"容器：%@\n", container];
    NSArray<NSDictionary *> *items = [self scanContainer:container log:log];
    // 开启状态：旧备份存在，或配置里出现 ttk_tabbar_liquid_glass_enabled=true/1
    BOOL enabled = [self hasABMarkers];
    NSMutableString *summary = [NSMutableString string];
    for (NSDictionary *it in items) {
        for (NSString *k in it[@"keys"]) {
            if ([k hasPrefix:@"ttk_tabbar_liquid_glass_enabled="]) {
                NSString *val = [[k componentsSeparatedByString:@"="] lastObject].lowercaseString;
                if (![val isEqualToString:@"0"] && ![val isEqualToString:@"false"]) enabled = YES;
            }
        }
        if (summary.length < 300) [summary appendFormat:@"%@(%@) ", it[@"rel"], it[@"kind"]];
    }
    NSString *msg = items.count
        ? [NSString stringWithFormat:@"已定位 %lu 个 TikTok 配置文件：%@（当前版本仅只读检查，不写入）", (unsigned long)items.count, summary]
        : @"已扫描 TikTok 容器，暂未发现液态玻璃配置键（当前版本仅只读检查，不写入）";
    return ZBRes(YES, msg, log, @{@"enabled": @(enabled), @"container": container, @"matches": @(items.count)});
}

+ (NSString *)manifestPath {
    return [ZBBackupDir(kTTBackupName) stringByAppendingPathComponent:@"manifest.plist"];
}

+ (BOOL)hasABMarkers {
    NSArray *names = @[@"ab_persistDataKey.orig", @"ab_settings.orig", @"libra_groupData_sqlite.orig",
                       @"libra_groupData.chunk.orig", @"libra_metadata.orig"];
    for (NSString *n in names) {
        if (ZBFileExists([ZBBackupDir(kTTBackupName) stringByAppendingPathComponent:n])) return YES;
    }
    return NO;
}

/// 把一段数据写回 TikTok 的 AWEStorage 统一存储（UnifyStorage.sqlite 的 UNIFYTABLE 行）。
/// 仅用于还原旧备份：写入后回读校验，失败自动回滚。
+ (BOOL)writeBlob:(NSData *)blob rowKey:(NSString *)rowKey backupName:(NSString *)backupName
        container:(NSString *)container log:(NSMutableString *)log errorOut:(NSString **)errOut {
    if (!blob.length) { if (errOut) *errOut = @"待写入数据为空"; return NO; }
    ZBBackend *be = [ZBBackend shared];
    NSString *storageDir = [container stringByAppendingPathComponent:@"Library/AWEStorage"];
    NSString *dbPath = [storageDir stringByAppendingPathComponent:@"UnifyStorage.sqlite"];
    [be grantAccess:storageDir];
    [be grantAccess:dbPath];
    [be grantAccess:[dbPath stringByAppendingString:@"-wal"]];
    [be grantAccess:[dbPath stringByAppendingString:@"-shm"]];
    if (!ZBFileExists(dbPath)) { if (errOut) *errOut = @"未找到 UnifyStorage.sqlite"; return NO; }
    NSString *backupPath = [ZBBackupDir(kTTBackupName) stringByAppendingPathComponent:backupName];

    sqlite3 *db = NULL;
    int rc = sqlite3_open_v2(dbPath.fileSystemRepresentation, &db, SQLITE_OPEN_READWRITE, NULL);
    if (rc != SQLITE_OK || !db) {
        NSString *msg = [NSString stringWithFormat:@"打开 UnifyStorage.sqlite 失败 rc=%d %s", rc, db ? sqlite3_errmsg(db) : "null"];
        [log appendFormat:@"AB[%@]: %@\n", rowKey, msg];
        if (errOut) *errOut = msg;
        if (db) sqlite3_close(db);
        return NO;
    }
    sqlite3_busy_timeout(db, 3000);

    NSData *cur = nil;
    sqlite3_stmt *st = NULL;
    if (sqlite3_prepare_v2(db, "SELECT DATA FROM UNIFYTABLE WHERE DOMAIN=?1 AND KEY=?2", -1, &st, NULL) == SQLITE_OK) {
        sqlite3_bind_text(st, 1, kTTABDomain.UTF8String, -1, TT_SQLITE_TRANSIENT);
        sqlite3_bind_text(st, 2, rowKey.UTF8String, -1, TT_SQLITE_TRANSIENT);
        if (sqlite3_step(st) == SQLITE_ROW) {
            const void *b = sqlite3_column_blob(st, 0);
            int n = sqlite3_column_bytes(st, 0);
            if (b && n > 0) cur = [NSData dataWithBytes:b length:(NSUInteger)n];
        }
        sqlite3_finalize(st);
    }
    if (!cur.length) {
        NSString *msg = [NSString stringWithFormat:@"UnifyStorage 中未找到行 %@", rowKey];
        [log appendFormat:@"AB[%@]: %@ (%s)\n", rowKey, msg, sqlite3_errmsg(db)];
        if (errOut) *errOut = msg;
        sqlite3_close(db);
        return NO;
    }
    [log appendFormat:@"AB[%@]: 当前数据 %lu 字节，待写入 %lu 字节\n", rowKey,
     (unsigned long)cur.length, (unsigned long)blob.length];
    if (!ZBFileExists(backupPath)) {
        [cur writeToFile:backupPath atomically:YES];
        [log appendFormat:@"AB[%@]: 已备份原始行数据\n", rowKey];
    }

    BOOL wrote = NO;
    sqlite3_exec(db, "BEGIN IMMEDIATE", NULL, NULL, NULL);
    rc = sqlite3_prepare_v2(db, "UPDATE UNIFYTABLE SET DATA=?1 WHERE DOMAIN=?2 AND KEY=?3", -1, &st, NULL);
    if (rc == SQLITE_OK) {
        sqlite3_bind_blob(st, 1, blob.bytes, (int)blob.length, TT_SQLITE_TRANSIENT);
        sqlite3_bind_text(st, 2, kTTABDomain.UTF8String, -1, TT_SQLITE_TRANSIENT);
        sqlite3_bind_text(st, 3, rowKey.UTF8String, -1, TT_SQLITE_TRANSIENT);
        rc = sqlite3_step(st);
        sqlite3_finalize(st);
        if (rc == SQLITE_DONE && sqlite3_changes(db) > 0) {
            if (sqlite3_exec(db, "COMMIT", NULL, NULL, NULL) == SQLITE_OK) wrote = YES;
        } else {
            [log appendFormat:@"AB[%@]: UPDATE 失败 rc=%d (%s)\n", rowKey, rc, sqlite3_errmsg(db)];
        }
    } else {
        [log appendFormat:@"AB[%@]: 准备 UPDATE 失败 (%s)\n", rowKey, sqlite3_errmsg(db)];
    }
    if (!wrote) sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);

    BOOL verified = NO;
    if (wrote) {
        NSData *back = nil;
        if (sqlite3_prepare_v2(db, "SELECT DATA FROM UNIFYTABLE WHERE DOMAIN=?1 AND KEY=?2", -1, &st, NULL) == SQLITE_OK) {
            sqlite3_bind_text(st, 1, kTTABDomain.UTF8String, -1, TT_SQLITE_TRANSIENT);
            sqlite3_bind_text(st, 2, rowKey.UTF8String, -1, TT_SQLITE_TRANSIENT);
            if (sqlite3_step(st) == SQLITE_ROW) {
                const void *b = sqlite3_column_blob(st, 0);
                int n = sqlite3_column_bytes(st, 0);
                if (b && n > 0) back = [NSData dataWithBytes:b length:(NSUInteger)n];
            }
            sqlite3_finalize(st);
        }
        verified = back && [back isEqualToData:blob];
        if (verified) {
            sqlite3_exec(db, "PRAGMA wal_checkpoint(PASSIVE)", NULL, NULL, NULL);
            [log appendFormat:@"AB[%@]: 写入并回读校验成功\n", rowKey];
        } else {
            [log appendFormat:@"AB[%@]: 回读校验失败，尝试回滚\n", rowKey];
            sqlite3_exec(db, "BEGIN IMMEDIATE", NULL, NULL, NULL);
            if (sqlite3_prepare_v2(db, "UPDATE UNIFYTABLE SET DATA=?1 WHERE DOMAIN=?2 AND KEY=?3", -1, &st, NULL) == SQLITE_OK) {
                sqlite3_bind_blob(st, 1, cur.bytes, (int)cur.length, TT_SQLITE_TRANSIENT);
                sqlite3_bind_text(st, 2, kTTABDomain.UTF8String, -1, TT_SQLITE_TRANSIENT);
                sqlite3_bind_text(st, 3, rowKey.UTF8String, -1, TT_SQLITE_TRANSIENT);
                sqlite3_step(st);
                sqlite3_finalize(st);
            }
            sqlite3_exec(db, "COMMIT", NULL, NULL, NULL);
        }
    }
    sqlite3_close(db);
    if (!verified && errOut) *errOut = wrote ? [NSString stringWithFormat:@"%@ 回读校验失败", rowKey] : [NSString stringWithFormat:@"%@ 写入失败", rowKey];
    return verified;
}

+ (ZBResult *)restoreLog:(NSMutableString *)log {
    [log appendString:@"正在恢复 TikTok 原始配置…\n"];
    ZBBackend *be = [ZBBackend shared];
    NSString *container = [be containerForBundle:kTTBundle log:log];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *backupDir = ZBBackupDir(kTTBackupName);
    NSArray *manifest = [NSArray arrayWithContentsOfFile:[self manifestPath]];
    if (!manifest.count) manifest = @[];
    BOOL hasAny = (manifest.count > 0);
    NSUInteger failCount = 0, restoredCount = 0;

    // 1) AWEStorage 行与 Libra 行的原始数据
    NSArray *rowJobs = @[
        @[@"ab_persistDataKey.orig", kTTRowKeyPersist],
        @[@"ab_settings.orig", kTTRowKeySettings],
        @[@"libra_groupData_sqlite.orig", kTTRowKeyLibraGroup],
    ];
    for (NSArray *job in rowJobs) {
        NSString *key = job[1], *bkName = job[0];
        NSString *bk = [backupDir stringByAppendingPathComponent:bkName];
        if (!ZBFileExists(bk)) continue;
        hasAny = YES;
        NSData *orig = [NSData dataWithContentsOfFile:bk];
        if (!orig.length) { failCount++; [log appendFormat:@"%@: 备份为空\n", key]; continue; }
        if (!container) { failCount++; [log appendFormat:@"%@: 未找到 TikTok 容器\n", key]; continue; }
        NSString *err = nil;
        if ([self writeBlob:orig rowKey:key backupName:bkName container:container log:log errorOut:&err]) {
            [fm removeItemAtPath:bk error:nil];
            restoredCount++;
            [log appendFormat:@"AB[%@]: 已恢复原始行数据\n", key];
        } else {
            failCount++;
            [log appendFormat:@"AB[%@]: 恢复失败 %@\n", key, err ?: @"?"];
        }
    }

    // 2) Libra groupData 块与 __metadata
    NSArray *chunkJobs = @[
        @[kTTLibraChunkRel, @"libra_groupData.chunk.orig", @"Libra groupData 块"],
        @[kTTLibraMetaRel, @"libra_metadata.orig", @"Libra metadata"],
    ];
    for (NSArray *job in chunkJobs) {
        NSString *rel = job[0], *bkName = job[1], *label = job[2];
        NSString *bk = [backupDir stringByAppendingPathComponent:bkName];
        if (!ZBFileExists(bk)) continue;
        hasAny = YES;
        NSData *orig = [NSData dataWithContentsOfFile:bk];
        NSString *dst = container ? [container stringByAppendingPathComponent:rel] : nil;
        if (!orig.length || !dst) { failCount++; [log appendFormat:@"%@: 备份或容器缺失\n", label]; continue; }
        [be grantAccess:[dst stringByDeletingLastPathComponent]];
        BOOL ok = ZBWritePreserve(dst, orig, nil);
        BOOL verify = ok && [ZBReadData(dst, nil) isEqualToData:orig];
        if (verify) {
            [fm removeItemAtPath:bk error:nil];
            restoredCount++;
            [log appendFormat:@"%@: 已恢复\n", label];
        } else {
            failCount++;
            [log appendFormat:@"%@: 恢复失败\n", label];
        }
    }

    // 3) manifest 记录的文件（容器 UUID 可能变化：用当前 container + rel 重新拼接；备份按文件名在当前备份目录查找）
    for (NSDictionary *m in manifest) {
        hasAny = YES;
        NSString *rel = m[@"rel"];
        NSString *bkName = [m[@"backup"] lastPathComponent];
        NSString *bk = bkName.length ? [backupDir stringByAppendingPathComponent:bkName] : nil;
        NSData *orig = bk ? [NSData dataWithContentsOfFile:bk] : nil;
        if (!orig.length) { failCount++; [log appendFormat:@"%@: 备份缺失\n", rel]; continue; }
        NSString *dst = container ? [container stringByAppendingPathComponent:rel] : nil;
        if (!dst) { failCount++; [log appendFormat:@"%@: 未找到容器\n", rel]; continue; }
        [be grantAccess:[dst stringByDeletingLastPathComponent]];
        BOOL ok = ZBWritePreserve(dst, orig, nil);
        BOOL verify = ok && [ZBReadData(dst, nil) isEqualToData:orig];
        if (verify) {
            restoredCount++;
            [fm removeItemAtPath:bk error:nil];
            [log appendFormat:@"%@: 已恢复\n", rel];
        } else {
            failCount++;
            [log appendFormat:@"%@: 恢复失败\n", rel];
        }
    }

    if (!hasAny) return ZBRes(NO, @"尚未保存 TikTok 原始配置备份", log, @{});
    if (failCount) return ZBRes(NO, @"TikTok 原始配置恢复未完全成功", log, @{@"enabled": @YES});
    [fm removeItemAtPath:[self manifestPath] error:nil];
    return ZBRes(YES, @"已恢复 TikTok 原始配置，请完全退出 TikTok 后重新打开", log, @{@"enabled": @NO, @"restored": @(restoredCount)});
}

@end
