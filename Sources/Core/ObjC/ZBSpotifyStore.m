//
//  ZBSpotifyStore.m
//  直板也要玻璃 —— Spotify 9.2.10 调研与实验性底栏玻璃注入
//
//  通过 hotd0g（ZBBackend / ISBBridge）访问 Spotify 数据容器与 App Group 容器：
//   * inspect（probeLog）：只读递归列出文件并搜索远程配置相关关键字
//     （is_liquid_glass_tab_bar_enabled 等），把命中文件副本、上下文与文件清单
//     导出到本 App Documents/SpotifyProbe/，并报告当前 RC 注入状态；
//   * enable（injectLog）：备份原始文件后，向 remote-config/auth 与 unauth 的
//     GranularConfiguration、PersistentCache/Users/<uid>/properties.bin、
//     NSURLCache 中 remote-config 响应体以及偏好 plist 写入
//     ios-navigationui-tabbar-impl.is_liquid_glass_tab_bar_enabled = true；
//   * restore（restoreLog）：按 Documents/SpotifyProbe/rc_backup/manifest.plist
//     与每份原始备份回读还原。
//

#import "ZBStores.h"
#import "ZBBackend.h"
#import <string.h>
#import <sys/stat.h>

static NSString *const kSPBundle = @"com.spotify.client";
static NSString *const kSPPrimaryTerm = @"is_liquid_glass_tab_bar_enabled";
static NSString *const kSPProbeDirName = @"SpotifyProbe";
static NSString *const kSPBuildTag = @"spotify-v3-20261228-nsurlcache";

static const NSUInteger kSPMaxFileBytes = 24 * 1024 * 1024;        // 单文件内容搜索上限
static const unsigned long long kSPMaxScanBytes = 600ULL * 1024 * 1024; // 单次总扫描上限
static const NSUInteger kSPMaxFiles = 15000;                        // 枚举文件数上限
static const NSUInteger kSPMaxSamples = 64;                         // 样本文件数量上限
static const NSUInteger kSPMaxSampleBytes = 8 * 1024 * 1024;        // 单个样本大小上限

static NSArray<NSString *> *SPMarkerTerms(void) {
    return @[
        @"is_liquid_glass_tab_bar_enabled",
        @"ios-navigationui-tabbar-impl",
        @"assigned_values",
        @"assignedValues",
        @"RemoteConfigurationSDK",
        @"product-state.txt",
        @"remote-config-resolver",
        @"RCCLocalOverridesStorage",
        @"remote-config",
        @"liquid_glass",
        @"tab_bar",
    ];
}

static NSString *SPRelPath(NSString *root, NSString *path) {
    if ([path hasPrefix:root]) {
        NSString *rel = [path substringFromIndex:root.length];
        while ([rel hasPrefix:@"/"]) rel = [rel substringFromIndex:1];
        return rel;
    }
    return path.lastPathComponent ?: path;
}

static NSString *SPSanitizeSampleName(NSUInteger index, NSString *rel) {
    NSMutableString *s = [NSMutableString stringWithFormat:@"%03lu_", (unsigned long)index];
    for (NSUInteger i = 0; i < rel.length && s.length < 150; i++) {
        unichar c = [rel characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
            c == '.' || c == '-' || c == '_') {
            [s appendFormat:@"%C", c];
        } else {
            [s appendString:@"_"];
        }
    }
    return s;
}

static BOOL SPLooksLikeMedia(NSString *ext) {
    static NSSet<NSString *> *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        set = [NSSet setWithArray:@[@"mp3", @"m4a", @"aac", @"flac", @"ogg", @"opus", @"wav", @"caf",
                                    @"mp4", @"m4v", @"mov", @"mkv", @"webm", @"m3u8", @"ts",
                                    @"jpg", @"jpeg", @"png", @"gif", @"webp", @"heic", @"heif", @"bmp",
                                    @"ttf", @"otf", @"woff", @"woff2", @"zip", @"gz", @"ipa", @"dylib", @"so"]];
    });
    return ext.length && [set containsObject:ext.lowercaseString];
}

static NSString *SPFileFormat(NSData *data) {
    if (data.length >= 8 && memcmp(data.bytes, "bplist00", 8) == 0) return @"binary plist";
    if (data.length >= 16 && memcmp(data.bytes, "SQLite format 3", 15) == 0) return @"SQLite";
    if (data.length >= 2) {
        const uint8_t *b = data.bytes;
        NSUInteger i = 0;
        while (i < data.length && i < 8 && (b[i] == ' ' || b[i] == '\t' || b[i] == '\r' || b[i] == '\n')) i++;
        if (i < data.length) {
            if (b[i] == '{' || b[i] == '[') return @"JSON/文本";
            if (b[i] == '<') return @"XML/文本";
        }
    }
    return @"未知";
}

static NSString *SPMagicHex(NSData *data) {
    NSMutableString *hex = [NSMutableString string];
    NSUInteger n = MIN(data.length, (NSUInteger)8);
    const uint8_t *b = data.bytes;
    for (NSUInteger i = 0; i < n; i++) [hex appendFormat:@"%02x ", b[i]];
    return hex;
}

/// 在字节中查找 needle，最多记录 maxHits 个偏移。
static NSUInteger SPFindBytes(const uint8_t *bytes, NSUInteger length,
                              const uint8_t *needle, NSUInteger nlen,
                              NSUInteger *offsets, NSUInteger maxHits) {
    NSUInteger count = 0;
    if (nlen == 0 || length < nlen) return 0;
    NSUInteger limit = length - nlen;
    NSUInteger i = 0;
    while (i <= limit) {
        const void *hit = memchr(bytes + i, needle[0], limit - i + 1);
        if (!hit) break;
        NSUInteger pos = (NSUInteger)((const uint8_t *)hit - bytes);
        if (memcmp(bytes + pos, needle, nlen) == 0) {
            if (offsets && count < maxHits) offsets[count] = pos;
            count++;
            i = pos + nlen;
        } else {
            i = pos + 1;
        }
    }
    return count;
}

static NSString *SPContextText(const uint8_t *bytes, NSUInteger length, NSUInteger offset, NSUInteger radius) {
    NSUInteger start = offset > radius ? offset - radius : 0;
    NSUInteger end = MIN(length, offset + radius);
    NSMutableString *s = [NSMutableString string];
    for (NSUInteger i = start; i < end; i++) {
        uint8_t c = bytes[i];
        if (c >= 0x20 && c <= 0x7e) [s appendFormat:@"%c", c];
        else if (c == 0) [s appendString:@"·"];   // 显示 NUL，便于观察二进制/UTF-16 结构
        else [s appendFormat:@"<%02x>", c];
    }
    return s;
}

static NSString *SPISOStamp(NSDate *date) {
    static NSDateFormatter *df;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        df = [NSDateFormatter new];
        df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        df.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    });
    return date ? [df stringFromDate:date] : @"";
}

static NSInteger SPPathPriority(NSString *rel) {
    NSString *low = rel.lowercaseString;
    NSString *ext = rel.pathExtension.lowercaseString;
    NSInteger score = 0;
    if ([rel containsString:@"Library/Preferences"]) score += 40;
    if ([rel containsString:@"Library/Application Support"]) score += 35;
    if ([rel hasPrefix:@"Documents/"]) score += 30;
    if ([rel containsString:@"Library/Caches"]) score += 10;
    NSArray *words = @[@"remote", @"config", @"product-state", @"product_state", @"nebula", @"ucs",
                       @"assigned", @"override", @"rc-", @"rccache", @"rcstorage", @"cachefolder",
                       @"state", @"mmkv", @"storage"];
    for (NSString *w in words) {
        if ([low containsString:w]) { score += 20; break; }
    }
    NSSet *textExts = [NSSet setWithArray:@[@"plist", @"json", @"txt", @"db", @"sqlite", @"sqlite3",
                                            @"pb", @"proto", @"bin", @"dat", @"state", @"mmkv", @"log", @""]];
    if ([textExts containsObject:ext]) score += 15;
    return score;
}

static NSData *SPReadFile(NSString *path) {
    return ZBReadData(path, nil);
}

