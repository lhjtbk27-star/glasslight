//
//  ZBInstagramStore.m
//  直板也要玻璃 —— Instagram 液态玻璃（com.burbn.instagram，459.1.0）
//
//  写入模型移植自 GlassAssistant 2.0.0（ssdsl0126，GPL-3.0-or-later，基于 WCDuoGlass）
//  的 Sources/InstagramGlassStore.swift / InstagramConfiguration.swift / InstagramOverrides.swift：
//    * 自动识别 group.com.burbn.instagram 共享 AppGroup 容器与已登录账号；
//    * 读取账号当前 mctable 与参数映射，只合并 mc_overrides.json 中的底栏样式参数；
//    * 默认样式 2（系统原生），可选样式 1（Instagram 自制），0 为关闭；
//    * 本地覆盖备份、每次操作历史、写前并发校验与写后回读回滚。
//

#import "ZBStores.h"
#import "ZBBackend.h"
#import <sys/stat.h>
#import <sys/xattr.h>
#import <unistd.h>

static NSString *const kIGBundle = @"com.burbn.instagram";
static NSString *const kIGGroup = @"group.com.burbn.instagram";
static NSString *const kIGRelative = @"Documents/mobileconfig";
static NSString *const kIGAppGroupParent = @"/private/var/mobile/Containers/Shared/AppGroup";
static NSString *const kIGOverrideKey = @"98398:ig_ios_igds_lucent_m1";

static NSError *IGError(NSString *message) {
    return [NSError errorWithDomain:@"InstagramGlass" code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"Instagram 操作失败"}];
}
static BOOL IGSetError(NSError **error, NSString *message) {
    if (error) *error = IGError(message);
    return NO;
}
static BOOL IGSameData(NSData *a, NSData *b) {
    if (a == b) return YES;
    if (!a || !b) return NO;
    return [a isEqualToData:b];
}
static BOOL IGNumeric(NSString *text) {
    if (!text.length || text.length > 32) return NO;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c < '0' || c > '9') return NO;
    }
    return YES;
}
static NSString *IGStateText(NSNumber *value) {
    if (!value) return @"暂不可读取";
    switch (value.longLongValue) {
        case 2: return @"系统原生样式已开启";
        case 1: return @"Instagram 样式已开启";
        default: return @"未开启";
    }
}

#pragma mark - 配置表

@interface ZBInstagramConfiguration : NSObject
@property (nonatomic, strong) NSData *data;
@property (nonatomic) NSUInteger valueOffset;
@property (nonatomic) long long value;
- (nullable instancetype)initWithTable:(NSData *)table map:(NSData *)map error:(NSError **)error;
- (nullable NSData *)settingValue:(long long)value error:(NSError **)error;
@end

static BOOL IGCheck(NSData *data, long long offset, long long count, NSError **error) {
    if (offset < 0 || count < 0 || offset > (long long)data.length ||
        count > (long long)data.length - offset) {
        return IGSetError(error, @"Instagram 配置表截断或偏移越界，未修改。");
    }
    return YES;
}
static BOOL IGReadUInt(NSData *data, long long offset, NSInteger width, uint64_t *out, NSError **error) {
    if (width <= 0 || !IGCheck(data, offset, width, error)) return NO;
    const uint8_t *bytes = data.bytes;
    uint64_t value = 0;
    for (NSInteger i = 0; i < width; i++) value |= (uint64_t)bytes[offset + i] << (i * 8);
    if (out) *out = value;
    return YES;
}

@implementation ZBInstagramConfiguration

