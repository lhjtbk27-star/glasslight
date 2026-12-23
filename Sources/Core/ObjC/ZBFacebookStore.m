//
//  ZBFacebookStore.m
//  直板也要玻璃 —— Facebook 液态玻璃（com.facebook.Facebook，591.0.0 共享配置）
//
//  写入模型移植自 GlassAssistant 2.0.0（ssdsl0126，GPL-3.0-or-later，基于 WCDuoGlass）
//  的 Sources/FacebookGlassStore.swift / FacebookOverrides.swift：
//    * 自动识别 group.com.facebook.Facebook 共享 AppGroup 容器与 adminMc 映射；
//    * 只合并 mobileconfig/mc_overrides.json 中组 80843 的参数 0、139；
//    * 备份、每次操作历史、写前并发校验与写后回读回滚。
//

#import "ZBStores.h"
#import "ZBBackend.h"
#import <sys/stat.h>
#import <sys/xattr.h>
#import <unistd.h>

static NSString *const kFBBundle = @"com.facebook.Facebook";
static NSString *const kFBGroup = @"group.com.facebook.Facebook";
static NSString *const kFBRelative = @"mobileconfig";
static NSString *const kFBOverrideRelative = @"mobileconfig/mc_overrides.json";
static NSString *const kFBAppGroupParent = @"/private/var/mobile/Containers/Shared/AppGroup";
static NSString *const kFBOverrideGroupKey = @"80843:fbios_navigation_floating_tab_bar";

static NSError *FBError(NSString *message) {
    return [NSError errorWithDomain:@"FacebookGlass" code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"Facebook 操作失败"}];
}
static BOOL FBSetError(NSError **error, NSString *message) {
    if (error) *error = FBError(message);
    return NO;
}
static NSString *FBTrim(NSString *text) {
    return [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}
static BOOL FBNumeric(NSString *text) {
    if (!text.length || text.length > 32) return NO;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c < '0' || c > '9') return NO;
    }
    return YES;
}
static NSArray<NSString *> *FBSplitMax(NSString *text, NSString *separator, NSUInteger maxSplits) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSString *rest = text;
    NSUInteger splits = 0;
    while (splits < maxSplits) {
        NSRange r = [rest rangeOfString:separator];
        if (r.location == NSNotFound) break;
        [out addObject:[rest substringToIndex:r.location]];
        rest = [rest substringFromIndex:r.location + r.length];
        splits++;
    }
    [out addObject:rest];
    return out;
}

#pragma mark - 本地覆盖模型

@interface ZBFacebookOverrides : NSObject
@property (nonatomic, strong, nullable) NSData *data;
@property (nonatomic, strong) NSDictionary *object;
@property (nonatomic, copy, nullable) NSString *groupKey;
@property (nonatomic, copy) NSArray<NSString *> *lines;
@property (nonatomic, strong) NSDictionary<NSNumber *, NSNumber *> *positions;
@property (nonatomic, strong) NSDictionary<NSNumber *, NSNumber *> *values;
@property (nonatomic) BOOL enabled;
@property (nonatomic, copy) NSString *status;
- (nullable instancetype)initWithData:(nullable NSData *)data error:(NSError **)error;
- (nullable NSData *)setting:(BOOL)enabled error:(NSError **)error;
- (nullable NSData *)restoring:(ZBFacebookOverrides *)original error:(NSError **)error;
@end

@implementation ZBFacebookOverrides

static NSDictionary<NSNumber *, NSString *> *FBParameterNames(void) {
    return @{ @0: @"enable_floating_tab_bar_infra", @139: @"use_native_tab_bar" };
}

static NSNumber *FBParameterOfLine(NSString *line) {
    if (![line isKindOfClass:NSString.class]) return nil;
    NSRange r = [line rangeOfString:@":"];
    NSString *head = FBTrim(r.location == NSNotFound ? line : [line substringToIndex:r.location]);
    if (!head.length) return nil;
    for (NSUInteger i = 0; i < head.length; i++) {
        unichar c = [head characterAtIndex:i];
        if (i == 0 && c == '-') continue;
        if (c < '0' || c > '9') return nil;
    }
    long long value = head.longLongValue;
    if (value < INT_MIN || value > INT_MAX) return nil;
    return @((int)value);
}