static void SPScanRoot(NSString *root, NSString *label, NSMutableString *log,
                       NSMutableString *report, NSMutableString *listing,
                       NSMutableDictionary<NSString *, NSNumber *> *markerTotals,
                       NSUInteger *totalFiles, unsigned long long *totalScanBytes,
                       NSUInteger *scannedFiles, NSUInteger *readFailures,
                       NSMutableArray<NSDictionary *> *matchedRecords,
                       NSMutableArray<NSString *> *sampleNotes,
                       NSUInteger *sampleCounter, NSString *samplesDir) {
    NSFileManager *fm = NSFileManager.defaultManager;
    if ([ZBBackend.shared grantAccess:root] < 0) {
        [report appendFormat:@"\n[%s] 无法授权访问：%@\n", label.UTF8String, root];
        return;
    }
    [report appendFormat:@"\n=== 扫描根：%@（%@）\n", label, root];
    NSError *dirErr = nil;
    NSArray<NSString *> *top = [fm contentsOfDirectoryAtPath:root error:&dirErr];
    if (!top) {
        [report appendFormat:@"读取目录失败：%@\n", ZBErrText(dirErr)];
        return;
    }
    [report appendFormat:@"顶层条目：%@\n", [top componentsJoinedByString:@", "]];

    NSArray<NSString *> *keys = @[NSURLIsDirectoryKey, NSURLIsSymbolicLinkKey, NSURLFileSizeKey, NSURLContentModificationDateKey];
    NSMutableArray<NSDictionary *> *files = [NSMutableArray array];
    __block NSError *enumError = nil;
    NSDirectoryEnumerator<NSURL *> *en = [fm enumeratorAtURL:[NSURL fileURLWithPath:root]
                                  includingPropertiesForKeys:keys
                                                     options:0
                                                errorHandler:^BOOL(NSURL *url, NSError *error) {
        if (enumError == nil) enumError = error;
        return YES;
    }];
    NSUInteger seen = 0;
    BOOL truncated = NO;
    for (NSURL *u in en) {
        if (seen >= kSPMaxFiles) { truncated = YES; break; }
        NSNumber *isDir = nil, *isLink = nil, *sizeNum = nil;
        NSDate *modDate = nil;
        [u getResourceValue:&isDir forKey:NSURLIsDirectoryKey error:nil];
        [u getResourceValue:&isLink forKey:NSURLIsSymbolicLinkKey error:nil];
        [u getResourceValue:&sizeNum forKey:NSURLFileSizeKey error:nil];
        [u getResourceValue:&modDate forKey:NSURLContentModificationDateKey error:nil];
        if (isLink.boolValue) {
            if (isDir.boolValue) [en skipDescendants];
            continue;
        }
        NSString *rel = SPRelPath(root, u.path);
        NSInteger depth = (NSInteger)[rel componentsSeparatedByString:@"/"].count;
        if (depth > 14) {
            if (isDir.boolValue) [en skipDescendants];
            continue;
        }
        if (isDir.boolValue) continue;
        seen++;
        unsigned long long size = sizeNum ? sizeNum.unsignedLongLongValue : 0;
        [files addObject:@{@"path": u.path ?: @"", @"rel": rel, @"size": @(size),
                           @"mtime": modDate ?: [NSDate date]}];
        [listing appendFormat:@"%@\t%llu\t%@\n", rel, size, SPISOStamp(modDate)];
    }
    *totalFiles += files.count;
    [report appendFormat:@"枚举文件数：%lu%@\n", (unsigned long)files.count, truncated ? @"（已达上限，后续省略）" : @""];
    if (enumError) [report appendFormat:@"枚举错误（可能部分子目录不可读）：%@\n", ZBErrText(enumError)];

    // 顶层目录概览
    NSMutableDictionary<NSString *, NSMutableArray *> *overview = [NSMutableDictionary dictionary];
    for (NSDictionary *f in files) {
        NSString *rel = f[@"rel"];
        NSString *topName = [rel componentsSeparatedByString:@"/"].firstObject ?: @"(root)";
        if (![rel containsString:@"/"]) topName = @"(root)";
        NSMutableArray *arr = overview[topName];
        if (!arr) { arr = [NSMutableArray arrayWithObjects:@0, @0, nil]; overview[topName] = arr; }
        arr[0] = @([arr[0] unsignedLongLongValue] + 1);
        arr[1] = @([arr[1] unsignedLongLongValue] + [f[@"size"] unsignedLongLongValue]);
    }
    for (NSString *key in [overview.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSArray *arr = overview[key];
        [report appendFormat:@"  %@/：%lu 个文件，%llu B\n", key,
         (unsigned long)[arr[0] unsignedLongLongValue], [arr[1] unsignedLongLongValue]];
    }

    // 按“更像配置文件”的优先级排序后做内容扫描
    [files sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSInteger pa = SPPathPriority(a[@"rel"]), pb = SPPathPriority(b[@"rel"]);
        if (pa != pb) return pa > pb ? NSOrderedAscending : NSOrderedDescending;
        unsigned long long sa = [a[@"size"] unsignedLongLongValue], sb = [b[@"size"] unsignedLongLongValue];
        if (sa != sb) return sa < sb ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"rel"] compare:b[@"rel"]];
    }];

    NSArray<NSString *> *markers = SPMarkerTerms();
    NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *markerData = [NSMutableDictionary dictionary];
    for (NSString *m in markers) markerData[m] = [NSMutableArray array];

    for (NSDictionary *f in files) {
        NSString *path = f[@"path"];
        NSString *rel = f[@"rel"];
        unsigned long long size = [f[@"size"] unsignedLongLongValue];
        NSString *ext = rel.pathExtension.lowercaseString;
        if (size == 0) continue;
        if (SPLooksLikeMedia(ext)) continue;
        if (size > kSPMaxFileBytes) continue;
        if (*totalScanBytes + size > kSPMaxScanBytes) continue;

        @autoreleasepool {
            NSData *data = SPReadFile(path);
            if (!data) { (*readFailures)++; [report appendFormat:@"\n[读取失败] %@（%@，%llu B）\n", rel, label, size]; continue; }
            if (data.length != size && size > 0) size = data.length;
            *totalScanBytes += data.length;
            (*scannedFiles)++;

            const uint8_t *bytes = data.bytes;
            NSUInteger len = data.length;

            NSString *utf8Term = kSPPrimaryTerm;
            NSData *needle8 = [utf8Term dataUsingEncoding:NSUTF8StringEncoding];
            NSData *needle16 = [utf8Term dataUsingEncoding:NSUTF16LittleEndianStringEncoding];
            NSUInteger offsets[16] = {0};
            NSUInteger hits8 = SPFindBytes(bytes, len, needle8.bytes, needle8.length, offsets, 16);
            NSUInteger hits16 = needle16.length ? SPFindBytes(bytes, len, needle16.bytes, needle16.length, NULL, 0) : 0;

            // 标记词计数
            NSMutableDictionary<NSString *, NSNumber *> *markerCounts = [NSMutableDictionary dictionary];
            for (NSString *m in markers) {
                NSData *nd = [m dataUsingEncoding:NSUTF8StringEncoding];
                NSUInteger c = 0;
                if (m == kSPPrimaryTerm || [m isEqualToString:kSPPrimaryTerm]) c = hits8;
                else c = nd.length ? SPFindBytes(bytes, len, nd.bytes, nd.length, NULL, 0) : 0;
                if (c > 0) {
                    markerCounts[m] = @(c);
                    markerTotals[m] = @([markerTotals[m] unsignedLongLongValue] + c);
                    [markerData[m] addObject:rel];
                }
            }

            if (hits8 > 0 || hits16 > 0) {
                NSString *format = SPFileFormat(data);
                NSString *magic = SPMagicHex(data);
                NSMutableString *entry = [NSMutableString string];
                [entry appendFormat:@"\n[命中] %@（%@）\n", rel, label];
                [entry appendFormat:@"  绝对路径：%@\n", path];
                [entry appendFormat:@"  大小：%llu B；修改时间：%@；格式：%@；魔数：%@\n",
                 size, SPISOStamp(f[@"mtime"]), format, magic];
                [entry appendFormat:@"  %@：UTF-8×%lu，UTF-16LE×%lu\n",
                 kSPPrimaryTerm, (unsigned long)hits8, (unsigned long)hits16];
                NSArray *otherKeys = [markerCounts.allKeys sortedArrayUsingSelector:@selector(compare:)];
                if (otherKeys.count) {
                    NSMutableArray *parts = [NSMutableArray array];
                    for (NSString *k in otherKeys) if (![k isEqualToString:kSPPrimaryTerm]) [parts addObject:[NSString stringWithFormat:@"%@×%@", k, markerCounts[k]]];
                    if (parts.count) [entry appendFormat:@"  其他标记：%@\n", [parts componentsJoinedByString:@", "]];
                }
                NSUInteger shown = 0;
                for (NSUInteger i = 0; i < hits8 && i < 4; i++) {
                    [entry appendFormat:@"  上下文 @%lu：%@\n", (unsigned long)offsets[i],
                     SPContextText(bytes, len, offsets[i], 90)];
                    shown++;
                }
                if (hits16 > 0) [entry appendString:@"  （另有 UTF-16LE 编码命中，详见文件副本）\n"];
                // 保存样本
                if (*sampleCounter < kSPMaxSamples && data.length <= kSPMaxSampleBytes) {
                    NSString *name = SPSanitizeSampleName(*sampleCounter, rel);
                    NSString *dst = [samplesDir stringByAppendingPathComponent:name];
                    NSString *note = [NSString stringWithFormat:@"%@\t%@（%@，%llu B）", name, rel, label, size];
                    if ([data writeToFile:dst atomically:YES]) {
                        [sampleNotes addObject:note];
                        [entry appendFormat:@"  样本已保存：samples/%@\n", name];
                    }
                    (*sampleCounter)++;
                }
                [report appendString:entry];
                [matchedRecords addObject:@{@"rel": rel, @"label": label, @"size": @(size),
                                            @"hits8": @(hits8), @"hits16": @(hits16),
                                            @"format": format, @"path": path}];
            } else {
                // 即便未命中主关键词，也留存候选 RC 文件与命中标记词的文件，便于离线分析
                NSString *lowName = rel.lastPathComponent.lowercaseString;
                BOOL underRemoteConfig = [rel containsString:@"remote-config/"];
                BOOL isSpotifyPrefs = [rel isEqualToString:@"Library/Preferences/com.spotify.client.plist"];
                BOOL candidateName = underRemoteConfig || isSpotifyPrefs || markerCounts.count > 0 ||
                                     [lowName containsString:@"product-state"] ||
                                     [lowName containsString:@"remoteconfig"] ||
                                     [lowName containsString:@"remote-config"] ||
                                     [lowName containsString:@"rc-cache"] ||
                                     [lowName containsString:@"rcstorage"] ||
                                     [lowName containsString:@"rccache"] ||
                                     [lowName containsString:@"nebula"] ||
                                     [lowName containsString:@"assigned"] ||
                                     [rel containsString:@".ldb/"] ||
                                     [rel containsString:@"Crashlytics"] ||
                                     [lowName isEqualToString:@"sdk.log"] ||
                                     [lowName isEqualToString:@"prefs"] ||
                                     [rel isEqualToString:@"Library/Application Support/prefs"];
                if (markerCounts.count > 0) {
                    NSMutableArray *parts = [NSMutableArray array];
                    for (NSString *k in [markerCounts.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
                        [parts addObject:[NSString stringWithFormat:@"%@×%@", k, markerCounts[k]]];
                    }
                    [report appendFormat:@"\n[标记命中] %@（%@，%llu B）：%@\n", rel, label, size, [parts componentsJoinedByString:@", "]];
                }
                if (candidateName && *sampleCounter < kSPMaxSamples && data.length <= kSPMaxSampleBytes) {
                    NSString *name = SPSanitizeSampleName(*sampleCounter, rel);
                    NSString *dst = [samplesDir stringByAppendingPathComponent:name];
                    if ([data writeToFile:dst atomically:YES]) {
                        [sampleNotes addObject:[NSString stringWithFormat:@"%@\t%@（%@，%llu B，候选）", name, rel, label, size]];
                        (*sampleCounter)++;
                        [report appendFormat:@"\n[候选样本] %@（%@，%llu B，格式 %@，魔数 %@）\n", rel, label, size, SPFileFormat(data), SPMagicHex(data)];
                    }
                }
            }
        }
    }
}