- (instancetype)initWithTable:(NSData *)table map:(NSData *)map error:(NSError **)error {
    if (!(self = [super init])) return nil;
    if (map.length > 8 * 1024 * 1024) {
        IGSetError(error, @"Instagram 参数映射无法读取。");
        return nil;
    }
    NSString *text = [[NSString alloc] initWithData:map encoding:NSUTF8StringEncoding];
    if (!text) {
        IGSetError(error, @"Instagram 参数映射无法读取。");
        return nil;
    }
    NSArray<NSString *> *lines = [text componentsSeparatedByString:@"\n"];
    NSString *header = lines.firstObject ?: @"";
    NSArray<NSString *> *headerFields = [header componentsSeparatedByString:@","];
    NSString *schema = headerFields.count == 3 ? headerFields[1] : @"";
    NSString *declaredGroupsText = headerFields.count == 3 ? headerFields[2] : @"";
    BOOL schemaHex = schema.length == 32 && strlen(schema.UTF8String) == 32;
    for (NSUInteger i = 0; schemaHex && i < schema.length; i++) {
        unichar c = [schema characterAtIndex:i];
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'))) schemaHex = NO;
    }
    if (![headerFields.firstObject isEqualToString:@"v2"] || !schemaHex || !IGNumeric(declaredGroupsText)) {
        IGSetError(error, @"Instagram 灰度映射尚未适配，请保留当前配置并反馈版本。");
        return nil;
    }
    long long declaredGroups = declaredGroupsText.longLongValue;
    NSInteger group = -1;
    BOOL matchedGroup = NO;
    NSUInteger matches = 0;
    NSUInteger parameterIndex = NSNotFound;
    for (NSUInteger i = 1; i < lines.count; i++) {
        NSString *line = lines[i];
        if (!line.length) continue;
        NSArray<NSString *> *fields = [line componentsSeparatedByString:@","];
        if ([fields.firstObject isEqualToString:@"*"]) {
            group++;
            matchedGroup = NO;
            for (NSUInteger f = 1; f < fields.count; f++) {
                if ([fields[f].lowercaseString isEqualToString:@"1805e"]) matchedGroup = YES;
            }
        } else if (matchedGroup && fields.count == 4 &&
                   [fields[0] isEqualToString:@""] && [fields[1] isEqualToString:@""] &&
                   [fields[2] isEqualToString:@"8"] && fields[3].length >= 1 && fields[3].length <= 8) {
            BOOL hex = YES;
            for (NSUInteger c = 0; c < fields[3].length; c++) {
                unichar ch = [fields[3] characterAtIndex:c];
                if (!((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f') || (ch >= 'A' && ch <= 'F'))) {
                    hex = NO;
                    break;
                }
            }
            if (hex) {
                unsigned int parsed = 0;
                NSScanner *scanner = [NSScanner scannerWithString:fields[3]];
                if ([scanner scanHexInt:&parsed]) {
                    if (matches == 0) parameterIndex = parsed;
                    matches++;
                }
            }
        }
    }
    if (group + 1 != declaredGroups || matches != 1 || parameterIndex == NSNotFound) {
        IGSetError(error, @"Instagram 底栏参数映射不唯一或不兼容，未修改。");
        return nil;
    }
    if (table.length < 16 || table.length > 16 * 1024 * 1024) {
        IGSetError(error, @"Instagram 配置表头或长度不兼容。");
        return nil;
    }
    const uint8_t *head = table.bytes;
    if (head[0] != 0x3c || head[1] != 0xf1 || head[2] != 0x01 || head[3] != 0x08) {
        IGSetError(error, @"Instagram 配置表头或长度不兼容。");
        return nil;
    }
    uint64_t lengthValue = 0;
    if (!IGReadUInt(table, 4, 4, &lengthValue, error)) return nil;
    if (lengthValue != (uint64_t)table.length) {
        IGSetError(error, @"Instagram 配置表头或长度不兼容。");
        return nil;
    }
    uint64_t relativeRoot = 0;
    if (!IGReadUInt(table, 8, 4, &relativeRoot, error)) return nil;
    long long root = 8 + (long long)relativeRoot;
    uint64_t distanceRaw = 0;
    if (!IGReadUInt(table, root, 4, &distanceRaw, error)) return nil;
    int32_t distance = (int32_t)(uint32_t)distanceRaw;
    long long vtable = root - (long long)distance;
    uint64_t vtableSizeRaw = 0, objectSizeRaw = 0;
    if (!IGReadUInt(table, vtable, 2, &vtableSizeRaw, error) ||
        !IGReadUInt(table, vtable + 2, 2, &objectSizeRaw, error)) return nil;
    long long vtableSize = (long long)vtableSizeRaw;
    long long objectSize = (long long)objectSizeRaw;
    if (vtableSize < 12 || vtableSize % 2 != 0 || objectSize < 4) {
        IGSetError(error, @"Instagram 配置表结构不兼容。");
        return nil;
    }
    if (!IGCheck(table, vtable, vtableSize, error) || !IGCheck(table, root, objectSize, error)) return nil;

    BOOL (^vector)(NSInteger, NSInteger, long long *, long long *, NSError **) =
        ^BOOL(NSInteger field, NSInteger width, long long *startOut, long long *countOut, NSError **ve) {
            if (4 + field * 2 + 2 > vtableSize) {
                IGSetError(ve, @"Instagram 配置缺少目标字段。");
                return NO;
            }
            uint64_t memberRaw = 0;
            if (!IGReadUInt(table, vtable + 4 + field * 2, 2, &memberRaw, ve)) return NO;
            long long member = (long long)memberRaw;
            if (member < 4 || member > objectSize - 4) {
                IGSetError(ve, @"Instagram 配置字段偏移无效。");
                return NO;
            }
            long long address = root + member;
            uint64_t relative = 0;
            if (!IGReadUInt(table, address, 4, &relative, ve)) return NO;
            if (relative < 4) {
                IGSetError(ve, @"Instagram 配置向量偏移无效。");
                return NO;
            }
            long long start = address + (long long)relative;
            uint64_t count = 0;
            if (!IGReadUInt(table, start, 4, &count, ve)) return NO;
            if (count > (uint64_t)(table.length / (NSUInteger)width)) {
                IGSetError(ve, @"Instagram 配置向量长度无效。");
                return NO;
            }
            if (!IGCheck(table, start + 4, (long long)count * width, ve)) return NO;
            if (startOut) *startOut = start + 4;
            if (countOut) *countOut = (long long)count;
            return YES;
        };

    long long identityStart = 0, identityCount = 0;
    if (!vector(0, 1, &identityStart, &identityCount, error)) return nil;
    if (identityCount != 32 ||
        memcmp((const uint8_t *)table.bytes + identityStart, schema.UTF8String, 32) != 0) {
        IGSetError(error, @"Instagram 配置表与参数映射不匹配，未修改。");
        return nil;
    }
    long long integersStart = 0, metadataStart = 0, integersCount = 0, metadataCount = 0;
    if (!vector(3, 8, &integersStart, &integersCount, error) ||
        !vector(4, 4, &metadataStart, &metadataCount, error)) return nil;
    if (integersCount <= 0 || metadataCount != integersCount ||
        parameterIndex >= (NSUInteger)integersCount) {
        IGSetError(error, @"Instagram 整数参数表不兼容，未修改。");
        return nil;
    }
    long long offset = integersStart + (long long)parameterIndex * 8;
    uint64_t currentRaw = 0;
    if (!IGReadUInt(table, offset, 8, &currentRaw, error)) return nil;
    long long current = (long long)currentRaw;
    if (current < 0 || current > 2) {
        IGSetError(error, @"Instagram 底栏样式值未知，未修改。");
        return nil;
    }
    _data = table;
    _valueOffset = (NSUInteger)offset;
    _value = current;
    return self;
}

- (NSData *)settingValue:(long long)value error:(NSError **)error {
    if (value < 0 || value > 2) {
        IGSetError(error, @"Instagram 底栏样式值无效。");
        return nil;
    }
    NSMutableData *result = [self.data mutableCopy];
    uint8_t *bytes = result.mutableBytes;
    uint64_t bits = (uint64_t)value;
    for (NSUInteger index = 0; index < 8; index++) {
        bytes[self.valueOffset + index] = (uint8_t)(bits & 0xff);
        bits >>= 8;
    }
    return result;
}

@end

#pragma mark - 本地覆盖

@interface ZBInstagramOverrides : NSObject
@property (nonatomic, strong, nullable) NSData *data;
@property (nonatomic, strong) NSDictionary *object;
@property (nonatomic, copy, nullable) NSString *groupKey;
@property (nonatomic, copy) NSArray<NSString *> *lines;
@property (nonatomic, strong) NSArray<NSNumber *> *positions;
@property (nonatomic, strong, nullable) NSNumber *value;
- (nullable instancetype)initWithData:(nullable NSData *)data error:(NSError **)error;
- (nullable NSData *)settingValue:(long long)value error:(NSError **)error;
- (nullable NSData *)restoring:(ZBInstagramOverrides *)original error:(NSError **)error;
@end

@implementation ZBInstagramOverrides

static NSNumber *IGParameterOfLine(NSString *line) {
    if (![line isKindOfClass:NSString.class]) return nil;
    NSRange r = [line rangeOfString:@": "];
    NSString *head = r.location == NSNotFound ? line : [line substringToIndex:r.location];
    if (!head.length) return nil;
    for (NSUInteger i = 0; i < head.length; i++) {
        unichar c = [head characterAtIndex:i];
        if (i == 0 && c == '-') continue;
        if (c < '0' || c > '9') return nil;
    }
    return @(head.longLongValue);
}

- (instancetype)initWithData:(NSData *)data error:(NSError **)error {
    if (!(self = [super init])) return nil;
    NSDictionary *object = @{};
    if (data) {
        if (!data.length || data.length > 16 * 1024 * 1024) {
            IGSetError(error, @"Instagram 本地覆盖文件结构不兼容，未修改。");
            return nil;
        }
        id decoded = [NSJSONSerialization JSONObjectWithData:data options:0 error:error];
        if (![decoded isKindOfClass:NSDictionary.class]) {
            IGSetError(error, @"Instagram 本地覆盖文件结构不兼容，未修改。");
            return nil;
        }
        object = decoded;
    }
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (id key in object) {
        if (![key isKindOfClass:NSString.class]) continue;
        NSString *ks = key;
        if ([ks isEqualToString:@"98398"] || [ks hasPrefix:@"98398:"]) [keys addObject:ks];
    }
    if (keys.count > 1) {
        IGSetError(error, @"Instagram 本地覆盖包含重复的底栏实验组，未修改。");
        return nil;
    }
    NSString *key = keys.firstObject;
    NSArray<NSString *> *lines = @[];
    if (key) {
        id entries = object[key];
        if (![entries isKindOfClass:NSArray.class]) {
            IGSetError(error, @"Instagram 底栏覆盖参数列表不兼容。");
            return nil;
        }
        for (id line in (NSArray *)entries) {
            if (![line isKindOfClass:NSString.class]) {
                IGSetError(error, @"Instagram 底栏覆盖参数列表不兼容。");
                return nil;
            }
        }
        lines = entries;
    }
    NSMutableArray<NSNumber *> *positions = [NSMutableArray array];
    for (NSUInteger i = 0; i < lines.count; i++) {
        if ([IGParameterOfLine(lines[i]) isEqual:@1]) [positions addObject:@(i)];
    }
    if (positions.count > 1) {
        IGSetError(error, @"Instagram 本地覆盖包含重复的底栏参数，未修改。");
        return nil;
    }
    NSNumber *value = nil;
    if (positions.count == 1) {
        NSArray<NSString *> *parts = [lines[positions[0].unsignedIntegerValue] componentsSeparatedByString:@": "];
        if (parts.count != 3) {
            IGSetError(error, @"Instagram 本地底栏覆盖值未知，未修改。");
            return nil;
        }
        NSString *numberText = parts[2];
        NSNumber *number = IGParameterOfLine([numberText stringByAppendingString:@": "]);
        if (!number || number.longLongValue < 0 || number.longLongValue > 2) {
            IGSetError(error, @"Instagram 本地底栏覆盖值未知，未修改。");
            return nil;
        }
        value = number;
    }
    _data = data;
    _object = object;
    _groupKey = key;
    _lines = lines;
    _positions = positions;
    _value = value;
    return self;
}

- (NSData *)settingValue:(long long)value error:(NSError **)error {
    if (value < 0 || value > 2) {
        IGSetError(error, @"Instagram 底栏样式值无效。");
        return nil;
    }
    if (self.value && self.value.longLongValue == value && self.data) return self.data;
    NSMutableDictionary *result = [self.object mutableCopy];
    NSMutableArray<NSString *> *entries = [self.lines mutableCopy];
    NSString *line = [NSString stringWithFormat:@"1: tab_bar_style: %lld", value];
    if (self.positions.count == 1) entries[self.positions[0].unsignedIntegerValue] = line;
    else [entries addObject:line];
    result[self.groupKey ?: kIGOverrideKey] = entries;
    return [NSJSONSerialization dataWithJSONObject:result
                                           options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                             error:error];
}

- (NSData *)restoring:(ZBInstagramOverrides *)original error:(NSError **)error {
    NSMutableDictionary *result = [self.object mutableCopy];
    NSMutableIndexSet *removed = [NSMutableIndexSet indexSet];
    for (NSNumber *position in self.positions) [removed addIndex:position.unsignedIntegerValue];
    NSMutableArray<NSString *> *entries = [NSMutableArray array];
    for (NSUInteger i = 0; i < self.lines.count; i++) {
        if (![removed containsIndex:i]) [entries addObject:self.lines[i]];
    }
    for (NSNumber *position in original.positions) {
        NSUInteger index = position.unsignedIntegerValue;
        NSUInteger insertAt = MIN(index, entries.count);
        [entries insertObject:original.lines[index] atIndex:insertAt];
    }
    NSString *key = self.groupKey ?: original.groupKey ?: kIGOverrideKey;
    if (entries.count == 0 && original.groupKey == nil) [result removeObjectForKey:key];
    else if (entries.count > 0 || original.groupKey != nil) result[key] = entries;
    if ([result isEqualToDictionary:original.object]) return original.data;
    if (result.count == 0 && original.data == nil) return nil;
    if ([result isEqualToDictionary:self.object]) return self.data;
    return [NSJSONSerialization dataWithJSONObject:result
                                           options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                             error:error];
}

@end

#pragma mark - Store

@implementation ZBInstagramStore

#pragma mark 路径与身份

+ (nullable NSString *)normalizedRoot:(NSString *)path error:(NSError **)error {
    if (![path isKindOfClass:NSString.class] || !path.length) {
        IGSetError(error, @"Instagram 共享目录路径无效。");
        return nil;
    }
    if ([path rangeOfString:@"\0"].location != NSNotFound ||
        [[path componentsSeparatedByString:@"/"] containsObject:@".."] ||
        [[path componentsSeparatedByString:@"/"] containsObject:@"."]) {
        IGSetError(error, @"Instagram 共享目录路径无效。");
        return nil;
    }
    NSString *root = [path stringByStandardizingPath];
    if ([root hasPrefix:@"/var/"]) root = [@"/private" stringByAppendingString:root];
    NSString *prefix = @"/private/var/mobile/Containers/Shared/AppGroup/";
    if (![root hasPrefix:prefix] ||
        ![NSUUID.alloc initWithUUIDString:[root substringFromIndex:prefix.length]]) {
        IGSetError(error, @"请填写 Instagram 的共享 AppGroup 容器根目录。");
        return nil;
    }
    return root;
}

+ (nullable NSString *)safePathUnderRoot:(NSString *)root relative:(NSString *)relative
                                directory:(BOOL)directory allowMissing:(BOOL)allowMissing
                                    error:(NSError **)error {
    NSArray<NSString *> *parts = [relative componentsSeparatedByString:@"/"];
    if ([parts containsObject:@".."] || [parts containsObject:@"."] || [parts containsObject:@""]) {
        IGSetError(error, @"Instagram 文件路径无效。");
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
            IGSetError(error, [NSString stringWithFormat:@"无法读取 Instagram 路径 %@（系统错误 %d）。", part, errno]);
            return nil;
        }
        mode_t expected = (index == lastIndex && !directory) ? S_IFREG : S_IFDIR;
        if ((info.st_mode & S_IFMT) != expected) {
            IGSetError(error, @"Instagram 路径包含符号链接或文件类型异常。");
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
        IGSetError(error, [NSString stringWithFormat:@"无法打开 Instagram 文件 %@（系统错误 %d），请检查连接设置。", path.lastPathComponent, errno]);
        return nil;
    }
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) {
        IGSetError(error, [NSString stringWithFormat:@"无法打开 Instagram 文件 %@（系统错误 %d），请检查连接设置。", path.lastPathComponent, errno]);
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
        IGSetError(error, @"Instagram 配置为空或过大。");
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
            if (![identity isEqualToString:kIGGroup]) {
                return IGSetError(error, @"共享目录标识属于其他应用，未进行修改。");
            }
            [log appendString:@"通过目录属性确认 Instagram 共享容器。\n"];
            return YES;
        }
    }
    NSError *metaError = nil;
    NSData *metadata = [self readRoot:root relative:@".com.apple.mobile_container_manager.metadata.plist"
                              maxSize:256 * 1024 optional:YES error:&metaError];
    if (metaError) {
        [log appendFormat:@"系统元数据不可读，尝试 IG 配置校验。%@\n", metaError.localizedDescription];
        return [self validateConfigurationIdentity:root log:log error:error];
    }
    if (metadata) {
        id plist = [NSPropertyListSerialization propertyListWithData:metadata options:0 format:NULL error:nil];
        if (![plist isKindOfClass:NSDictionary.class] ||
            ![((NSDictionary *)plist)[@"MCMMetadataIdentifier"] isEqual:kIGGroup]) {
            return IGSetError(error, @"共享目录元数据与 Instagram 不匹配，未进行修改。");
        }
        [log appendString:@"通过系统元数据确认 Instagram 共享容器。\n"];
        return YES;
    }
    return [self validateConfigurationIdentity:root log:log error:error];
}