- (instancetype)initWithData:(NSData *)data error:(NSError **)error {
    if (!(self = [super init])) return nil;
    NSDictionary *decoded = @{};
    if (data) {
        if (!data.length || data.length > 16 * 1024 * 1024) {
            FBSetError(error, @"Facebook 本地覆盖文件结构不兼容，未修改。");
            return nil;
        }
        id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:error];
        if (![value isKindOfClass:NSDictionary.class]) {
            FBSetError(error, @"Facebook 本地覆盖文件结构不兼容，未修改。");
            return nil;
        }
        decoded = value;
    }
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (id key in decoded) {
        if (![key isKindOfClass:NSString.class]) continue;
        NSString *ks = key;
        if ([ks isEqualToString:@"80843"] || [ks hasPrefix:@"80843:"]) [keys addObject:ks];
    }
    if (keys.count > 1) {
        FBSetError(error, @"Facebook 本地覆盖包含重复底栏实验组，未修改。");
        return nil;
    }
    NSString *key = keys.firstObject;
    NSArray<NSString *> *entries = @[];
    if (key) {
        id list = decoded[key];
        if (![list isKindOfClass:NSArray.class]) {
            FBSetError(error, @"Facebook 底栏覆盖参数列表不兼容。");
            return nil;
        }
        for (id line in (NSArray *)list) {
            if (![line isKindOfClass:NSString.class]) {
                FBSetError(error, @"Facebook 底栏覆盖参数列表不兼容。");
                return nil;
            }
        }
        entries = list;
    }
    NSMutableDictionary<NSNumber *, NSNumber *> *positions = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, NSNumber *> *values = [NSMutableDictionary dictionary];
    NSDictionary<NSNumber *, NSString *> *names = FBParameterNames();
    for (NSUInteger index = 0; index < entries.count; index++) {
        NSString *line = entries[index];
        NSNumber *pid = FBParameterOfLine(line);
        if (!pid || !names[pid]) continue;
        if (positions[pid]) {
            FBSetError(error, [NSString stringWithFormat:@"Facebook 本地覆盖包含重复参数 %@，未修改。", pid]);
            return nil;
        }
        NSArray<NSString *> *parts = FBSplitMax(line, @":", 2);
        if (parts.count != 3) {
            FBSetError(error, [NSString stringWithFormat:@"Facebook 底栏参数 %@ 的覆盖值未知，未修改。", pid]);
            return nil;
        }
        NSArray<NSString *> *trimmed = @[FBTrim(parts[0]), FBTrim(parts[1]), FBTrim(parts[2])];
        NSString *last = trimmed[2];
        if (!([last isEqualToString:@"true"] || [last isEqualToString:@"false"] ||
              [last isEqualToString:@"0"] || [last isEqualToString:@"1"])) {
            FBSetError(error, [NSString stringWithFormat:@"Facebook 底栏参数 %@ 的覆盖值未知，未修改。", pid]);
            return nil;
        }
        positions[pid] = @(index);
        values[pid] = @([last isEqualToString:@"true"] || [last isEqualToString:@"1"]);
    }
    _data = data;
    _object = decoded;
    _groupKey = key;
    _lines = entries;
    _positions = positions;
    _values = values;
    _enabled = [values[@0] boolValue] && [values[@139] boolValue];
    BOOL has0 = values[@0] != nil, has139 = values[@139] != nil;
    BOOL v0 = [values[@0] boolValue], v139 = [values[@139] boolValue];
    if (_enabled) _status = @"已设置系统原生底栏覆盖";
    else if (values.count == 0) _status = @"未设置本地覆盖，跟随 Facebook 灰度";
    else if (has0 && has139 && !v0 && !v139) _status = @"已设置关闭覆盖";
    else if (has0 && has139 && v0 && !v139) _status = @"已有自定义浮动底栏覆盖";
    else _status = @"已有部分底栏覆盖";
    return self;
}

- (NSData *)setting:(BOOL)enabled error:(NSError **)error {
    NSDictionary *names = FBParameterNames();
    if ([self.values[@0] boolValue] == enabled && [self.values[@139] boolValue] == enabled && self.data) {
        return self.data;
    }
    NSMutableDictionary *result = [self.object mutableCopy];
    NSMutableArray<NSString *> *entries = [self.lines mutableCopy];
    for (NSNumber *pid in @[@0, @139]) {
        NSString *line = [NSString stringWithFormat:@"%@: %@: %@", pid, names[pid], enabled ? @"true" : @"false"];
        NSNumber *position = self.positions[pid];
        if (position) entries[position.unsignedIntegerValue] = line;
        else [entries addObject:line];
    }
    result[self.groupKey ?: kFBOverrideGroupKey] = entries;
    return [NSJSONSerialization dataWithJSONObject:result
                                           options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                             error:error];
}

- (NSData *)restoring:(ZBFacebookOverrides *)original error:(NSError **)error {
    NSMutableDictionary *result = [self.object mutableCopy];
    NSMutableArray<NSString *> *entries = [NSMutableArray array];
    NSSet<NSNumber *> *removed = [NSSet setWithArray:self.positions.allValues];
    for (NSUInteger i = 0; i < self.lines.count; i++) {
        if (![removed containsObject:@(i)]) [entries addObject:self.lines[i]];
    }
    NSArray<NSNumber *> *pids = [original.positions.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
        return [original.positions[a] compare:original.positions[b]];
    }];
    for (NSNumber *pid in pids) {
        NSUInteger index = original.positions[pid].unsignedIntegerValue;
        NSUInteger insertAt = MIN(index, entries.count);
        [entries insertObject:original.lines[index] atIndex:insertAt];
    }
    NSString *key = self.groupKey ?: original.groupKey ?: kFBOverrideGroupKey;
    if (entries.count == 0 && original.groupKey == nil) [result removeObjectForKey:key];
    else result[key] = entries;
    if (result.count == 0 && original.data == nil) return nil;
    if ([result isEqualToDictionary:original.object]) return original.data;
    if ([result isEqualToDictionary:self.object]) return self.data;
    return [NSJSONSerialization dataWithJSONObject:result
                                           options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                             error:error];
}