#pragma mark - RC 注入辅助（GranularConfiguration protobuf）

static NSString *const kSPComponentID = @"ios-navigationui-tabbar-impl";
static NSString *const kSPPropertyName = @"is_liquid_glass_tab_bar_enabled";
static NSString *const kSPProbeBackupDirName = @"rc_backup";

static BOOL SPReadVarintAt(const uint8_t *bytes, NSUInteger length, NSUInteger *pos, uint64_t *out) {
    uint64_t value = 0;
    unsigned shift = 0;
    NSUInteger i = *pos;
    while (i < length) {
        uint8_t byte = bytes[i++];
        if (shift >= 64) return NO;
        value |= ((uint64_t)(byte & 0x7f)) << shift;
        if (!(byte & 0x80)) { *pos = i; *out = value; return YES; }
        shift += 7;
    }
    return NO;
}

static void SPAppendVarint(NSMutableData *data, uint64_t value) {
    uint8_t buf[10];
    NSUInteger i = 0;
    do {
        uint8_t byte = (uint8_t)(value & 0x7f);
        value >>= 7;
        if (value) byte |= 0x80;
        buf[i++] = byte;
    } while (value);
    [data appendBytes:buf length:i];
}

static void SPAppendTag(NSMutableData *data, uint32_t field, uint32_t wire) {
    SPAppendVarint(data, ((uint64_t)field << 3) | (uint64_t)wire);
}

static void SPAppendLenField(NSMutableData *data, uint32_t field, NSData *payload) {
    SPAppendTag(data, field, 2);
    SPAppendVarint(data, payload.length);
    if (payload.length) [data appendData:payload];
}

static void SPAppendVarintField(NSMutableData *data, uint32_t field, uint64_t value) {
    SPAppendTag(data, field, 0);
    SPAppendVarint(data, value);
}

/// 跳过当前字段的值；已知 tag 已读取。返回 NO 表示数据被截断/非法。
static BOOL SPSkipFieldValue(const uint8_t *bytes, NSUInteger length, NSUInteger *pos, uint32_t wire) {
    switch (wire) {
        case 0: { uint64_t v = 0; return SPReadVarintAt(bytes, length, pos, &v); }
        case 1: if (length - *pos < 8) return NO; *pos += 8; return YES;
        case 2: {
            uint64_t len = 0;
            if (!SPReadVarintAt(bytes, length, pos, &len)) return NO;
            if (len > (uint64_t)(length - *pos)) return NO;
            *pos += (NSUInteger)len;
            return YES;
        }
        case 5: if (length - *pos < 4) return NO; *pos += 4; return YES;
        default: return NO;
    }
}

/// 判断某条 AssignedPropertyValue 是否为我们的目标属性。
static BOOL SPEntryHasTarget(const uint8_t *bytes, NSUInteger length) {
    NSUInteger p = 0;
    NSString *component = nil, *name = nil;
    while (p < length) {
        uint64_t tag = 0;
        if (!SPReadVarintAt(bytes, length, &p, &tag)) return NO;
        uint32_t field = (uint32_t)(tag >> 3);
        uint32_t wire = (uint32_t)(tag & 7);
        if (field == 0) return NO;
        if (field == 5 && wire == 2) {
            uint64_t len = 0;
            if (!SPReadVarintAt(bytes, length, &p, &len)) return NO;
            if (len > (uint64_t)(length - p)) return NO;
            component = [[NSString alloc] initWithBytes:bytes + p length:(NSUInteger)len encoding:NSUTF8StringEncoding];
            p += (NSUInteger)len;
        } else if (field == 6 && wire == 2) {
            uint64_t len = 0;
            if (!SPReadVarintAt(bytes, length, &p, &len)) return NO;
            if (len > (uint64_t)(length - p)) return NO;
            name = [[NSString alloc] initWithBytes:bytes + p length:(NSUInteger)len encoding:NSUTF8StringEncoding];
            p += (NSUInteger)len;
        } else {
            if (!SPSkipFieldValue(bytes, length, &p, wire)) return NO;
        }
    }
    return [component isEqualToString:kSPComponentID] && [name isEqualToString:kSPPropertyName];
}

/// 解析顶层 GranularConfiguration：校验合法并返回是否包含目标条目、是否包含任意 entries。
static BOOL SPParseGranular(NSData *data, BOOL *hasTarget, NSUInteger *entryCount) {
    const uint8_t *b = data.bytes;
    NSUInteger n = data.length, p = 0, count = 0;
    BOOL target = NO;
    if (!b || n == 0) return NO;
    while (p < n) {
        uint64_t tag = 0;
        if (!SPReadVarintAt(b, n, &p, &tag)) return NO;
        uint32_t field = (uint32_t)(tag >> 3);
        uint32_t wire = (uint32_t)(tag & 7);
        if (field == 0) return NO;
        if (field == 1 && wire == 2) {
            uint64_t len = 0;
            if (!SPReadVarintAt(b, n, &p, &len)) return NO;
            if (len > (uint64_t)(n - p)) return NO;
            count++;
            if (SPEntryHasTarget(b + p, (NSUInteger)len)) target = YES;
            p += (NSUInteger)len;
        } else if (field == 2 && wire == 0) {
            uint64_t v = 0;
            if (!SPReadVarintAt(b, n, &p, &v)) return NO;
        } else if ((field == 3 || field == 10) && wire == 2) {
            uint64_t len = 0;
            if (!SPReadVarintAt(b, n, &p, &len)) return NO;
            if (len > (uint64_t)(n - p)) return NO;
            p += (NSUInteger)len;
        } else {
            return NO;   // 不是预期的 GranularConfiguration，拒绝修改
        }
    }
    if (hasTarget) *hasTarget = target;
    if (entryCount) *entryCount = count;
    return count > 0;
}

static BOOL SPFileHasTarget(NSString *path) {
    NSData *data = ZBReadData(path, nil);
    if (!data.length) return NO;
    BOOL has = NO;
    if (!SPParseGranular(data, &has, NULL)) return NO;
    return has;
}