+ (nullable NSArray<NSString *> *)accountIDsRoot:(NSString *)root error:(NSError **)error {
    NSString *base = [self safePathUnderRoot:root relative:kIGRelative directory:YES allowMissing:NO error:error];
    if (!base) return nil;
    NSError *listError = nil;
    NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:base error:&listError];
    if (!names) {
        if (error) *error = IGError([@"无法读取 Instagram 账号目录：" stringByAppendingString:listError.localizedDescription ?: @"未知错误"]);
        return nil;
    }
    NSMutableArray<NSString *> *ids = [NSMutableArray array];
    for (NSString *name in names) {
        if (![name hasSuffix:@".data"]) continue;
        NSString *account = [name substringToIndex:name.length - 5];
        if (IGNumeric(account)) [ids addObject:account];
    }
    [ids sortUsingSelector:@selector(compare:)];
    return ids;
}

+ (nullable NSDictionary *)loadTableRoot:(NSString *)root account:(NSString *)account error:(NSError **)error {
    if (!IGNumeric(account)) {
        IGSetError(error, @"Instagram 账号标识无效。");
        return nil;
    }
    NSString *path = [NSString stringWithFormat:@"%@/%@.data/", kIGRelative, account];
    NSData *indexData = [self readRoot:root relative:[path stringByAppendingString:@"latest.idx"]
                               maxSize:16 * 1024 * 1024 optional:NO error:error];
    if (!indexData) return nil;
    NSString *revision = [[NSString alloc] initWithData:indexData encoding:NSUTF8StringEncoding];
    if (!revision || !IGNumeric(revision)) {
        IGSetError(error, @"Instagram 当前配置表序号无效。");
        return nil;
    }
    NSData *map = [self readRoot:root relative:[path stringByAppendingString:@"params_map.txt"]
                         maxSize:16 * 1024 * 1024 optional:NO error:error];
    if (!map) return nil;
    NSString *name = [revision stringByAppendingString:@".mctable"];
    NSData *table = [self readRoot:root relative:[path stringByAppendingString:name]
                           maxSize:16 * 1024 * 1024 optional:NO error:error];
    if (!table) return nil;
    ZBInstagramConfiguration *config = [[ZBInstagramConfiguration alloc] initWithTable:table map:map error:error];
    if (!config) return nil;
    return @{@"name": name, @"index": indexData, @"map": map, @"configuration": config};
}