@end

#pragma mark - Store

@implementation ZBFacebookStore

#pragma mark 映射校验

+ (BOOL)validateMappingData:(NSData *)data error:(NSError **)error {
    if (data.length > 16 * 1024 * 1024) return FBSetError(error, @"Facebook adminMc 参数映射格式不兼容。");
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!text || ![text hasPrefix:@"v2,"]) {
        return FBSetError(error, @"Facebook adminMc 参数映射格式不兼容。");
    }
    NSArray<NSString *> *sections = [text componentsSeparatedByString:@"*"];
    NSMutableArray<NSString *> *groups = [NSMutableArray array];
    for (NSUInteger i = 1; i < sections.count; i++) {
        NSString *group = sections[i];
        NSString *headerLine = [group componentsSeparatedByString:@"\n"].firstObject ?: @"";
        NSArray<NSString *> *header = [headerLine componentsSeparatedByString:@","];
        if (header.count == 3) {
            unsigned int value = 0;
            NSScanner *scanner = [NSScanner scannerWithString:header[2]];
            if ([scanner scanHexInt:&value] && [scanner isAtEnd] && value == 80843) [groups addObject:group];
        }
    }
    if (groups.count != 1) {
        return FBSetError(error, @"Facebook 映射中未唯一找到底栏实验组 80843。");
    }
    NSString *group = groups[0];
    NSArray<NSString *> *rows = [group componentsSeparatedByString:@"\n"];
    if (!rows.count || ![rows[0] hasPrefix:@"fbios_navigation_floating_tab_bar,"]) {
        return FBSetError(error, @"Facebook 底栏实验组名称不匹配。");
    }
    long long pid = -1;
    NSMutableDictionary<NSNumber *, NSString *> *found = [NSMutableDictionary dictionary];
    NSDictionary<NSNumber *, NSString *> *expected = FBParameterNames();
    for (NSUInteger i = 1; i < rows.count; i++) {
        NSString *row = rows[i];
        if (!row.length) continue;
        NSArray<NSString *> *fields = [row componentsSeparatedByString:@","];
        long long delta = 0;
        if (fields.count < 2) return FBSetError(error, @"Facebook 底栏参数增量映射不兼容。");
        if (fields[1].length == 0) delta = 1;
        else {
            NSScanner *scanner = [NSScanner scannerWithString:fields[1]];
            unsigned int value = 0;
            if (![scanner scanHexInt:&value] || ![scanner isAtEnd]) {
                return FBSetError(error, @"Facebook 底栏参数增量映射不兼容。");
            }
            delta = value;
        }
        if (delta <= 0 || delta > 65535 || pid > 65535 - delta) {
            return FBSetError(error, @"Facebook 底栏参数增量映射不兼容。");
        }
        pid += delta;
        if (expected[@(pid)]) found[@(pid)] = fields[0];
    }
    if (![found isEqualToDictionary:expected]) {
        return FBSetError(error, @"Facebook 底栏参数编号或名称已变更，未修改。");
    }
    return YES;
}

#pragma mark 路径与身份

+ (nullable NSString *)normalizedRoot:(NSString *)path error:(NSError **)error {
    if (![path isKindOfClass:NSString.class] || !path.length) {
        FBSetError(error, @"Facebook 共享目录路径无效。");
        return nil;
    }
    if ([path rangeOfString:@"\0"].location != NSNotFound ||
        [[path componentsSeparatedByString:@"/"] containsObject:@".."] ||
        [[path componentsSeparatedByString:@"/"] containsObject:@"."]) {
        FBSetError(error, @"Facebook 共享目录路径无效。");
        return nil;
    }
    NSString *root = [path stringByStandardizingPath];
    if ([root hasPrefix:@"/var/"]) root = [@"/private" stringByAppendingString:root];
    NSString *prefix = @"/private/var/mobile/Containers/Shared/AppGroup/";
    if (![root hasPrefix:prefix] ||
        ![NSUUID.alloc initWithUUIDString:[root substringFromIndex:prefix.length]]) {
        FBSetError(error, @"请填写 Facebook 的共享 AppGroup 容器根目录。");
        return nil;
    }
    return root;
}