/// 在 GranularConfiguration 中追加/更新目标属性为 true；保留其他所有条目与顶层字段。
/// 返回 nil 表示原数据不是合法 GranularConfiguration 或构造失败。
static NSData *SPInjectTarget(NSData *orig, BOOL *alreadyInjected, NSUInteger *oldEntries, NSUInteger *newEntries) {
    const uint8_t *b = orig.bytes;
    NSUInteger n = orig.length, p = 0, count = 0;
    BOOL targetFound = NO;
    BOOL haveGroup = NO, havePolicy = NO;
    uint64_t templateGroup = 0, templatePolicy = 0;
    NSMutableData *entries = [NSMutableData data];
    NSMutableData *tail = [NSMutableData data];
    while (p < n) {
        NSUInteger segStart = p;
        uint64_t tag = 0;
        if (!SPReadVarintAt(b, n, &p, &tag)) return nil;
        uint32_t field = (uint32_t)(tag >> 3);
        uint32_t wire = (uint32_t)(tag & 7);
        if (field == 0) return nil;
        BOOL skip = NO;
        if (field == 1 && wire == 2) {
            uint64_t len = 0;
            if (!SPReadVarintAt(b, n, &p, &len)) return nil;
            if (len > (uint64_t)(n - p)) return nil;
            NSUInteger start = p;
            NSUInteger end = p + (NSUInteger)len;
            count++;
            if (SPEntryHasTarget(b + start, (NSUInteger)len)) {
                targetFound = YES;
                skip = YES;
            } else {
                // 从已有条目复制 groupId(8) 与未知字段 9 作模板
                NSUInteger q = start;
                while (q < end) {
                    uint64_t ftag = 0;
                    if (!SPReadVarintAt(b, end, &q, &ftag)) break;
                    uint32_t ff = (uint32_t)(ftag >> 3), fw = (uint32_t)(ftag & 7);
                    if (ff == 8 && fw == 0) {
                        uint64_t v = 0;
                        if (!SPReadVarintAt(b, end, &q, &v)) break;
                        if (!haveGroup) { haveGroup = YES; templateGroup = v; }
                    } else if (ff == 9 && fw == 0) {
                        uint64_t v = 0;
                        if (!SPReadVarintAt(b, end, &q, &v)) break;
                        if (!havePolicy) { havePolicy = YES; templatePolicy = v; }
                    } else if (!SPSkipFieldValue(b, end, &q, fw)) {
                        break;
                    }
                }
            }
            p = end;
            if (!skip) [entries appendBytes:b + segStart length:p - segStart];
            continue;
        } else if (field == 2 && wire == 0) {
            uint64_t v = 0;
            if (!SPReadVarintAt(b, n, &p, &v)) return nil;
        } else if ((field == 3 || field == 10) && wire == 2) {
            uint64_t len = 0;
            if (!SPReadVarintAt(b, n, &p, &len)) return nil;
            if (len > (uint64_t)(n - p)) return nil;
            p += (NSUInteger)len;
        } else {
            return nil;
        }
        // 顶层其它字段（fetch time / assignment id / etag）放到尾部，保持规范顺序：全部 field 1 在前
        [tail appendBytes:b + segStart length:p - segStart];
    }
    if (count == 0) return nil;

    // 新条目：bool_value = true，component_id，name，复制模板的 groupId 与未知字段 9。
    NSMutableData *innerBool = [NSMutableData data];
    SPAppendVarintField(innerBool, 1, 1);
    NSMutableData *entry = [NSMutableData data];
    SPAppendLenField(entry, 1, innerBool);
    SPAppendLenField(entry, 5, [kSPComponentID dataUsingEncoding:NSUTF8StringEncoding]);
    SPAppendLenField(entry, 6, [kSPPropertyName dataUsingEncoding:NSUTF8StringEncoding]);
    if (haveGroup) SPAppendVarintField(entry, 8, templateGroup);
    if (havePolicy) SPAppendVarintField(entry, 9, templatePolicy);

    NSMutableData *out = [NSMutableData dataWithData:entries];
    SPAppendLenField(out, 1, entry);
    [out appendData:tail];

    BOOL verifyHas = NO;
    NSUInteger verifyCount = 0;
    if (!SPParseGranular(out, &verifyHas, &verifyCount) || !verifyHas) return nil;
    if (alreadyInjected) *alreadyInjected = targetFound;
    if (oldEntries) *oldEntries = count;
    if (newEntries) *newEntries = verifyCount;
    return out;
}

static NSString *SPOutputDir(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/SpotifyProbe"];
}

static NSString *SPBackupDir(void) {
    return [SPOutputDir() stringByAppendingPathComponent:kSPProbeBackupDirName];
}

/// 枚举 Spotify 可能用于读取 RC 属性的持久化文件（相对容器路径数组）：
///   1) remote-config/{auth,unauth}/*.txt —— 原始下发配置；
///   2) PersistentCache/Users/<uid>/properties.bin —— 解析后的规范化属性副本（去掉未知字段），
///      运行时可能直接从这里读取，因此注入必须同时覆盖。
static NSArray<NSString *> *SPRemoteConfigRelPaths(NSString *container, NSMutableString *log) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSString *baseRel = @"Library/Application Support/remote-config";
    for (NSString *sub in @[@"auth", @"unauth"]) {
        NSString *rel = [baseRel stringByAppendingPathComponent:sub];
        NSString *dir = [container stringByAppendingPathComponent:rel];
        [ZBBackend.shared grantAccess:dir];
        NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:dir error:nil];
        for (NSString *name in names) {
            if (![name.pathExtension.lowercaseString isEqualToString:@"txt"]) continue;
            [out addObject:[rel stringByAppendingPathComponent:name]];
        }
    }
    NSString *usersRel = @"Library/Application Support/PersistentCache/Users";
    NSString *usersDir = [container stringByAppendingPathComponent:usersRel];
    [ZBBackend.shared grantAccess:usersDir];
    NSArray<NSString *> *users = [fm contentsOfDirectoryAtPath:usersDir error:nil];
    for (NSString *user in users) {
        NSString *rel = [[usersRel stringByAppendingPathComponent:user] stringByAppendingPathComponent:@"properties.bin"];
        NSString *full = [container stringByAppendingPathComponent:rel];
        [ZBBackend.shared grantAccess:full];
        NSData *head = ZBReadData(full, nil);
        if (!head.length) continue;
        if (!SPParseGranular(head, NULL, NULL)) continue;   // 只纳入确实是 GranularConfiguration 的文件
        [out addObject:rel];
    }
    if (out.count == 0) [log appendString:@"未在 remote-config/auth、unauth 或 PersistentCache 找到 RC 配置文件\n"];
    return out;
}

/// 判断 UC Configuration.AssignedValue 的 Identifier(field 1: component_id, name) 是否为我们的目标属性。
static BOOL SPUCIdentifierIsTarget(const uint8_t *bytes, NSUInteger length) {
    NSUInteger p = 0;
    NSString *component = nil, *name = nil;
    while (p < length) {
        uint64_t tag = 0;
        if (!SPReadVarintAt(bytes, length, &p, &tag)) return NO;
        uint32_t field = (uint32_t)(tag >> 3), wire = (uint32_t)(tag & 7);
        if (field == 0) return NO;
        if ((field == 1 || field == 2) && wire == 2) {
            uint64_t len = 0;
            if (!SPReadVarintAt(bytes, length, &p, &len)) return NO;
            if (len > (uint64_t)(length - p)) return NO;
            NSString *s = [[NSString alloc] initWithBytes:bytes + p length:(NSUInteger)len encoding:NSUTF8StringEncoding];
            if (field == 1) component = s; else name = s;
            p += (NSUInteger)len;
        } else {
            if (!SPSkipFieldValue(bytes, length, &p, wire)) return NO;
        }
    }
    return [component isEqualToString:kSPComponentID] && [name isEqualToString:kSPPropertyName];
}

/// 判断 AssignedValue 是否为目标属性（并返回其 BoolValue 是否为 true）。
static BOOL SPUCEntryHasTarget(const uint8_t *bytes, NSUInteger length, BOOL *boolTrue) {
    NSUInteger p = 0;
    BOOL target = NO, valueTrue = NO;
    while (p < length) {
        uint64_t tag = 0;
        if (!SPReadVarintAt(bytes, length, &p, &tag)) return NO;
        uint32_t field = (uint32_t)(tag >> 3), wire = (uint32_t)(tag & 7);
        if (field == 0) return NO;
        if (field == 1 && wire == 2) {
            uint64_t len = 0;
            if (!SPReadVarintAt(bytes, length, &p, &len)) return NO;
            if (len > (uint64_t)(length - p)) return NO;
            if (SPUCIdentifierIsTarget(bytes + p, (NSUInteger)len)) target = YES;
            p += (NSUInteger)len;
        } else if (field == 3 && wire == 2) {
            uint64_t len = 0;
            if (!SPReadVarintAt(bytes, length, &p, &len)) return NO;
            if (len > (uint64_t)(length - p)) return NO;
            const uint8_t *b = bytes + p; NSUInteger blen = (NSUInteger)len, q = 0;
            while (q < blen) {
                uint64_t t2 = 0;
                if (!SPReadVarintAt(b, blen, &q, &t2)) break;
                uint32_t f2 = (uint32_t)(t2 >> 3), w2 = (uint32_t)(t2 & 7);
                if (f2 == 1 && w2 == 0) {
                    uint64_t v = 0;
                    if (!SPReadVarintAt(b, blen, &q, &v)) break;
                    if (v == 1) valueTrue = YES;
                } else if (!SPSkipFieldValue(b, blen, &q, w2)) {
                    break;
                }
            }
            p += (NSUInteger)len;
        } else {
            if (!SPSkipFieldValue(bytes, length, &p, wire)) return NO;
        }
    }
    if (boolTrue) *boolTrue = valueTrue;
    return target;
}