+ (nullable NSDictionary *)loadStateRoot:(NSString *)root account:(NSString *)account error:(NSError **)error {
    NSDictionary *table = [self loadTableRoot:root account:account error:error];
    if (!table) return nil;
    NSString *overridePath = [NSString stringWithFormat:@"%@/%@.data/mc_overrides.json", kIGRelative, account];
    NSError *readError = nil;
    NSData *data = [self readRoot:root relative:overridePath maxSize:16 * 1024 * 1024 optional:YES error:&readError];
    if (readError) {
        if (error) *error = readError;
        return nil;
    }
    ZBInstagramOverrides *overrides = [[ZBInstagramOverrides alloc] initWithData:data error:error];
    if (!overrides) return nil;
    NSMutableDictionary *state = [table mutableCopy];
    state[@"overrides"] = overrides;
    return state;
}

+ (BOOL)validateConfigurationIdentity:(NSString *)root log:(NSMutableString *)log error:(NSError **)error {
    NSError *listError = nil;
    NSArray<NSString *> *accounts = [self accountIDsRoot:root error:&listError];
    NSMutableArray<NSString *> *failures = [NSMutableArray array];
    if (!accounts) {
        if (listError) [failures addObject:listError.localizedDescription];
        accounts = @[];
    }
    for (NSString *account in accounts) {
        NSError *tableError = nil;
        if ([self loadTableRoot:root account:account error:&tableError]) {
            [log appendString:@"通过 IG 专有映射、实验组及当前主表交叉确认共享容器。\n"];
            return YES;
        }
        if (tableError) {
            [log appendFormat:@"账号 %@ 校验失败：%@\n", account, tableError.localizedDescription];
            [failures addObject:tableError.localizedDescription];
        }
    }
    NSString *reason = failures.firstObject ?: @"没有已登录账号的数字 .data 配置目录。";
    if (error) *error = IGError([@"已找到 mobileconfig，但无法通过 Instagram 配置校验。\n" stringByAppendingString:reason]);
    return NO;
}