+ (nullable NSString *)safePathUnderRoot:(NSString *)root relative:(NSString *)relative
                                directory:(BOOL)directory allowMissing:(BOOL)allowMissing
                                    error:(NSError **)error {
    NSArray<NSString *> *parts = [relative componentsSeparatedByString:@"/"];
    if ([parts containsObject:@".."] || [parts containsObject:@"."] || [parts containsObject:@""]) {
        FBSetError(error, @"Facebook 文件路径无效。");
        return nil;
    }
    NSString *cursor = root;
    NSInteger lastIndex = (NSInteger)parts.count;
    for (NSInteger index = 0; index <= lastIndex; index++) {
        NSString *part = index == 0 ? @"" : parts[(NSUInteger)(index - 1)];
        if (part.length) cursor = [cursor stringByAppendingPathComponent:part];
        struct stat info;
        if (lstat(cursor.fileSystemRepresentation, &info) != 0) {
            if (allowMissing && index == lastIndex && errno == ENOENT) return cursor;
            FBSetError(error, [NSString stringWithFormat:@"无法读取 Facebook 路径 %@（系统错误 %d）。", part, errno]);
            return nil;
        }
        mode_t expected = (index == lastIndex && !directory) ? S_IFREG : S_IFDIR;
        if ((info.st_mode & S_IFMT) != expected) {
            FBSetError(error, @"Facebook 路径包含符号链接或文件类型异常。");
            return nil;
        }
    }
    return cursor;
}

+ (nullable NSData *)readRoot:(NSString *)root relative:(NSString *)relative maxSize:(NSUInteger)maxSize
                       optional:(BOOL)optional error:(NSError **)error {
    NSString *path = [self safePathUnderRoot:root relative:relative directory:NO allowMissing:optional error:error];
    if (!path) return nil;
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) {
        if (optional && errno == ENOENT) return nil;
        FBSetError(error, [NSString stringWithFormat:@"无法打开 Facebook 文件 %@（系统错误 %d），请检查连接设置。", path.lastPathComponent, errno]);
        return nil;
    }
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) {
        FBSetError(error, [NSString stringWithFormat:@"无法打开 Facebook 文件 %@（系统错误 %d），请检查连接设置。", path.lastPathComponent, errno]);
        return nil;
    }
    NSMutableData *data = [NSMutableData data];
    uint8_t buffer[65536];
    BOOL failed = NO;
    for (;;) {
        ssize_t n = read(fd, buffer, sizeof(buffer));
        if (n < 0) {
            if (errno == EINTR) continue;
            failed = YES;
            break;
        }
        if (n == 0) break;
        if (data.length + (NSUInteger)n > maxSize) { failed = YES; break; }
        [data appendBytes:buffer length:(NSUInteger)n];
    }
    close(fd);
    if (failed || data.length == 0 || data.length > maxSize) {
        FBSetError(error, @"Facebook 配置为空或过大。");
        return nil;
    }
    return data;
}

+ (BOOL)validateIdentity:(NSString *)root log:(NSMutableString *)log error:(NSError **)error {
    uint8_t bytes[512] = {0};
    ssize_t count = getxattr(root.fileSystemRepresentation, "com.apple.containermanager.identifier", bytes, sizeof(bytes), 0, 0);
    if (count > 0) {
        NSData *identData = [NSData dataWithBytes:bytes length:(NSUInteger)count];
        NSString *identity = [[NSString alloc] initWithData:identData encoding:NSUTF8StringEncoding];
        identity = [identity componentsSeparatedByString:@"\0"].firstObject;
        if (identity.length) {
            if (![identity isEqualToString:kFBGroup]) {
                return FBSetError(error, @"共享目录标识属于其他应用，未进行修改。");
            }
            [log appendString:@"通过目录属性确认 Facebook 共享容器。\n"];
            return YES;
        }
    }
    NSError *metaError = nil;
    NSData *metadata = [self readRoot:root relative:@".com.apple.mobile_container_manager.metadata.plist"
                              maxSize:256 * 1024 optional:YES error:&metaError];
    if (metaError) {
        [log appendFormat:@"系统元数据不可读，尝试 Facebook 配置校验。%@\n", metaError.localizedDescription];
        return [self validateConfigurationIdentity:root log:log error:error];
    }
    if (metadata) {
        id plist = [NSPropertyListSerialization propertyListWithData:metadata options:0 format:NULL error:nil];
        if (![plist isKindOfClass:NSDictionary.class] ||
            ![((NSDictionary *)plist)[@"MCMMetadataIdentifier"] isEqual:kFBGroup]) {
            return FBSetError(error, @"共享目录元数据与 Facebook 不匹配，未进行修改。");
        }
        [log appendString:@"通过系统元数据确认 Facebook 共享容器。\n"];
        return YES;
    }
    return [self validateConfigurationIdentity:root log:log error:error];
}

+ (BOOL)validateConfigurationIdentity:(NSString *)root log:(NSMutableString *)log error:(NSError **)error {
    if (![self mappingRoot:root error:error]) return NO;
    [log appendString:@"通过 Facebook adminMc 映射及底栏参数确认共享容器。\n"];
    return YES;
}