/// 校验 ResolveResponse：顶层仅 field 1（Configuration），内含 assignment id（field 1 字符串）、
/// fetch time（field 2 varint）与 assigned_values（field 3）。统计条目数并检测目标属性。
static BOOL SPParseResolveResponse(NSData *data, BOOL *hasTarget, NSUInteger *entryCount) {
    const uint8_t *b = data.bytes; NSUInteger n = data.length, p = 0, count = 0;
    BOOL target = NO, sawConfig = NO;
    if (!b || n == 0) return NO;
    while (p < n) {
        uint64_t tag = 0;
        if (!SPReadVarintAt(b, n, &p, &tag)) return NO;
        uint32_t field = (uint32_t)(tag >> 3), wire = (uint32_t)(tag & 7);
        if (field == 0) return NO;
        if (field == 1 && wire == 2) {
            if (sawConfig) return NO;
            uint64_t len = 0;
            if (!SPReadVarintAt(b, n, &p, &len)) return NO;
            if (len > (uint64_t)(n - p) || p + (NSUInteger)len != n) return NO;
            const uint8_t *c = b + p; NSUInteger clen = (NSUInteger)len, q = 0;
            BOOL sawId = NO;
            while (q < clen) {
                uint64_t ctag = 0;
                if (!SPReadVarintAt(c, clen, &q, &ctag)) return NO;
                uint32_t cf = (uint32_t)(ctag >> 3), cw = (uint32_t)(ctag & 7);
                if (cf == 0) return NO;
                if (cf == 1 && cw == 2) {
                    uint64_t l2 = 0;
                    if (!SPReadVarintAt(c, clen, &q, &l2) || l2 > (uint64_t)(clen - q)) return NO;
                    if (l2 >= 8) sawId = YES;
                    q += (NSUInteger)l2;
                } else if (cf == 2 && cw == 0) {
                    uint64_t v = 0;
                    if (!SPReadVarintAt(c, clen, &q, &v)) return NO;
                } else if (cf == 3 && cw == 2) {
                    uint64_t l2 = 0;
                    if (!SPReadVarintAt(c, clen, &q, &l2) || l2 > (uint64_t)(clen - q)) return NO;
                    count++;
                    if (SPUCEntryHasTarget(c + q, (NSUInteger)l2, NULL)) target = YES;
                    q += (NSUInteger)l2;
                } else {
                    if (!SPSkipFieldValue(c, clen, &q, cw)) return NO;
                }
            }
            if (!sawId || count == 0) return NO;
            p += (NSUInteger)len;
            sawConfig = YES;
        } else {
            return NO;
        }
    }
    if (!sawConfig) return NO;
    if (hasTarget) *hasTarget = target;
    if (entryCount) *entryCount = count;
    return YES;
}

/// 在 ResolveResponse（Networking_Configuration）的 assigned_values 中追加/替换目标属性为 true。
/// 字段：AssignedValue{ Identifier(field1: component_id, name), Metadata(field2), bool_value(field3) }。
static NSData *SPUCInjectTarget(NSData *orig, BOOL *alreadyInjected, NSUInteger *oldEntries, NSUInteger *newEntries) {
    const uint8_t *b = orig.bytes; NSUInteger n = orig.length, p = 0;
    if (!b || n == 0) return nil;
    uint64_t tag = 0;
    if (!SPReadVarintAt(b, n, &p, &tag)) return nil;
    if ((tag >> 3) != 1 || (tag & 7) != 2) return nil;
    uint64_t clen = 0;
    if (!SPReadVarintAt(b, n, &p, &clen)) return nil;
    if (clen > (uint64_t)(n - p) || p + (NSUInteger)clen != n) return nil;
    const uint8_t *c = b + p; NSUInteger cn = (NSUInteger)clen, q = 0;
    BOOL targetFound = NO, haveMetaTemplate = NO;
    NSData *metaTemplate = nil;
    NSUInteger oldCount = 0;
    NSMutableData *entries = [NSMutableData data];
    NSMutableData *head = [NSMutableData data];
    while (q < cn) {
        NSUInteger segStart = q;
        uint64_t ctag = 0;
        if (!SPReadVarintAt(c, cn, &q, &ctag)) return nil;
        uint32_t cf = (uint32_t)(ctag >> 3), cw = (uint32_t)(ctag & 7);
        if (cf == 0) return nil;
        if (cf == 3 && cw == 2) {
            uint64_t l2 = 0;
            if (!SPReadVarintAt(c, cn, &q, &l2) || l2 > (uint64_t)(cn - q)) return nil;
            NSUInteger start = q;
            oldCount++;
            if (SPUCEntryHasTarget(c + start, (NSUInteger)l2, NULL)) {
                targetFound = YES;
            } else {
                [entries appendBytes:c + segStart length:(NSUInteger)l2 + (q - segStart)];
                if (!haveMetaTemplate) {
                    NSUInteger z = start, zend = start + (NSUInteger)l2;
                    while (z < zend) {
                        NSUInteger subStart = z;
                        uint64_t ftag = 0;
                        if (!SPReadVarintAt(c, zend, &z, &ftag)) break;
                        uint32_t ff = (uint32_t)(ftag >> 3), fw = (uint32_t)(ftag & 7);
                        if (ff == 0) break;
                        if (ff == 2 && fw == 2) {
                            uint64_t l3 = 0;
                            if (!SPReadVarintAt(c, zend, &z, &l3) || l3 > (uint64_t)(zend - z)) break;
                            if (l3 > 0) {
                                metaTemplate = [NSData dataWithBytes:c + subStart length:(z - subStart) + (NSUInteger)l3];
                                haveMetaTemplate = YES;
                            }
                            z += (NSUInteger)l3;
                            break;
                        } else if (!SPSkipFieldValue(c, zend, &z, fw)) {
                            break;
                        }
                    }
                }
            }
            q += (NSUInteger)l2;
            continue;
        } else if (cf == 1 && cw == 2) {
            uint64_t l2 = 0;
            if (!SPReadVarintAt(c, cn, &q, &l2) || l2 > (uint64_t)(cn - q)) return nil;
            q += (NSUInteger)l2;
        } else if (cf == 2 && cw == 0) {
            uint64_t v = 0;
            if (!SPReadVarintAt(c, cn, &q, &v)) return nil;
        } else {
            if (!SPSkipFieldValue(c, cn, &q, cw)) return nil;
        }
        [head appendBytes:c + segStart length:q - segStart];
    }
    if (oldCount == 0) return nil;

    NSMutableData *assigned = [NSMutableData data];
    NSMutableData *identifier = [NSMutableData data];
    SPAppendLenField(identifier, 1, [kSPComponentID dataUsingEncoding:NSUTF8StringEncoding]);
    SPAppendLenField(identifier, 2, [kSPPropertyName dataUsingEncoding:NSUTF8StringEncoding]);
    SPAppendLenField(assigned, 1, identifier);
    if (haveMetaTemplate && metaTemplate.length) {
        [assigned appendData:metaTemplate];
    } else {
        NSMutableData *meta = [NSMutableData data];
        SPAppendVarintField(meta, 1, 534467);
        SPAppendLenField(meta, 2, [@"exp-planner" dataUsingEncoding:NSUTF8StringEncoding]);
        SPAppendVarintField(meta, 3, 10003178);
        SPAppendLenField(assigned, 2, meta);
    }
    NSMutableData *boolVal = [NSMutableData data];
    SPAppendVarintField(boolVal, 1, 1);
    SPAppendLenField(assigned, 3, boolVal);

    NSMutableData *config = [NSMutableData dataWithData:head];
    [config appendData:entries];
    SPAppendLenField(config, 3, assigned);

    NSMutableData *out = [NSMutableData data];
    SPAppendLenField(out, 1, config);
    BOOL has = NO; NSUInteger cnt = 0;
    if (!SPParseResolveResponse(out, &has, &cnt) || !has) return nil;
    if (alreadyInjected) *alreadyInjected = targetFound;
    if (oldEntries) *oldEntries = oldCount;
    if (newEntries) *newEntries = cnt;
    return out;
}

/// 找出 NSURLCache 中保存的 remote-config-resolver ResolveResponse 缓存体（fsCachedData）。
static NSArray<NSString *> *SPRCResponseRelPaths(NSString *container, NSMutableString *log) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSString *dirRel = @"Library/Caches/com.spotify.client/nsurlcache/fsCachedData";
    NSString *dir = [container stringByAppendingPathComponent:dirRel];
    [ZBBackend.shared grantAccess:dir];
    NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:dir error:nil];
    for (NSString *name in names) {
        NSString *rel = [dirRel stringByAppendingPathComponent:name];
        NSString *full = [container stringByAppendingPathComponent:rel];
        [ZBBackend.shared grantAccess:full];
        NSDictionary *attr = [fm attributesOfItemAtPath:full error:nil];
        if (attr[NSFileSize] && [attr[NSFileSize] unsignedLongLongValue] > 2 * 1024 * 1024) continue;
        NSData *d = ZBReadData(full, nil);
        if (!d.length) continue;
        if (SPParseResolveResponse(d, NULL, NULL)) [out addObject:rel];
    }
    if (out.count && log) [log appendFormat:@"找到 %lu 个远程配置缓存响应文件\n", (unsigned long)out.count];
    return out;
}

static BOOL SPAnyTargetInjected(NSString *container) {
    for (NSString *rel in SPRemoteConfigRelPaths(container, nil)) {
        [ZBBackend.shared grantAccess:[container stringByAppendingPathComponent:rel]];
        if (SPFileHasTarget([container stringByAppendingPathComponent:rel])) return YES;
    }
    for (NSString *rel in SPRCResponseRelPaths(container, nil)) {
        NSString *full = [container stringByAppendingPathComponent:rel];
        [ZBBackend.shared grantAccess:full];
        NSData *d = ZBReadData(full, nil);
        BOOL has = NO;
        if (d.length && SPParseResolveResponse(d, &has, NULL) && has) return YES;
    }
    return NO;
}