#pragma mark 发现与授权

+ (void)recordDiscovery:(NSString *)text log:(NSMutableString *)log {
    [log appendString:text];
    ZBDebugLog(@"Instagram 目录发现：%@", text);
}

+ (nullable NSString *)discoverWithLog:(NSMutableString *)log error:(NSError **)error {
    int64_t token = [ZBBackend.shared grantAccess:kIGAppGroupParent];
    if (token < 0) {
        IGSetError(error, @"无法访问 Instagram 共享目录，请检查连接与签名设置。");
        return nil;
    }
    NSError *listError = nil;
    NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:kIGAppGroupParent error:&listError];
    if (!names) {
        if (error) *error = IGError([@"无法列出 AppGroup 共享容器，请检查访问方式。\n" stringByAppendingString:listError.localizedDescription ?: @""]);
        return nil;
    }
    NSArray<NSString *> *sorted = [names sortedArrayUsingSelector:@selector(compare:)];
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    NSMutableArray<NSString *> *errors = [NSMutableArray array];
    NSUInteger skipped = 0;
    for (NSString *name in sorted) {
        if (![NSUUID.alloc initWithUUIDString:name]) continue;
        NSString *root = [kIGAppGroupParent stringByAppendingPathComponent:name];
        struct stat info;
        if (lstat([root stringByAppendingPathComponent:kIGRelative].fileSystemRepresentation, &info) != 0 && errno == ENOENT) {
            skipped++;
            continue;
        }
        NSError *candidateError = nil;
        BOOL ok = [self safePathUnderRoot:root relative:kIGRelative directory:YES allowMissing:NO error:&candidateError] != nil;
        if (ok) ok = [self validateIdentity:root log:log error:&candidateError];
        if (ok) [candidates addObject:root];
        else [errors addObject:[NSString stringWithFormat:@"容器 %@…，%@", [name substringToIndex:MIN((NSUInteger)8, name.length)],
                                candidateError.localizedDescription ?: @"校验失败"]];
    }
    NSString *detail = [NSString stringWithFormat:@"扫描 %lu 项，无配置目录 %lu 项，命中 %lu 项。\n%@",
                        (unsigned long)names.count, (unsigned long)skipped, (unsigned long)candidates.count,
                        errors.count ? [[errors subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)8, errors.count))] componentsJoinedByString:@"\n"] : @""];
    [self recordDiscovery:detail log:log];
    if (candidates.count == 1) return candidates[0];
    if (error) {
        if (candidates.count > 1) {
            *error = IGError(@"发现多个通过校验的 Instagram 共享目录，请在连接设置中指定当前目录。");
        } else {
            NSString *body = errors.count
                ? [[errors subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)5, errors.count))] componentsJoinedByString:@"\n"]
                : @"共享容器中没有找到 Documents/mobileconfig。";
            *error = IGError([@"未能确认 Instagram 共享目录。\n" stringByAppendingString:body]);
        }
    }
    return nil;
}