+ (nullable NSDictionary<NSString *, NSData *> *)mappingRoot:(NSString *)root error:(NSError **)error {
    NSString *base = [self safePathUnderRoot:root relative:kFBRelative directory:YES allowMissing:NO error:error];
    if (!base) return nil;
    NSError *listError = nil;
    NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:base error:&listError];
    if (!names) {
        if (error) *error = FBError([@"无法读取 Facebook 配置目录：" stringByAppendingString:listError.localizedDescription ?: @"未知错误"]);
        return nil;
    }
    NSArray<NSString *> *accounts = [[names filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *name, NSDictionary *bindings) {
        return [name hasSuffix:@".data"] && FBNumeric([name substringToIndex:name.length - 5]);
    }]] sortedArrayUsingSelector:@selector(compare:)];
    NSMutableDictionary<NSString *, NSData *> *result = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *failures = [NSMutableArray array];
    for (NSString *account in accounts) {
        NSString *path = [NSString stringWithFormat:@"%@/%@/params_map_kMobileConfigAdminId.txt", kFBRelative, account];
        NSError *readError = nil;
        NSData *data = [self readRoot:root relative:path maxSize:16 * 1024 * 1024 optional:YES error:&readError];
        if (!data) {
            if (readError) [failures addObject:readError.localizedDescription];
            continue;
        }
        NSError *mappingError = nil;
        if (![self validateMappingData:data error:&mappingError]) {
            [failures addObject:mappingError.localizedDescription ?: @"Facebook adminMc 参数映射格式不兼容。"];
            continue;
        }
        result[path] = data;
    }
    if (result.count == 0) {
        NSString *suffix = failures.count ? [@"\n" stringByAppendingString:[[failures subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)2, failures.count))] componentsJoinedByString:@"\n"]] : @"";
        if (error) *error = FBError([@"没有可校验的 Facebook adminMc 映射，请先打开 Facebook 首页。" stringByAppendingString:suffix]);
        return nil;
    }
    return result;
}

#pragma mark 发现与授权

+ (void)recordDiscovery:(NSString *)text log:(NSMutableString *)log {
    [log appendString:text];
    ZBDebugLog(@"Facebook 目录发现：%@", text);
}

+ (nullable NSString *)discoverWithLog:(NSMutableString *)log error:(NSError **)error {
    int64_t token = [ZBBackend.shared grantAccess:kFBAppGroupParent];
    if (token < 0) {
        FBSetError(error, @"无法访问 Facebook 共享目录，请检查连接与签名设置。");
        return nil;
    }
    NSError *listError = nil;
    NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:kFBAppGroupParent error:&listError];
    if (!names) {
        if (error) *error = FBError([@"无法列出 AppGroup 共享容器，请检查访问方式。\n" stringByAppendingString:listError.localizedDescription ?: @""]);
        return nil;
    }
    NSArray<NSString *> *sorted = [names sortedArrayUsingSelector:@selector(compare:)];
    NSMutableArray<NSString *> *matches = [NSMutableArray array];
    NSMutableArray<NSString *> *failures = [NSMutableArray array];
    for (NSString *name in sorted) {
        if (![NSUUID.alloc initWithUUIDString:name]) continue;
        NSString *root = [kFBAppGroupParent stringByAppendingPathComponent:name];
        struct stat info;
        NSString *relative = [root stringByAppendingPathComponent:kFBRelative];
        if (lstat(relative.fileSystemRepresentation, &info) != 0 && errno == ENOENT) continue;
        NSError *candidateError = nil;
        BOOL ok = [self safePathUnderRoot:root relative:kFBRelative directory:YES allowMissing:NO error:&candidateError] != nil;
        if (ok) ok = [self validateIdentity:root log:log error:&candidateError];
        if (ok) ok = [self mappingRoot:root error:&candidateError] != nil;
        if (ok) [matches addObject:root];
        else [failures addObject:[NSString stringWithFormat:@"容器 %@…，%@", [name substringToIndex:MIN((NSUInteger)8, name.length)],
                                  candidateError.localizedDescription ?: @"校验失败"]];
    }
    NSString *detail = [NSString stringWithFormat:@"扫描 %lu 项，命中 %lu 项。\n%@", (unsigned long)names.count,
                        (unsigned long)matches.count,
                        failures.count ? [[failures subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)5, failures.count))] componentsJoinedByString:@"\n"] : @""];
    [self recordDiscovery:detail log:log];
    if (matches.count == 1) return matches[0];
    if (error) {
        if (matches.count > 1) *error = FBError(@"发现多个 Facebook 共享目录，请在连接信息中指定当前目录。");
        else {
            NSString *reason = failures.count ? [[failures subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)5, failures.count))] componentsJoinedByString:@"\n"] : @"";
            *error = FBError([@"未能确认 Facebook 共享目录，请先登录并打开首页。\n" stringByAppendingString:reason]);
        }
    }
    return nil;
}