@implementation ZBSpotifyStore

+ (ZBResult *)probeLog:(NSMutableString *)log {
    [log appendFormat:@"探针版本：%@\n", kSPBuildTag];
    NSString *docs = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
    NSString *outDir = [docs stringByAppendingPathComponent:kSPProbeDirName];
    NSString *samplesDir = [outDir stringByAppendingPathComponent:@"samples"];
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:outDir withIntermediateDirectories:YES attributes:nil error:nil];
    [fm removeItemAtPath:samplesDir error:nil];
    [fm createDirectoryAtPath:samplesDir withIntermediateDirectories:YES attributes:nil error:nil];

    NSMutableString *report = [NSMutableString string];
    NSMutableString *listing = [NSMutableString stringWithString:@"relativePath\tsize\tmtime\n"];
    [report appendFormat:@"Spotify 9.2.10 只读调研报告\n生成时间：%@\n系统：%@\n",
     SPISOStamp([NSDate date]), NSProcessInfo.processInfo.operatingSystemVersionString];
    [report appendFormat:@"探针版本：%@\n", kSPBuildTag];
    [report appendFormat:@"搜索主关键词：%@\n", kSPPrimaryTerm];

    NSString *container = [ZBBackend.shared containerForBundle:kSPBundle log:log];
    if (!container.length) {
        return ZBRes(NO, @"未找到 Spotify 数据容器，请确认已安装并启动过 Spotify", log, nil);
    }
    NSString *route = [ZBBackend.shared lastRoute] ?: @"?";
    [log appendFormat:@"Spotify 容器：%@\n利用链：%@\n", container, route];
    [report appendFormat:@"Spotify 数据容器：%@\n容器授权通道：%@\n", container, route];

    NSUInteger totalFiles = 0, scannedFiles = 0, readFailures = 0, sampleCounter = 0;
    unsigned long long totalScanBytes = 0;
    NSMutableDictionary<NSString *, NSNumber *> *markerTotals = [NSMutableDictionary dictionary];
    NSMutableArray<NSDictionary *> *matchedRecords = [NSMutableArray array];
    NSMutableArray<NSString *> *sampleNotes = [NSMutableArray array];

    SPScanRoot(container, @"Data容器", log, report, listing, markerTotals,
               &totalFiles, &totalScanBytes, &scannedFiles, &readFailures,
               matchedRecords, sampleNotes, &sampleCounter, samplesDir);

    // 额外扫描 Spotify 的 App Group 容器（如果可访问）
    NSString *groupRoot = @"/private/var/mobile/Containers/Shared/AppGroup";
    if ([ZBBackend.shared grantAccess:groupRoot] >= 0) {
        NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:groupRoot error:nil];
        for (NSString *name in names) {
            NSString *gdir = [groupRoot stringByAppendingPathComponent:name];
            [ZBBackend.shared grantAccess:gdir];
            NSString *metaPath = [gdir stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"];
            NSData *md = ZBReadData(metaPath, nil);
            if (!md.length) {
                NSData *fallback = [NSData dataWithContentsOfFile:metaPath];
                md = fallback;
            }
            if (!md.length) continue;
            NSDictionary *meta = [NSPropertyListSerialization propertyListWithData:md options:0 format:NULL error:nil];
            NSString *ident = [meta isKindOfClass:NSDictionary.class] ? meta[@"MCMMetadataIdentifier"] : nil;
            if (![ident isKindOfClass:NSString.class]) continue;
            if (![ident hasPrefix:@"group.com.spotify.client"]) continue;
            [log appendFormat:@"App Group：%@ → %@\n", ident, gdir];
            SPScanRoot(gdir, ident, log, report, listing, markerTotals,
                       &totalFiles, &totalScanBytes, &scannedFiles, &readFailures,
                       matchedRecords, sampleNotes, &sampleCounter, samplesDir);
        }
    } else {
        [report appendString:@"\n（App Group 根目录无法授权访问，已跳过）\n"];
    }

    [report appendFormat:@"\n=== 汇总 ===\n"]; 
    [report appendFormat:@"枚举文件总数：%lu\n", (unsigned long)totalFiles];
    [report appendFormat:@"内容扫描文件数：%lu，扫描字节：%llu，读取失败：%lu\n",
     (unsigned long)scannedFiles, totalScanBytes, (unsigned long)readFailures];
    [report appendString:@"标记词命中统计：\n"];
    for (NSString *m in [markerTotals.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        [report appendFormat:@"  %@ × %@\n", m, markerTotals[m]];
    }
    [report appendFormat:@"命中包含 %@ 的文件数：%lu\n", kSPPrimaryTerm, (unsigned long)matchedRecords.count];
    if (sampleNotes.count) {
        [report appendString:@"样本文件：\n"];
        for (NSString *n in sampleNotes) [report appendFormat:@"  %@\n", n];
    }

    NSString *reportPath = [outDir stringByAppendingPathComponent:@"report.txt"];
    NSString *listingPath = [outDir stringByAppendingPathComponent:@"listing.tsv"];
    [report writeToFile:reportPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [listing writeToFile:listingPath atomically:YES encoding:NSUTF8StringEncoding error:nil];

    // 界面日志：保留关键摘要与命中列表（完整内容在 report.txt）
    [log appendFormat:@"^ 结果已写入 %@\n", reportPath];
    [log appendFormat:@"文件清单：%@（%lu 个文件）\n", listingPath, (unsigned long)totalFiles];
    [log appendFormat:@"内容扫描 %lu 个文件 / %llu B；命中文件 %lu 个\n",
     (unsigned long)scannedFiles, totalScanBytes, (unsigned long)matchedRecords.count];
    for (NSDictionary *rec in matchedRecords) {
        [log appendFormat:@"命中：%@（%@，%lu B，UTF-8×%@）\n", rec[@"rel"], rec[@"label"],
         (unsigned long)[rec[@"size"] unsignedLongLongValue], rec[@"hits8"]];
    }
    if (sampleNotes.count) [log appendFormat:@"已保存样本：%lu 个到 %@\n", (unsigned long)sampleNotes.count, samplesDir];

    // 额外导出小型关键文件（原样副本，便于离线分析 metadata / 校验信息）
    {
        NSMutableArray<NSString *> *extraRels = [NSMutableArray array];
        NSString *appPrefs = @"Library/Application Support/prefs";
        NSString *appPrefsFull = [container stringByAppendingPathComponent:appPrefs];
        [ZBBackend.shared grantAccess:appPrefsFull];
        if ([[NSFileManager defaultManager] fileExistsAtPath:appPrefsFull]) [extraRels addObject:appPrefs];
        NSString *usersRel = @"Library/Application Support/PersistentCache/Users";
        NSString *usersDir = [container stringByAppendingPathComponent:usersRel];
        [ZBBackend.shared grantAccess:usersDir];
        for (NSString *user in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:usersDir error:nil]) {
            NSString *rel = [[usersRel stringByAppendingPathComponent:user] stringByAppendingPathComponent:@"prefs"];
            NSString *full = [container stringByAppendingPathComponent:rel];
            [ZBBackend.shared grantAccess:full];
            if ([[NSFileManager defaultManager] fileExistsAtPath:full]) [extraRels addObject:rel];
        }
        for (NSString *rel in extraRels) {
            NSString *full = [container stringByAppendingPathComponent:rel];
            NSData *d = ZBReadData(full, nil);
            if (!d.length || d.length > kSPMaxSampleBytes || sampleCounter >= kSPMaxSamples) continue;
            NSString *name = SPSanitizeSampleName(sampleCounter, rel);
            NSString *dst = [samplesDir stringByAppendingPathComponent:name];
            if ([d writeToFile:dst atomically:YES]) {
                [sampleNotes addObject:[NSString stringWithFormat:@"%@\t%@（%@，%llu B，额外导出）", name, rel, @"Data容器", (unsigned long long)d.length]];
                [report appendFormat:@"\n[额外导出] %@（%llu B，格式 %@，魔数 %@）\n", rel, (unsigned long long)d.length, SPFileFormat(d), SPMagicHex(d)];
                [log appendFormat:@"额外导出 %@：%llu B → samples/%@\n", rel, (unsigned long long)d.length, name];
                sampleCounter++;
            }
        }
    }

    BOOL injected = SPAnyTargetInjected(container);
    [log appendFormat:@"当前 RC 注入状态：%@\n", injected ? @"已注入（含目标条目）" : @"未注入"];
    [report appendFormat:@"\n当前 RC 注入状态：%@\n", injected ? @"已注入" : @"未注入"];
    // 逐个文件列出 RC 状态（用于判断 Spotify 启动后是否覆盖）
    for (NSString *rel in SPRemoteConfigRelPaths(container, nil)) {
        NSString *full = [container stringByAppendingPathComponent:rel];
        [ZBBackend.shared grantAccess:full];
        NSData *d = ZBReadData(full, nil);
        if (!d.length) continue;
        BOOL has = NO;
        NSUInteger cnt = 0;
        BOOL parsed = SPParseGranular(d, &has, &cnt);
        NSDictionary *attr = [fm attributesOfItemAtPath:full error:nil];
        NSDate *mtime = attr ? attr[NSFileModificationDate] : nil;
        NSString *line = [NSString stringWithFormat:@"  %@：%llu B，%lu 条，目标=%@，修改 %@",
                          rel, (unsigned long)d.length, (unsigned long)cnt,
                          has ? @"是" : @"否", mtime ? SPISOStamp(mtime) : @"?"];
        [log appendFormat:@"%@\n", line];
        [report appendFormat:@"%@\n", line];
    }
    {
        NSString *prefRel2 = @"Library/Preferences/com.spotify.client.plist";
        NSString *prefFull2 = [container stringByAppendingPathComponent:prefRel2];
        [ZBBackend.shared grantAccess:prefFull2];
        NSData *pd = ZBReadData(prefFull2, nil);
        id pobj = pd.length ? [NSPropertyListSerialization propertyListWithData:pd options:0 format:NULL error:nil] : nil;
        BOOL hasPref = [pobj isKindOfClass:NSDictionary.class] && [pobj objectForKey:@"ios-navigationui-tabbar-impl.is_liquid_glass_tab_bar_enabled"] != nil;
        NSString *pline = [NSString stringWithFormat:@"  偏好 plist：%@（%llu B）", hasPref ? @"含目标键=是" : @"含目标键=否", (unsigned long)pd.length];
        [log appendFormat:@"%@\n", pline];
        [report appendFormat:@"%@\n", pline];
    }
    for (NSString *rel in SPRCResponseRelPaths(container, nil)) {
        NSString *full = [container stringByAppendingPathComponent:rel];
        [ZBBackend.shared grantAccess:full];
        NSData *d = ZBReadData(full, nil);
        if (!d.length) continue;
        BOOL has = NO;
        NSUInteger cnt = 0;
        SPParseResolveResponse(d, &has, &cnt);
        NSDictionary *attr = [fm attributesOfItemAtPath:full error:nil];
        NSDate *mtime = attr ? attr[NSFileModificationDate] : nil;
        NSString *line = [NSString stringWithFormat:@"  缓存响应 %@：%llu B，%lu 条，目标=%@，修改 %@",
                          rel.lastPathComponent, (unsigned long long)d.length, (unsigned long)cnt,
                          has ? @"是" : @"否", mtime ? SPISOStamp(mtime) : @"?"];
        [log appendFormat:@"%@\n", line];
        [report appendFormat:@"%@\n", line];
    }
    [report writeToFile:reportPath atomically:YES encoding:NSUTF8StringEncoding error:nil];

    NSString *msg;
    if (matchedRecords.count > 0) {
        msg = [NSString stringWithFormat:@"扫描完成：%lu 个文件，%lu 个命中 %@；报告已保存到 Documents/SpotifyProbe/report.txt",
               (unsigned long)totalFiles, (unsigned long)matchedRecords.count, kSPPrimaryTerm];
    } else {
        msg = [NSString stringWithFormat:@"扫描完成：%lu 个文件，未找到 %@；报告已保存到 Documents/SpotifyProbe/report.txt",
               (unsigned long)totalFiles, kSPPrimaryTerm];
    }
    return ZBRes(YES, msg, log, @{@"enabled": @(injected)});
}