+ (nullable id)accessContainer:(NSString *)container log:(NSMutableString *)log error:(NSError **)error
                         block:(id _Nullable (^)(NSString *root, NSError **error))block {
    NSString *root = [self normalizedRoot:container error:error];
    if (!root) return nil;
    int64_t token = [ZBBackend.shared grantAccess:root.stringByDeletingLastPathComponent];
    if (token < 0) {
        IGSetError(error, @"无法访问 Instagram 共享目录，请检查连接与签名设置。");
        return nil;
    }
    if (![self validateIdentity:root log:log error:error]) return nil;
    return block(root, error);
}

#pragma mark 修复与备份

+ (NSString *)baselineURLForRoot:(NSString *)root account:(NSString *)account {
    return [[[ZBBackupDir(@"Instagram") stringByAppendingPathComponent:@"OriginalOverrides"]
             stringByAppendingPathComponent:root.lastPathComponent]
            stringByAppendingPathComponent:[account stringByAppendingString:@".plist"]];
}

+ (nullable ZBInstagramOverrides *)baselineForRoot:(NSString *)root account:(NSString *)account error:(NSError **)error {
    NSData *raw = [NSData dataWithContentsOfFile:[self baselineURLForRoot:root account:account]];
    id parsed = raw ? [NSPropertyListSerialization propertyListWithData:raw options:0 format:NULL error:error] : nil;
    if (![parsed isKindOfClass:NSDictionary.class]) {
        IGSetError(error, @"这个账号没有可用的本地覆盖备份。");
        return nil;
    }
    NSDictionary *value = parsed;
    if (![value[@"format"] isKindOfClass:NSNumber.class] || [value[@"format"] intValue] != 2 ||
        ![value[@"account"] isEqual:account] || ![value[@"existed"] isKindOfClass:NSNumber.class]) {
        IGSetError(error, @"这个账号没有可用的本地覆盖备份。");
        return nil;
    }
    BOOL existed = [value[@"existed"] boolValue];
    id dataValue = value[@"data"];
    NSData *data = [dataValue isKindOfClass:NSData.class] ? dataValue : nil;
    if (dataValue && ![dataValue isKindOfClass:NSData.class]) {
        IGSetError(error, @"Instagram 本地覆盖备份不完整。");
        return nil;
    }
    if (existed != (data != nil)) {
        IGSetError(error, @"Instagram 本地覆盖备份不完整。");
        return nil;
    }
    return [[ZBInstagramOverrides alloc] initWithData:data error:error];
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
    if (ZBFileExists(target)) return [[NSFileManager defaultManager] removeItemAtPath:target error:error];
    return YES;
}

#pragma mark 操作