+ (nullable id)accessContainer:(NSString *)container log:(NSMutableString *)log error:(NSError **)error
                         block:(id _Nullable (^)(NSString *root, NSError **error))block {
    NSString *root = [self normalizedRoot:container error:error];
    if (!root) return nil;
    // 共享容器需要与发现阶段使用同一父目录授权，单独授权 UUID 目录时系统可能只允许打开目录本身。
    int64_t token = [ZBBackend.shared grantAccess:root.stringByDeletingLastPathComponent];
    if (token < 0) {
        FBSetError(error, @"无法访问 Facebook 共享目录，请检查连接与签名设置。");
        return nil;
    }
    if (![self validateIdentity:root log:log error:error]) return nil;
    return block(root, error);
}

#pragma mark 状态 / 基线

+ (nullable NSDictionary *)loadStateRoot:(NSString *)root error:(NSError **)error {
    NSDictionary *mapping = [self mappingRoot:root error:error];
    if (!mapping) return nil;
    NSError *readError = nil;
    NSData *data = [self readRoot:root relative:kFBOverrideRelative maxSize:16 * 1024 * 1024 optional:YES error:&readError];
    if (readError) {
        if (error) *error = readError;
        return nil;
    }
    NSError *overrideError = nil;
    ZBFacebookOverrides *overrides = [[ZBFacebookOverrides alloc] initWithData:data error:&overrideError];
    if (!overrides) {
        if (error) *error = overrideError ?: FBError(@"Facebook 本地覆盖解析失败。");
        return nil;
    }
    return @{@"mapping": mapping, @"overrides": overrides};
}

+ (NSString *)baselineURLForRoot:(NSString *)root {
    return [[ZBBackupDir(@"Facebook") stringByAppendingPathComponent:@"OriginalOverrides"]
            stringByAppendingPathComponent:[root.lastPathComponent stringByAppendingString:@".plist"]];
}

+ (nullable ZBFacebookOverrides *)baselineForRoot:(NSString *)root error:(NSError **)error {
    NSString *url = [self baselineURLForRoot:root];
    NSData *raw = [NSData dataWithContentsOfFile:url];
    id parsed = raw ? [NSPropertyListSerialization propertyListWithData:raw options:0 format:NULL error:error] : nil;
    if (![parsed isKindOfClass:NSDictionary.class]) {
        FBSetError(error, @"没有可用的 Facebook 本地覆盖备份。");
        return nil;
    }
    NSDictionary *value = parsed;
    BOOL existed = [value[@"existed"] isKindOfClass:NSNumber.class] && [value[@"existed"] boolValue];
    if (![value[@"format"] isKindOfClass:NSNumber.class] || [value[@"format"] intValue] != 1 ||
        ![value[@"container"] isEqual:root.lastPathComponent] ||
        ![value[@"existed"] isKindOfClass:NSNumber.class]) {
        FBSetError(error, @"没有可用的 Facebook 本地覆盖备份。");
        return nil;
    }
    NSData *data = value[@"data"];
    if (data && ![data isKindOfClass:NSData.class]) {
        FBSetError(error, @"Facebook 本地覆盖备份不完整。");
        return nil;
    }
    if (existed != (data != nil)) {
        FBSetError(error, @"Facebook 本地覆盖备份不完整。");
        return nil;
    }
    NSError *overrideError = nil;
    ZBFacebookOverrides *overrides = [[ZBFacebookOverrides alloc] initWithData:data error:&overrideError];
    if (!overrides) {
        if (error) *error = overrideError;
        return nil;
    }
    return overrides;
}