#pragma mark - RC 注入与还原

+ (ZBResult *)setEnabled:(BOOL)enabled log:(NSMutableString *)log {
    if (!enabled) return [self restoreLog:log];
    return [self injectLog:log];
}

+ (ZBResult *)injectLog:(NSMutableString *)log {
    [log appendFormat:@"探针版本：%@\n", kSPBuildTag];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *container = [ZBBackend.shared containerForBundle:kSPBundle log:log];
    if (!container.length) return ZBRes(NO, @"未找到 Spotify 数据容器", log, nil);
    if ([ZBBackend.shared grantAccess:container] < 0) return ZBRes(NO, @"无法访问 Spotify 数据容器", log, nil);
    [log appendFormat:@"容器：%@；通道：%@\n", container, [ZBBackend.shared lastRoute] ?: @"?"];

    NSString *backupDir = SPBackupDir();
    [fm createDirectoryAtPath:backupDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *manifestPath = [backupDir stringByAppendingPathComponent:@"manifest.plist"];
    NSMutableDictionary *manifest = [NSMutableDictionary dictionaryWithDictionary:[NSDictionary dictionaryWithContentsOfFile:manifestPath] ?: @{}];
    NSString *savedContainer = manifest[@"container"];
    if ([savedContainer isKindOfClass:NSString.class] && savedContainer.length && ![savedContainer isEqualToString:container]) {
        [log appendString:@"旧备份容器与当前容器不同，重置备份基线\n"];
        manifest = [NSMutableDictionary dictionary];
    }
    NSMutableArray *records = [NSMutableArray arrayWithArray:[manifest[@"files"] isKindOfClass:NSArray.class] ? manifest[@"files"] : @[]];
    manifest[@"container"] = container;
    manifest[@"files"] = records;

    NSArray<NSString *> *rels = SPRemoteConfigRelPaths(container, log);
    if (rels.count == 0) return ZBRes(NO, @"未找到 remote-config 配置文件", log, nil);

    NSUInteger changed = 0, skipped = 0;
    for (NSString *rel in rels) {
        NSString *full = [container stringByAppendingPathComponent:rel];
        [ZBBackend.shared grantAccess:full];
        NSData *orig = ZBReadData(full, nil);
        if (!orig.length) { skipped++; [log appendFormat:@"跳过（读取失败）：%@\n", rel]; continue; }
        NSUInteger oldCount = 0;
        BOOL hasTarget = NO;
        if (!SPParseGranular(orig, &hasTarget, &oldCount)) {
            skipped++;
            [log appendFormat:@"跳过（非 GranularConfiguration）：%@\n", rel];
            continue;
        }
        NSString *existingBackup = nil;
        for (NSDictionary *rec in records) {
            if ([rec[@"relPath"] isEqualToString:rel]) { existingBackup = rec[@"backupName"]; break; }
        }
        if (!existingBackup.length) {
            NSString *backupName = [NSString stringWithFormat:@"%03lu_%@.bak", (unsigned long)records.count, SPSanitizeSampleName(0, rel)];
            NSString *backupPath = [backupDir stringByAppendingPathComponent:backupName];
            NSError *werr = nil;
            if (![orig writeToFile:backupPath options:NSDataWritingAtomic error:&werr]) {
                skipped++;
                [log appendFormat:@"备份失败，跳过 %@：%@\n", rel, ZBErrText(werr)];
                continue;
            }
            [records addObject:@{@"relPath": rel, @"backupName": backupName,
                                 @"originalSize": @(orig.length), @"originalSHA256": ZBSHA256Hex(orig),
                                 @"backedUpAt": [NSDate date]}];
            existingBackup = backupName;
        }
        [manifest writeToFile:manifestPath atomically:YES];

        BOOL already = NO;
        NSUInteger oldE = 0, newE = 0;
        NSData *injected = SPInjectTarget(orig, &already, &oldE, &newE);
        if (!injected.length) { skipped++; [log appendFormat:@"构造注入数据失败：%@\n", rel]; continue; }
        NSError *werr = nil;
        if (!ZBWritePreserve(full, injected, &werr)) {
            skipped++;
            [log appendFormat:@"写入失败 %@：%@\n", rel, ZBErrText(werr)];
            continue;
        }
        NSData *check = ZBReadData(full, nil);
        BOOL hasAfter = NO;
        NSUInteger countAfter = 0;
        BOOL ok = check.length && SPParseGranular(check, &hasAfter, &countAfter) && hasAfter;
        if (!ok) {
            NSData *backupData = ZBReadData([backupDir stringByAppendingPathComponent:existingBackup], nil);
            if (backupData.length) ZBWritePreserve(full, backupData, nil);
            skipped++;
            [log appendFormat:@"回读校验失败，已回滚：%@\n", rel];
            continue;
        }
        changed++;
        [log appendFormat:@"已注入 %@：%lu → %lu 条；%lu B → %lu B；此前已存在：%@\n",
         rel, (unsigned long)oldE, (unsigned long)newE, (unsigned long)orig.length, (unsigned long)injected.length,
         already ? @"是（已更新为 true）" : @"否"];
    }
    // 同步注入 NSURLCache 中保存的 remote-config-resolver 响应体（ResolveResponse / Networking_Configuration），
    // 覆盖「启动时从缓存响应构建配置」的读取路径。
    NSUInteger cacheChanged = 0;
    for (NSString *rel in SPRCResponseRelPaths(container, log)) {
        NSString *full = [container stringByAppendingPathComponent:rel];
        [ZBBackend.shared grantAccess:full];
        NSData *orig = ZBReadData(full, nil);
        if (!orig.length) { skipped++; [log appendFormat:@"缓存响应读取失败：%@\n", rel]; continue; }
        BOOL hasTarget = NO;
        NSUInteger oldCount = 0;
        if (!SPParseResolveResponse(orig, &hasTarget, &oldCount)) {
            skipped++;
            [log appendFormat:@"跳过（非 ResolveResponse）：%@\n", rel];
            continue;
        }
        NSString *existingBackup = nil;
        for (NSDictionary *rec in records) {
            if ([rec[@"relPath"] isEqualToString:rel]) { existingBackup = rec[@"backupName"]; break; }
        }
        if (!existingBackup.length) {
            NSString *backupName = [NSString stringWithFormat:@"%03lu_%@.bak", (unsigned long)records.count, SPSanitizeSampleName(0, rel)];
            NSString *backupPath = [backupDir stringByAppendingPathComponent:backupName];
            if (![orig writeToFile:backupPath options:NSDataWritingAtomic error:nil]) {
                skipped++;
                [log appendFormat:@"缓存响应备份失败，跳过：%@\n", rel];
                continue;
            }
            [records addObject:@{@"relPath": rel, @"backupName": backupName,
                                 @"originalSize": @(orig.length), @"originalSHA256": ZBSHA256Hex(orig),
                                 @"backedUpAt": [NSDate date]}];
            existingBackup = backupName;
            [manifest writeToFile:manifestPath atomically:YES];
        }
        BOOL already = NO;
        NSUInteger oldE = 0, newE = 0;
        NSData *injected = SPUCInjectTarget(orig, &already, &oldE, &newE);
        if (!injected.length) { skipped++; [log appendFormat:@"构造缓存响应注入失败：%@\n", rel]; continue; }
        NSError *werr = nil;
        if (!ZBWritePreserve(full, injected, &werr)) {
            skipped++;
            [log appendFormat:@"写入缓存响应失败 %@：%@\n", rel, ZBErrText(werr)];
            continue;
        }
        NSData *check = ZBReadData(full, nil);
        BOOL hasAfter = NO;
        NSUInteger countAfter = 0;
        BOOL ok = check.length && SPParseResolveResponse(check, &hasAfter, &countAfter) && hasAfter;
        if (!ok) {
            NSData *backupData = ZBReadData([backupDir stringByAppendingPathComponent:existingBackup], nil);
            if (backupData.length) ZBWritePreserve(full, backupData, nil);
            skipped++;
            [log appendFormat:@"缓存响应回读校验失败，已回滚：%@\n", rel];
            continue;
        }
        cacheChanged++;
        [log appendFormat:@"已注入缓存响应 %@：%lu → %lu 条；%lu B → %lu B；此前已存在：%@\n",
         rel.lastPathComponent, (unsigned long)oldE, (unsigned long)newE,
         (unsigned long)orig.length, (unsigned long)injected.length,
         already ? @"是（已更新为 true）" : @"否"];
    }
    // 实验：把同名属性写入 Spotify 偏好 plist（UserDefaults），验证属性提供者是否读取偏好层
    BOOL plistWritten = NO;
    NSString *prefRel = @"Library/Preferences/com.spotify.client.plist";
    NSString *prefFull = [container stringByAppendingPathComponent:prefRel];
    [ZBBackend.shared grantAccess:prefFull];
    NSData *prefOrig = ZBReadData(prefFull, nil);
    if (prefOrig.length) {
        NSString *prefBackup = nil;
        for (NSDictionary *rec in records) {
            if ([rec[@"relPath"] isEqualToString:prefRel]) { prefBackup = rec[@"backupName"]; break; }
        }
        if (!prefBackup.length) {
            NSString *backupName = [NSString stringWithFormat:@"%03lu_%@.bak", (unsigned long)records.count, SPSanitizeSampleName(0, prefRel)];
            NSString *backupPath = [backupDir stringByAppendingPathComponent:backupName];
            if ([prefOrig writeToFile:backupPath options:NSDataWritingAtomic error:nil]) {
                [records addObject:@{@"relPath": prefRel, @"backupName": backupName,
                                     @"originalSize": @(prefOrig.length), @"originalSHA256": ZBSHA256Hex(prefOrig),
                                     @"backedUpAt": [NSDate date]}];
                prefBackup = backupName;
                [manifest writeToFile:manifestPath atomically:YES];
            }
        }
        NSError *perr = nil;
        id obj = [NSPropertyListSerialization propertyListWithData:prefOrig options:NSPropertyListMutableContainersAndLeaves format:NULL error:&perr];
        if ([obj isKindOfClass:NSMutableDictionary.class] && prefBackup.length) {
            NSMutableDictionary *md = (NSMutableDictionary *)obj;
            md[@"ios-navigationui-tabbar-impl.is_liquid_glass_tab_bar_enabled"] = @YES;
            NSError *serr = nil;
            NSData *prefNew = [NSPropertyListSerialization dataWithPropertyList:md format:NSPropertyListBinaryFormat_v1_0 options:0 error:&serr];
            NSError *werr = nil;
            if (prefNew.length && ZBWritePreserve(prefFull, prefNew, &werr)) {
                plistWritten = YES;
                [log appendFormat:@"已写入偏好 %@：ios-navigationui-tabbar-impl.is_liquid_glass_tab_bar_enabled = true（%lu B → %lu B）\n",
                 prefRel, (unsigned long)prefOrig.length, (unsigned long)prefNew.length];
            } else {
                [log appendFormat:@"偏好写入失败：%@\n", ZBErrText(werr)];
            }
        } else {
            [log appendFormat:@"偏好解析失败，跳过：%@\n", ZBErrText(perr)];
        }
    } else {
        [log appendFormat:@"读取偏好失败，跳过：%@\n", prefRel];
    }

    manifest[@"updatedAt"] = [NSDate date];
    [manifest writeToFile:manifestPath atomically:YES];

    if (changed == 0 && cacheChanged == 0) return ZBRes(NO, @"没有文件被写入，请查看日志", log, nil);
    [log appendFormat:@"RC 原始文件备份：%@\n", manifestPath];
    [log appendString:@"请完全退出并重新打开 Spotify 验证底栏；若联网后 Spotify 重新拉取 RC，可能覆盖本地注入。\n"];
    NSString *msg = [NSString stringWithFormat:@"已向 %lu 个 RC 文件、%lu 个缓存响应注入 %@.%@ = true%@；彻底重启 Spotify 验证",
                     (unsigned long)changed, (unsigned long)cacheChanged, kSPComponentID, kSPPropertyName,
                     plistWritten ? @"，并写入偏好 plist" : @""];
    return ZBRes(YES, msg, log, @{@"enabled": @YES});
}

+ (ZBResult *)restoreLog:(NSMutableString *)log {
    NSString *backupDir = SPBackupDir();
    NSString *manifestPath = [backupDir stringByAppendingPathComponent:@"manifest.plist"];
    NSDictionary *manifest = [NSDictionary dictionaryWithContentsOfFile:manifestPath];
    if (![manifest isKindOfClass:NSDictionary.class]) return ZBRes(NO, @"未找到 RC 注入备份，无需还原", log, nil);
    NSArray *records = manifest[@"files"];
    if (![records isKindOfClass:NSArray.class] || records.count == 0) return ZBRes(NO, @"RC 注入备份为空", log, nil);
    NSString *container = [ZBBackend.shared containerForBundle:kSPBundle log:log];
    if (!container.length) return ZBRes(NO, @"未找到 Spotify 数据容器", log, nil);
    NSString *savedContainer = manifest[@"container"];
    if ([savedContainer isKindOfClass:NSString.class] && savedContainer.length && ![savedContainer isEqualToString:container]) {
        return ZBRes(NO, @"Spotify 容器已变化，旧备份无法安全还原（备份仍保留）", log, nil);
    }
    [ZBBackend.shared grantAccess:container];
    NSUInteger restored = 0, failed = 0;
    for (NSDictionary *rec in records) {
        NSString *rel = rec[@"relPath"];
        NSString *backupName = rec[@"backupName"];
        NSString *expected = rec[@"originalSHA256"];
        if (![rel isKindOfClass:NSString.class] || ![backupName isKindOfClass:NSString.class]) { failed++; continue; }
        NSData *backup = ZBReadData([backupDir stringByAppendingPathComponent:backupName], nil);
        if (!backup.length) { failed++; [log appendFormat:@"备份文件缺失：%@\n", backupName]; continue; }
        NSString *full = [container stringByAppendingPathComponent:rel];
        [ZBBackend.shared grantAccess:full];
        NSError *err = nil;
        if (!ZBWritePreserve(full, backup, &err)) {
            failed++;
            [log appendFormat:@"还原失败 %@：%@\n", rel, ZBErrText(err)];
            continue;
        }
        NSData *check = ZBReadData(full, nil);
        NSString *sha = check.length ? ZBSHA256Hex(check) : @"";
        if (expected.length && ![sha isEqualToString:expected]) {
            failed++;
            [log appendFormat:@"回读校验不一致：%@\n", rel];
            continue;
        }
        restored++;
        [log appendFormat:@"已还原 %@（%lu B）\n", rel, (unsigned long)backup.length];
    }
    if (restored == 0) return ZBRes(NO, @"还原失败，请查看日志", log, nil);
    NSString *msg = failed
        ? [NSString stringWithFormat:@"还原 %lu 个文件，失败 %lu 个", (unsigned long)restored, (unsigned long)failed]
        : [NSString stringWithFormat:@"已还原 %lu 个 RC 文件，重启 Spotify 生效", (unsigned long)restored];
    return ZBRes(failed == 0, msg, log, @{@"enabled": @NO});
}

@end