+ (nullable NSString *)changeContainer:(NSString *)container account:(nullable NSString *)requestedAccount
                                restore:(BOOL)restore enabled:(BOOL)enabled style:(long long)style
                                    log:(NSMutableString *)log error:(NSError **)error {
    if (requestedAccount.length && !IGNumeric(requestedAccount)) {
        IGSetError(error, @"Instagram 账号标识无效。");
        return nil;
    }
    __block NSString *resultMessage = nil;
    NSError *opError = nil;
    id ok = [self accessContainer:container log:log error:&opError block:^id _Nullable(NSString *root, NSError **err) {
        NSString *account = requestedAccount ?: @"";
        if (!account.length) {
            NSArray<NSString *> *ids = [self accountIDsRoot:root error:err];
            if (!ids) return nil;
            for (NSString *candidate in ids) {
                NSError *candidateError = nil;
                if ([self loadStateRoot:root account:candidate error:&candidateError]) { account = candidate; break; }
            }
            if (!account.length) {
                if (err) *err = IGError(@"未找到可操作的 Instagram 账号配置，请先在 Instagram 登录并打开首页一次。");
                return nil;
            }
        }
        [log appendFormat:@"账号：%@\n", account];
        NSDictionary *state = [self loadStateRoot:root account:account error:err];
        if (!state) return nil;
        ZBInstagramOverrides *overrides = state[@"overrides"];
        NSString *baselinePath = [self baselineURLForRoot:root account:account];
        BOOL hasBaseline = ZBFileExists(baselinePath);
        ZBInstagramOverrides *baseline = nil;
        if (hasBaseline) {
            baseline = [self baselineForRoot:root account:account error:err];
            if (!baseline) return nil;
        }
        NSData *replacement = nil;
        if (restore) {
            if (!baseline) {
                if (err) *err = IGError(@"这个账号没有可用的本地覆盖备份。");
                return nil;
            }
            replacement = [overrides restoring:baseline error:err];
            if (err && *err) return nil;
        } else {
            long long targetStyle = enabled ? style : 0;
            if (enabled && targetStyle != 1 && targetStyle != 2) targetStyle = 2;
            replacement = [overrides settingValue:targetStyle error:err];
            if (!replacement && err && *err) return nil;
        }
        if (IGSameData(replacement, overrides.data)) {
            resultMessage = @"本地覆盖已是目标状态，无需重复写入。";
            return @YES;
        }
        NSString *history = [[ZBBackupDir(@"Instagram") stringByAppendingPathComponent:@"History"]
                             stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        if (![[NSFileManager defaultManager] createDirectoryAtPath:history withIntermediateDirectories:YES
                                       attributes:nil error:err]) return nil;
        if (overrides.data) {
            if (![overrides.data writeToURL:[NSURL fileURLWithPath:[history stringByAppendingPathComponent:@"mc_overrides.json"]]
                                    options:NSDataWritingAtomic error:err]) return nil;
        }
        NSDictionary *operationRecord = @{
            @"account": account, @"container": root, @"table": state[@"name"] ?: @"",
            @"overrideExisted": @(overrides.data != nil)
        };
        if (![self savePlist:operationRecord
                       toURL:[NSURL fileURLWithPath:[history stringByAppendingPathComponent:@"operation.plist"]]
                       error:err]) return nil;
        // 写前核对账号配置表、映射与本地覆盖均未变化。
        NSDictionary *current = [self loadStateRoot:root account:account error:err];
        if (!current) return nil;
        ZBInstagramOverrides *currentOverrides = current[@"overrides"];
        ZBInstagramConfiguration *currentConfig = current[@"configuration"];
        ZBInstagramConfiguration *stateConfig = state[@"configuration"];
        BOOL unchanged = [current[@"name"] isEqual:state[@"name"]] &&
            IGSameData(current[@"index"], state[@"index"]) &&
            IGSameData(current[@"map"], state[@"map"]) &&
            IGSameData(currentConfig.data, stateConfig.data) &&
            IGSameData(currentOverrides.data, overrides.data);
        if (!unchanged) {
            if (err) *err = IGError(@"Instagram 配置刚刚发生变化，请完全退出 Instagram 后刷新重试。");
            return nil;
        }
        if (!hasBaseline) {
            NSMutableDictionary *record = [NSMutableDictionary dictionaryWithDictionary:@{
                @"format": @2, @"account": account, @"existed": @(overrides.data != nil)
            }];
            if (overrides.data) record[@"data"] = overrides.data;
            if (![self savePlist:record toURL:[NSURL fileURLWithPath:baselinePath] error:err]) return nil;
        }
        NSString *relative = [NSString stringWithFormat:@"%@/%@.data/mc_overrides.json", kIGRelative, account];
        NSString *target = [self safePathUnderRoot:root relative:relative directory:NO allowMissing:YES error:err];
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
        NSError *verifyError = nil;
        NSDictionary *verified = [self loadStateRoot:root account:account error:&verifyError];
        ZBInstagramOverrides *verifiedOverrides = verified[@"overrides"];
        ZBInstagramConfiguration *verifiedConfig = verified[@"configuration"];
        BOOL verifiedOK = verified && [verified[@"name"] isEqual:state[@"name"]] &&
            IGSameData(verified[@"index"], state[@"index"]) &&
            IGSameData(verified[@"map"], state[@"map"]) &&
            IGSameData(verifiedConfig.data, stateConfig.data) &&
            IGSameData(verifiedOverrides.data, replacement);
        if (!verifiedOK) {
            NSString *cause = verifyError.localizedDescription ?: @"Instagram 写后回读不一致。";
            BOOL rollbackOK = YES;
            NSError *rbError = nil;
            if (![self writeOverride:overrides.data target:target attributes:attributes error:&rbError]) rollbackOK = NO;
            else {
                NSData *after = [self readRoot:root relative:relative maxSize:16 * 1024 * 1024 optional:YES error:nil];
                if (!IGSameData(after, overrides.data)) rollbackOK = NO;
            }
            if (err) {
                *err = rollbackOK
                    ? IGError([@"Instagram 操作未完成，已保留备份。" stringByAppendingString:cause])
                    : IGError([NSString stringWithFormat:@"Instagram 写入失败且回滚未完成，原文件位于 %@。%@", history, cause]);
            }
            return nil;
        }
        if (restore) resultMessage = @"已恢复这个账号修改前的本地覆盖，请重新打开 Instagram。";
        else if (enabled) {
            resultMessage = style == 2 ? @"已开启系统原生 · 样式 2，请重新打开 Instagram。"
                                       : @"已开启 Instagram · 样式 1，请重新打开 Instagram。";
        } else resultMessage = @"已关闭液态玻璃底栏，请重新打开 Instagram。";
        return @YES;
    }];
    if (!ok) {
        if (error) *error = opError ?: IGError(@"Instagram 操作失败");
        return nil;
    }
    [log appendFormat:@"%@\n", resultMessage];
    return resultMessage;
}

+ (ZBResult *)inspectLog:(NSMutableString *)log account:(nullable NSString *)requestedAccount {
    [log appendString:@"正在检查 Instagram 账号配置（只读）…\n"];
    NSError *error = nil;
    NSString *container = [self discoverWithLog:log error:&error];
    if (!container) return ZBRes(NO, error.localizedDescription, log, nil);
    [log appendFormat:@"共享容器：%@\n", container];
    NSError *opError = nil;
    id state = [self accessContainer:container log:log error:&opError block:^id _Nullable(NSString *root, NSError **err) {
        NSArray<NSString *> *ids = [self accountIDsRoot:root error:err];
        if (!ids) return nil;
        if (!ids.count) {
            if (err) *err = IGError(@"未找到账号配置，请先在 Instagram 登录并打开首页一次。");
            return nil;
        }
        NSMutableArray<NSDictionary *> *accounts = [NSMutableArray array];
        NSString *selected = requestedAccount.length ? requestedAccount : @"";
        BOOL selectedReadable = NO;
        for (NSString *account in ids) {
            NSError *loadError = nil;
            NSDictionary *loaded = [self loadStateRoot:root account:account error:&loadError];
            if (!loaded) {
                NSString *message = loadError.localizedDescription ?: @"账号配置解析失败";
                [accounts addObject:@{
                    @"id": account, @"readable": @NO, @"error": message, @"enabled": @NO,
                    @"value": @0, @"tableValue": @0, @"overridePresent": @NO, @"overrideValue": @(-1),
                    @"table": @"", @"canRestore": @NO, @"stateText": @"暂不可读取"
                }];
                continue;
            }
            ZBInstagramConfiguration *config = loaded[@"configuration"];
            ZBInstagramOverrides *overrides = loaded[@"overrides"];
            long long effective = overrides.value ? overrides.value.longLongValue : config.value;
            BOOL enabled = (effective == 1 || effective == 2);
            BOOL canRestore = ZBFileExists([self baselineURLForRoot:root account:account]) &&
                              [self baselineForRoot:root account:account error:nil] != nil;
            NSNumber *overrideValue = overrides.value ?: @(-1);
            [accounts addObject:@{
                @"id": account, @"readable": @YES, @"error": @"",
                @"enabled": @(enabled), @"value": @(effective),
                @"tableValue": @(config.value), @"overridePresent": @(overrides.value != nil),
                @"overrideValue": overrideValue, @"table": loaded[@"name"] ?: @"",
                @"canRestore": @(canRestore), @"stateText": IGStateText(@(effective))
            }];
            if ([account isEqual:selected] || (!selected.length && !selectedReadable)) {
                if (!selected.length) selected = account;
                if ([account isEqual:selected]) selectedReadable = YES;
            }
        }
        if (!selected.length || ![ids containsObject:selected]) {
            selected = @"";
            NSDictionary *first = accounts.firstObject;
            for (NSDictionary *item in accounts) {
                if ([item[@"readable"] boolValue]) { first = item; break; }
            }
            selected = first[@"id"] ?: @"";
        }
        NSDictionary *chosen = nil;
        for (NSDictionary *item in accounts) if ([item[@"id"] isEqual:selected]) { chosen = item; break; }
        BOOL enabled = chosen ? [chosen[@"enabled"] boolValue] : NO;
        BOOL canRestore = chosen ? [chosen[@"canRestore"] boolValue] : NO;
        NSUInteger readableCount = 0;
        for (NSDictionary *item in accounts) if ([item[@"readable"] boolValue]) readableCount++;
        [log appendFormat:@"账号配置 %lu 个，其中 %lu 个可操作；当前选择：%@\n",
         (unsigned long)accounts.count, (unsigned long)readableCount, selected.length ? selected : @"(无)"];
        return @{@"container": root, @"accounts": accounts, @"selectedAccount": selected,
                 @"enabled": @(enabled), @"canRestore": @(canRestore)};
    }];
    if (!state) return ZBRes(NO, opError.localizedDescription ?: @"Instagram 检查失败", log, nil);
    NSArray *accounts = state[@"accounts"] ?: @[];
    NSUInteger readable = 0;
    for (NSDictionary *item in accounts) if ([item[@"readable"] boolValue]) readable++;
    return ZBRes(YES, [NSString stringWithFormat:@"已识别 %lu 个账号配置，其中 %lu 个可操作",
                       (unsigned long)accounts.count, (unsigned long)readable], log, @{
        @"enabled": state[@"enabled"] ?: @NO, @"container": state[@"container"] ?: container,
        @"accounts": accounts, @"selectedAccount": state[@"selectedAccount"] ?: @"",
        @"canRestore": state[@"canRestore"] ?: @NO
    });
}

+ (ZBResult *)setEnabled:(BOOL)enabled style:(long long)style account:(nullable NSString *)account
                      log:(NSMutableString *)log {
    [log appendString:enabled ? @"正在写入 Instagram 本地底栏覆盖…\n" : @"正在关闭 Instagram 液态玻璃…\n"];
    NSError *error = nil;
    NSString *container = [self discoverWithLog:log error:&error];
    if (!container) return ZBRes(NO, error.localizedDescription, log, @{@"enabled": @NO});
    [log appendFormat:@"共享容器：%@\n", container];
    NSString *message = [self changeContainer:container account:account restore:NO enabled:enabled
                                        style:style log:log error:&error];
    if (!message) return ZBRes(NO, error.localizedDescription, log, @{@"enabled": @NO});
    ZBResult *check = [self inspectLog:log account:account];
    if (check.ok) return ZBRes(YES, message, log, check.info);
    return ZBRes(YES, [message stringByAppendingFormat:@"\n配置已写入，但重新检测失败：%@", check.message],
                 log, @{@"enabled": @(enabled)});
}

+ (ZBResult *)restoreLog:(NSMutableString *)log account:(nullable NSString *)account {
    [log appendString:@"正在恢复 Instagram 账号的原始本地覆盖…\n"];
    NSError *error = nil;
    NSString *container = [self discoverWithLog:log error:&error];
    if (!container) return ZBRes(NO, error.localizedDescription, log, @{@"enabled": @NO});
    [log appendFormat:@"共享容器：%@\n", container];
    NSString *message = [self changeContainer:container account:account restore:YES enabled:NO
                                        style:0 log:log error:&error];
    if (!message) return ZBRes(NO, error.localizedDescription, log, @{@"enabled": @YES});
    ZBResult *check = [self inspectLog:log account:account];
    if (check.ok) return ZBRes(YES, message, log, check.info);
    return ZBRes(YES, [message stringByAppendingFormat:@"\n配置已恢复，但重新检测失败：%@", check.message],
                 log, @{@"enabled": @NO});
}

@end