+ (BOOL)savePlist:(NSDictionary *)plist toURL:(NSURL *)url error:(NSError **)error {
    if (![[NSFileManager defaultManager] createDirectoryAtURL:url.URLByDeletingLastPathComponent
                                  withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:plist format:NSPropertyListBinaryFormat_v1_0
                                                              options:0 error:error];
    if (!data) return NO;
    return [data writeToURL:url options:NSDataWritingAtomic error:error];
}

+ (BOOL)preserveAttributes:(NSDictionary *)source atPath:(NSString *)path error:(NSError **)error {
    if (!source.count) return YES;
    NSMutableDictionary *kept = [NSMutableDictionary dictionary];
    if (source[NSFilePosixPermissions]) kept[NSFilePosixPermissions] = source[NSFilePosixPermissions];
    if (source[NSFileProtectionKey]) kept[NSFileProtectionKey] = source[NSFileProtectionKey];
    if (!kept.count) return YES;
    return [[NSFileManager defaultManager] setAttributes:kept ofItemAtPath:path error:error];
}

+ (BOOL)writeOverride:(nullable NSData *)data target:(NSString *)target attributes:(NSDictionary *)attributes error:(NSError **)error {
    if (data) {
        if (![data writeToFile:target options:NSDataWritingAtomic error:error]) return NO;
        return [self preserveAttributes:attributes atPath:target error:error];
    }
    if (ZBFileExists(target)) {
        return [[NSFileManager defaultManager] removeItemAtPath:target error:error];
    }
    return YES;
}

#pragma mark 操作

+ (nullable NSString *)changeContainer:(NSString *)container restore:(BOOL)restore enabled:(BOOL)enabled
                                    log:(NSMutableString *)log error:(NSError **)error {
    __block NSString *resultMessage = nil;
    NSError *opError = nil;
    id ok = [self accessContainer:container log:log error:&opError block:^id _Nullable(NSString *root, NSError **err) {
        NSDictionary *state = [self loadStateRoot:root error:err];
        if (!state) return nil;
        NSDictionary *mapping = state[@"mapping"];
        ZBFacebookOverrides *overrides = state[@"overrides"];
        NSString *originalPath = [self baselineURLForRoot:root];
        BOOL hasBaseline = ZBFileExists(originalPath);
        ZBFacebookOverrides *baseline = nil;
        if (hasBaseline) {
            baseline = [self baselineForRoot:root error:err];
            if (!baseline) return nil;
        }
        NSData *replacement = nil;
        if (restore) {
            if (!baseline) {
                if (err) *err = FBError(@"没有可用的 Facebook 本地覆盖备份。");
                return nil;
            }
            replacement = [overrides restoring:baseline error:err];
            if (err && *err) return nil;
        } else {
            replacement = [overrides setting:enabled error:err];
            if (!replacement && err && *err) return nil;
        }
        BOOL same = (replacement == overrides.data) ||
                    (replacement && overrides.data && [replacement isEqualToData:overrides.data]);
        if (same) {
            resultMessage = @"本地覆盖已是目标状态，无需重复写入。";
            return @YES;
        }
        NSString *history = [[ZBBackupDir(@"Facebook") stringByAppendingPathComponent:@"History"]
                             stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        if (![[NSFileManager defaultManager] createDirectoryAtPath:history withIntermediateDirectories:YES
                                       attributes:nil error:err]) return nil;
        if (overrides.data) {
            if (![overrides.data writeToURL:[NSURL fileURLWithPath:[history stringByAppendingPathComponent:@"mc_overrides.json"]]
                                    options:NSDataWritingAtomic error:err]) return nil;
        }
        NSDictionary *operationRecord = @{@"container": root, @"overrideExisted": @(overrides.data != nil)};
        if (![self savePlist:operationRecord
                       toURL:[NSURL fileURLWithPath:[history stringByAppendingPathComponent:@"operation.plist"]]
                       error:err]) return nil;
        // 写前重新读取，确认映射与覆盖文件未变化。
        NSDictionary *current = [self loadStateRoot:root error:err];
        if (!current) return nil;
        ZBFacebookOverrides *currentOverrides = current[@"overrides"];
        if (![current[@"mapping"] isEqualToDictionary:mapping] ||
            !((currentOverrides.data == overrides.data) ||
              (currentOverrides.data && overrides.data && [currentOverrides.data isEqualToData:overrides.data]))) {
            if (err) *err = FBError(@"Facebook 配置刚刚发生变化，请完全退出 Facebook 后刷新重试。");
            return nil;
        }
        if (!hasBaseline) {
            NSMutableDictionary *record = [NSMutableDictionary dictionaryWithDictionary:@{
                @"format": @1, @"container": root.lastPathComponent, @"existed": @(overrides.data != nil)
            }];
            if (overrides.data) record[@"data"] = overrides.data;
            if (![self savePlist:record toURL:[NSURL fileURLWithPath:originalPath] error:err]) return nil;
        }
        NSString *target = [self safePathUnderRoot:root relative:kFBOverrideRelative
                                         directory:NO allowMissing:YES error:err];
        if (!target) return nil;
        NSDictionary *attributes = @{};
        if (overrides.data) {
            NSError *attrError = nil;
            NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:target error:&attrError];
            if (!attrs) {
                if (err) *err = attrError;
                return nil;
            }
            attributes = attrs;
        }
        NSError *writeError = nil;
        if (![self writeOverride:replacement target:target attributes:attributes error:&writeError]) {
            if (err) *err = writeError;
            return nil;
        }
        // 写后回读校验。
        NSError *verifyError = nil;
        NSDictionary *verified = [self loadStateRoot:root error:&verifyError];
        ZBFacebookOverrides *verifiedOverrides = verified[@"overrides"];
        BOOL verifiedOK = verified && [verified[@"mapping"] isEqualToDictionary:mapping] &&
            ((verifiedOverrides.data == replacement) ||
             (verifiedOverrides.data && replacement && [verifiedOverrides.data isEqualToData:replacement]));
        if (!verifiedOK) {
            NSString *cause = verifyError.localizedDescription ?: @"Facebook 写后回读不一致。";
            BOOL rollbackOK = YES;
            NSError *rbError = nil;
            if (![self writeOverride:overrides.data target:target attributes:attributes error:&rbError]) rollbackOK = NO;
            else {
                NSData *after = [self readRoot:root relative:kFBOverrideRelative maxSize:16 * 1024 * 1024
                                       optional:YES error:nil];
                BOOL sameAsOld = (after == overrides.data) ||
                    (after && overrides.data && [after isEqualToData:overrides.data]);
                if (!sameAsOld) rollbackOK = NO;
            }
            if (err) {
                *err = rollbackOK
                    ? FBError([@"Facebook 操作未完成，已保留备份。" stringByAppendingString:cause])
                    : FBError([NSString stringWithFormat:@"Facebook 写入失败且回滚未完成，原文件位于 %@。%@", history, cause]);
            }
            return nil;
        }
        if (restore) resultMessage = @"已恢复首次操作前的底栏覆盖，其他灰度保持当前值，请重新打开 Facebook。";
        else if (enabled) resultMessage = @"已写入系统原生底栏覆盖，请重新打开 Facebook。带 Home 键设备仍受 Facebook 的设备判断限制。";
        else resultMessage = @"已写入关闭覆盖，请重新打开 Facebook。";
        return @YES;
    }];
    if (!ok) {
        if (error) *error = opError ?: FBError(@"Facebook 操作失败");
        return nil;
    }
    [log appendFormat:@"%@\n", resultMessage];
    return resultMessage;
}

+ (ZBResult *)inspectWithLog:(NSMutableString *)log {
    [log appendString:@"正在检查 Facebook 共享配置（只读）…\n"];
    NSError *error = nil;
    NSString *container = [self discoverWithLog:log error:&error];
    if (!container) return ZBRes(NO, error.localizedDescription, log, nil);
    [log appendFormat:@"共享容器：%@\n", container];
    NSError *opError = nil;
    id state = [self accessContainer:container log:log error:&opError block:^id _Nullable(NSString *root, NSError **err) {
        NSDictionary *state = [self loadStateRoot:root error:err];
        if (!state) return nil;
        ZBFacebookOverrides *overrides = state[@"overrides"];
        NSDictionary *mapping = state[@"mapping"];
        BOOL canRestore = ZBFileExists([self baselineURLForRoot:root]) &&
                          [self baselineForRoot:root error:nil] != nil;
        return @{@"container": root, @"mappingCount": @(mapping.count), @"enabled": @(overrides.enabled),
                 @"status": overrides.status ?: @"", @"canRestore": @(canRestore)};
    }];
    if (!state) return ZBRes(NO, opError.localizedDescription ?: @"Facebook 检查失败", log, nil);
    BOOL enabled = [state[@"enabled"] boolValue];
    [log appendFormat:@"adminMc 映射 %@ 份；底栏覆盖：%@；原始备份：%@\n", state[@"mappingCount"],
     state[@"status"], [state[@"canRestore"] boolValue] ? @"有" : @"无"];
    return ZBRes(YES, enabled ? @"Facebook 系统原生底栏覆盖已开启" : @"Facebook 系统原生底栏覆盖未开启", log, @{
        @"enabled": @(enabled), @"container": state[@"container"], @"status": state[@"status"] ?: @"",
        @"canRestore": state[@"canRestore"] ?: @NO
    });
}

+ (ZBResult *)setEnabled:(BOOL)enabled log:(NSMutableString *)log {
    [log appendString:enabled ? @"正在写入 Facebook 原生底栏覆盖…\n" : @"正在写入 Facebook 关闭覆盖…\n"];
    NSError *error = nil;
    NSString *container = [self discoverWithLog:log error:&error];
    if (!container) return ZBRes(NO, error.localizedDescription, log, nil);
    [log appendFormat:@"共享容器：%@\n", container];
    NSString *message = [self changeContainer:container restore:NO enabled:enabled log:log error:&error];
    if (!message) return ZBRes(NO, error.localizedDescription, log, @{@"enabled": @NO});
    ZBResult *check = [self inspectWithLog:log];
    if (check.ok) return ZBRes(YES, message, log, check.info);
    return ZBRes(YES, [message stringByAppendingFormat:@"\n配置已写入，但重新检测失败：%@", check.message],
                 log, @{@"enabled": @(enabled)});
}

+ (ZBResult *)restoreLog:(NSMutableString *)log {
    [log appendString:@"正在恢复 Facebook 原始底栏覆盖…\n"];
    NSError *error = nil;
    NSString *container = [self discoverWithLog:log error:&error];
    if (!container) return ZBRes(NO, error.localizedDescription, log, @{@"enabled": @NO});
    [log appendFormat:@"共享容器：%@\n", container];
    NSString *message = [self changeContainer:container restore:YES enabled:NO log:log error:&error];
    if (!message) return ZBRes(NO, error.localizedDescription, log, @{@"enabled": @YES});
    ZBResult *check = [self inspectWithLog:log];
    if (check.ok) return ZBRes(YES, message, log, check.info);
    return ZBRes(YES, [message stringByAppendingFormat:@"\n配置已恢复，但重新检测失败：%@", check.message],
                 log, @{@"enabled": @NO});
}

@end
