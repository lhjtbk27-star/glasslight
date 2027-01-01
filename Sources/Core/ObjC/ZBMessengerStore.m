//
//  ZBMessengerStore.m
//  直板也要玻璃 —— Messenger 底栏与液态玻璃灰度（com.facebook.Messenger）
//
//  写入模型在 GlassAssistant 2.1.0（build 36，ssdsl0126，GPL-3.0-or-later）的
//  Sources/MessengerGlassStore.swift / MessengerOverrides.swift 基础上扩展：
//    * 自动识别 group.com.facebook.Messenger 共享 AppGroup 容器；
//    * 合并 mobileconfig/mc_overrides.json（根目录与各账号 .data 目录）中
//      102680:mios_liquid_glass 组 176: floating_tab_bar_interactions，以及
//      adminMc 映射中命中的悬浮底栏组 125966:m4ios_floating_tab_bar 的参数；
//    * Messenger 592 的 mobileconfig 已是 v4 主表（<rev>.mctable flatbuffer +
//      params_map_v4_u*.txt 槽位映射），本地覆盖可能不被新客户端读取，因此同时按
//      v4 映射定位 bool 槽位，直接改写当前主表的 bit7，并冻结主表与 latest.idx
//      防止服务端同步覆盖；备份保存首次操作前的完整主表与槽位原字节；
//    * 开启时目标：125966 的 0 enabled=true、1 hide_tab_titles=true、
//      14 disable_rasterization=false、15 disable_visual_effect_view=false
//      （启用悬浮底栏的 UIVisualEffectView 与实时渲染，保持仅图标底栏）；
//    * 检查/操作时把映射副本、主表状态与运行时诊断导出到本应用
//      Documents/MessengerDiag 便于排查；
//    * 备份、每次操作历史、写前并发校验与写后回读回滚。
//



#import "ZBStores.h"
#import "ZBBackend.h"
#import <sys/stat.h>
#import <sys/xattr.h>
#import <unistd.h>
#import <errno.h>
#import <stdlib.h>
#import <limits.h>
#import <string.h>
#import <TargetConditionals.h>
#import <objc/message.h>
#import <dlfcn.h>

static NSString *const kMsgBundle = @"com.facebook.Messenger";
static NSString *const kMsgGroup = @"group.com.facebook.Messenger";
static NSString *const kMsgRelative = @"mobileconfig";
static NSString *const kMsgOverrideRelative = @"mobileconfig/mc_overrides.json";
static NSString *const kMsgAppGroupParent = @"/private/var/mobile/Containers/Shared/AppGroup";
static NSString *const kMsgOverrideKey = @"102680:mios_liquid_glass";
static NSString *const kMsgGroupName = @"mios_liquid_glass";
static const long long kMsgGroupID = 102680;
static NSString *const kMsgMappingAdmin = @"params_map_kMobileConfigAdminId.txt";
static NSString *const kMsgMappingPlain = @"params_map.txt";

static NSError *msgError(NSString *message) {
    return [NSError errorWithDomain:@"MessengerGlass" code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"Messenger 操作失败"}];
}
static BOOL msgSetError(NSError **error, NSString *message) {
    if (error) *error = msgError(message);
    return NO;
}
static BOOL msgSetErrorCode(NSError **error, NSInteger code, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"MessengerGlass" code:code userInfo:@{NSLocalizedDescriptionKey: message ?: @"Messenger 操作失败"}];
    return NO;
}
static BOOL msgSameData(NSData *a, NSData *b) {
    if (a == b) return YES;
    if (!a || !b) return NO;
    return [a isEqualToData:b];
}
static NSString *msgTrim(NSString *text) {
    return [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}
static NSArray<NSString *> *msgSplitMax(NSString *text, NSString *separator, NSUInteger maxSplits) {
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
static BOOL msgHexNumber(NSString *text, long long *result) {
    NSString *trimmed = msgTrim(text);
    if (!trimmed.length || trimmed.length > 16) return NO;
    const char *raw = trimmed.UTF8String;
    char *end = NULL;
    errno = 0;
    long long value = strtoll(raw, &end, 16);
    if (errno != 0 || !end || end == raw || *end != '\0') return NO;
    if (result) *result = value;
    return YES;
}
/// 判断参数名是否像布尔开关。
static BOOL msgIsBooleanLikeName(NSString *name) {
    if (![name isKindOfClass:NSString.class] || !name.length) return NO;
    NSString *lower = name.lowercaseString;
    return [lower hasPrefix:@"enable"] || [lower hasPrefix:@"use_"] || [lower hasPrefix:@"is_"] ||
           [lower hasSuffix:@"_enabled"] || [lower hasSuffix:@"enabled"];
}
static BOOL msgNameMentionsGlassTab(NSString *name) {
    if (![name isKindOfClass:NSString.class] || !name.length) return NO;
    NSString *lower = name.lowercaseString;
    if ([lower containsString:@"interaction"] || [lower containsString:@"disable"]) return NO;
    BOOL glassy = [lower containsString:@"glass"] || [lower containsString:@"liquid"];
    BOOL floating = [lower containsString:@"floating"];
    BOOL tabby = [lower containsString:@"tab_bar"] || [lower containsString:@"tabbar"];
    BOOL native = [lower containsString:@"native"];
    return (glassy && (tabby || floating || [lower containsString:@"bar"])) ||
           (floating && (glassy || native)) ||
           (tabby && (glassy || native || [lower containsString:@"infra"]));
}
/// 任意实验组中都可安全匹配的强信号：玻璃/原生 + 底栏/浮动栏。
static BOOL msgIsStrongGlassGateName(NSString *name) {
    if (![name isKindOfClass:NSString.class] || !name.length) return NO;
    if ([name isEqualToString:@"enable_liquid_glass_tab_bar"] ||
        [name isEqualToString:@"use_native_tab_bar"] ||
        [name isEqualToString:@"enable_native_tab_bar"] ||
        [name isEqualToString:@"enable_floating_tab_bar_infra"]) return YES;
    if (!msgIsBooleanLikeName(name)) return NO;
    return msgNameMentionsGlassTab(name);
}
/// mios_liquid_glass 组内的放宽匹配：名称带 glass/liquid/floating 的布尔项。
static BOOL msgIsBroadGlassGateName(NSString *name) {
    if (msgIsStrongGlassGateName(name)) return YES;
    if (!msgIsBooleanLikeName(name)) return NO;
    NSString *lower = name.lowercaseString;
    if ([lower containsString:@"interaction"] || [lower containsString:@"disable"]) return NO;
    return [lower containsString:@"glass"] || [lower containsString:@"liquid"] || [lower containsString:@"floating"];
}
static BOOL msgIsManagedName(NSString *name) {
    if (![name isKindOfClass:NSString.class] || !name.length) return NO;
    return [name isEqualToString:@"floating_tab_bar_interactions"] || msgIsBroadGlassGateName(name);
}
static BOOL msgGroupIsLiquidGlass(NSString *name) {
    if (![name isKindOfClass:NSString.class] || !name.length) return NO;
    NSString *lower = name.lowercaseString;
    return [lower containsString:@"liquid_glass"] || [lower containsString:@"liquidglass"];
}
static BOOL msgGroupIsFloatingTabBar(NSString *name) {
    if (![name isKindOfClass:NSString.class] || !name.length) return NO;
    if ([name.lowercaseString hasPrefix:@"fbios"]) return NO;
    return [name containsString:@"floating_tab_bar"];
}


#pragma mark - 主表（mctable）解析

static BOOL msgAllDigits(NSString *text) {
    if (![text isKindOfClass:NSString.class] || !text.length) return NO;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c < '0' || c > '9') return NO;
    }
    return YES;
}
static uint16_t msgLE16(const uint8_t *p) {
    return (uint16_t)((uint16_t)p[0] | ((uint16_t)p[1] << 8));
}
static uint32_t msgLE32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
/// 冻结/解冻目标文件（与 ZBSetFrozen 相同约定）：开启 UF_IMMUTABLE + 0444，关闭清除并回到 0644。
static void msgSetFileFrozen(NSString *path, BOOL frozen) {
    const char *p = path.fileSystemRepresentation;
    if (!p) return;
    if (frozen) {
        chmod(p, 0444);
        chflags(p, UF_IMMUTABLE);
    } else {
        chflags(p, 0);
        chmod(p, 0644);
    }
}

#pragma mark - 本地覆盖模型

@interface ZBMessengerGroup : NSObject
@property (nonatomic, strong) NSNumber *groupID;
@property (nonatomic, copy) NSString *groupName;
@property (nonatomic, copy, nullable) NSString *key;
@property (nonatomic, copy) NSArray<NSString *> *lines;
@property (nonatomic, strong) NSDictionary<NSNumber *, NSString *> *parameterNames;
@property (nonatomic, strong) NSDictionary<NSNumber *, NSNumber *> *positions;
@property (nonatomic, strong) NSDictionary<NSNumber *, NSNumber *> *values;
/// 开启时每个参数的目标值（缺省为 true）；用于 disable_visual_effect_view 这类需要写 false 的开关。
@property (nonatomic, strong) NSDictionary<NSNumber *, NSNumber *> *targets;
- (NSString *)defaultKey;
@end

@implementation ZBMessengerGroup
- (NSString *)defaultKey {
    if (self.groupName.length) {
        return [NSString stringWithFormat:@"%@:%@", self.groupID, self.groupName];
    }
    return [self.groupID stringValue];
}
@end

@interface ZBMessengerOverrides : NSObject
@property (nonatomic, strong, nullable) NSData *data;
@property (nonatomic, strong) NSDictionary *object;
@property (nonatomic, strong) NSArray<ZBMessengerGroup *> *groups;
@property (nonatomic) BOOL enabled;
@property (nonatomic) NSInteger managedValueCount;
@property (nonatomic, copy) NSString *status;
- (nullable instancetype)initWithData:(nullable NSData *)data error:(NSError **)error;
- (nullable instancetype)initWithData:(nullable NSData *)data
                           parameters:(nullable NSDictionary<NSNumber *, NSString *> *)parameters
                                error:(NSError **)error;
/// groups: 数组，每项为 @{@"id": NSNumber(十进制组号), @"name": NSString(映射组名),
///                         @"params": @{NSNumber(参数号): NSString(参数名)}}
- (nullable instancetype)initWithData:(nullable NSData *)data
                               groups:(nullable NSArray<NSDictionary *> *)groups
                                error:(NSError **)error;
- (nullable NSData *)setting:(BOOL)enabled error:(NSError **)error;
- (nullable NSData *)restoring:(ZBMessengerOverrides *)original error:(NSError **)error;
@end

@implementation ZBMessengerOverrides

static NSDictionary<NSNumber *, NSString *> *msgParameterNames(void) {
    return @{ @176: @"floating_tab_bar_interactions" };
}

static NSNumber *msgParameterOfLine(NSString *line) {
    if (![line isKindOfClass:NSString.class]) return nil;
    NSRange r = [line rangeOfString:@":"];
    NSString *head = msgTrim(r.location == NSNotFound ? line : [line substringToIndex:r.location]);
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

- (nullable instancetype)initWithData:(nullable NSData *)data error:(NSError **)error {
    return [self initWithData:data parameters:msgParameterNames() error:error];
}

- (nullable instancetype)initWithData:(nullable NSData *)data
                           parameters:(nullable NSDictionary<NSNumber *, NSString *> *)parameters
                                error:(NSError **)error {
    NSDictionary<NSNumber *, NSString *> *params = parameters.count ? parameters : msgParameterNames();
    return [self initWithData:data groups:@[@{@"id": @(kMsgGroupID), @"name": kMsgGroupName, @"params": params}]
                        error:error];
}

- (nullable instancetype)initWithData:(nullable NSData *)data
                               groups:(nullable NSArray<NSDictionary *> *)groups
                                error:(NSError **)error {
    if (!(self = [super init])) return nil;
    NSDictionary *decoded = @{};
    if (data) {
        if (!data.length || data.length > 16 * 1024 * 1024) {
            msgSetError(error, @"Messenger 本地覆盖文件结构不兼容，未修改。");
            return nil;
        }
        id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:error];
        if (![value isKindOfClass:NSDictionary.class]) {
            msgSetError(error, @"Messenger 本地覆盖文件结构不兼容，未修改。");
            return nil;
        }
        decoded = value;
    }
    NSArray<NSDictionary *> *specs = groups.count ? groups :
        @[@{@"id": @(kMsgGroupID), @"name": kMsgGroupName, @"params": msgParameterNames()}];
    NSMutableArray<ZBMessengerGroup *> *parsedGroups = [NSMutableArray array];
    for (NSDictionary *spec in specs) {
        if (![spec isKindOfClass:NSDictionary.class]) continue;
        NSNumber *gid = spec[@"id"];
        if (![gid isKindOfClass:NSNumber.class]) continue;
        NSString *gname = [spec[@"name"] isKindOfClass:NSString.class] ? spec[@"name"] : @"";
        NSDictionary *paramMap = [spec[@"params"] isKindOfClass:NSDictionary.class] ? spec[@"params"] : nil;
        if (!paramMap.count) continue;
        NSDictionary *targetSpecs = [spec[@"targets"] isKindOfClass:NSDictionary.class] ? spec[@"targets"] : nil;
        NSString *gidText = [gid stringValue];
        NSMutableArray<NSString *> *keys = [NSMutableArray array];
        for (id key in decoded) {
            if (![key isKindOfClass:NSString.class]) continue;
            NSString *ks = key;
            if ([ks isEqualToString:gidText] || [ks hasPrefix:[gidText stringByAppendingString:@":"]]) {
                [keys addObject:ks];
            }
        }
        if (keys.count > 1) {
            msgSetError(error, [NSString stringWithFormat:@"Messenger 本地覆盖包含重复实验组 %@，未修改。", gidText]);
            return nil;
        }
        NSString *key = keys.firstObject;
        NSArray<NSString *> *entries = @[];
        if (key) {
            id list = decoded[key];
            if (![list isKindOfClass:NSArray.class]) {
                msgSetError(error, @"Messenger 底栏覆盖参数列表不兼容。");
                return nil;
            }
            for (id line in (NSArray *)list) {
                if (![line isKindOfClass:NSString.class]) {
                    msgSetError(error, @"Messenger 底栏覆盖参数列表不兼容。");
                    return nil;
                }
            }
            entries = list;
        }
        NSMutableDictionary<NSNumber *, NSNumber *> *positions = [NSMutableDictionary dictionary];
        NSMutableDictionary<NSNumber *, NSNumber *> *values = [NSMutableDictionary dictionary];
        NSMutableDictionary<NSNumber *, NSString *> *names = [paramMap mutableCopy];
        for (NSUInteger index = 0; index < entries.count; index++) {
            NSString *line = entries[index];
            NSNumber *pid = msgParameterOfLine(line);
            if (!pid) continue;
            NSArray<NSString *> *parts = msgSplitMax(line, @":", 2);
            if (parts.count != 3) {
                if (!names[pid]) continue;
                msgSetError(error, [NSString stringWithFormat:@"Messenger 底栏参数 %@ 的覆盖值未知，未修改。", pid]);
                return nil;
            }
            NSString *name = msgTrim(parts[1]);
            NSString *last = msgTrim(parts[2]);
            if (!names[pid] && msgIsManagedName(name)) names[pid] = name;
            if (!names[pid]) continue;
            if (positions[pid]) {
                msgSetError(error, [NSString stringWithFormat:@"Messenger 本地覆盖包含重复参数 %@，未修改。", pid]);
                return nil;
            }
            if (![name isEqualToString:names[pid]] ||
                !([last isEqualToString:@"true"] || [last isEqualToString:@"false"] ||
                  [last isEqualToString:@"0"] || [last isEqualToString:@"1"])) {
                msgSetError(error, [NSString stringWithFormat:@"Messenger 底栏参数 %@ 的覆盖值未知，未修改。", pid]);
                return nil;
            }
            positions[pid] = @(index);
            values[pid] = @([last isEqualToString:@"true"] || [last isEqualToString:@"1"]);
        }
        NSMutableDictionary<NSNumber *, NSNumber *> *targets = [NSMutableDictionary dictionary];
        for (NSNumber *pid in names) {
            id raw = targetSpecs[pid];
            targets[pid] = @([raw isKindOfClass:NSNumber.class] ? [raw boolValue] : YES);
        }
        ZBMessengerGroup *group = [ZBMessengerGroup new];
        group.groupID = gid;
        group.groupName = gname;
        group.key = key;
        group.lines = entries;
        group.parameterNames = [names copy];
        group.positions = positions;
        group.values = values;
        group.targets = [targets copy];
        [parsedGroups addObject:group];
    }
    if (!parsedGroups.count) {
        msgSetError(error, @"Messenger 本地覆盖没有可管理的参数。");
        return nil;
    }
    _data = data;
    _object = decoded;
    _groups = [parsedGroups copy];
    NSInteger totalParams = 0, totalValues = 0;
    BOOL allOn = YES, anyOn = NO, anyOff = NO;
    for (ZBMessengerGroup *group in parsedGroups) {
        totalParams += (NSInteger)group.parameterNames.count;
        for (NSNumber *pid in group.parameterNames) {
            NSNumber *value = group.values[pid];
            NSNumber *target = group.targets[pid];
            BOOL expected = target ? target.boolValue : YES;
            if (!value) { allOn = NO; continue; }
            totalValues++;
            if (value.boolValue) anyOn = YES;
            else anyOff = YES;
            if (value.boolValue != expected) allOn = NO;
        }
    }
    _managedValueCount = totalValues;
    _enabled = totalParams > 0 && allOn;
    if (_enabled) _status = totalParams > 1 ? @"已设置底栏与液态玻璃灰度覆盖" : @"已设置浮动底栏交互覆盖";
    else if (totalValues == 0) _status = @"未设置本地覆盖，跟随 Messenger 灰度";
    else if (anyOff && !anyOn) _status = @"已设置关闭覆盖";
    else _status = @"已有部分底栏覆盖";
    return self;
}

- (NSData *)setting:(BOOL)enabled error:(NSError **)error {
    BOOL matched = self.data != nil;
    for (ZBMessengerGroup *group in self.groups) {
        for (NSNumber *pid in group.parameterNames) {
            NSNumber *current = group.values[pid];
            NSNumber *target = group.targets[pid];
            BOOL expected = enabled ? (target ? target.boolValue : YES) : NO;
            if (!current || current.boolValue != expected) { matched = NO; break; }
        }
        if (!matched) break;
    }
    if (matched) return self.data;
    NSMutableDictionary *result = [self.object mutableCopy];
    for (ZBMessengerGroup *group in self.groups) {
        NSArray<NSNumber *> *ids = [group.parameterNames.allKeys sortedArrayUsingSelector:@selector(compare:)];
        NSMutableArray<NSString *> *entries = [group.lines mutableCopy];
        for (NSNumber *pid in ids) {
            NSString *name = group.parameterNames[pid];
            NSNumber *target = group.targets[pid];
            BOOL value = enabled ? (target ? target.boolValue : YES) : NO;
            NSString *line = [NSString stringWithFormat:@"%@: %@: %@", pid, name, value ? @"true" : @"false"];
            NSNumber *position = group.positions[pid];
            if (position) entries[position.unsignedIntegerValue] = line;
            else [entries addObject:line];
        }
        result[group.key ?: [group defaultKey]] = entries;
    }
    return [NSJSONSerialization dataWithJSONObject:result
                                           options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                             error:error];
}

- (NSData *)restoring:(ZBMessengerOverrides *)original error:(NSError **)error {
    NSMutableDictionary *result = [self.object mutableCopy];
    NSMutableDictionary<NSNumber *, ZBMessengerGroup *> *curBy = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, ZBMessengerGroup *> *origBy = [NSMutableDictionary dictionary];
    NSMutableSet<NSNumber *> *allIDs = [NSMutableSet set];
    for (ZBMessengerGroup *g in self.groups) { curBy[g.groupID] = g; [allIDs addObject:g.groupID]; }
    for (ZBMessengerGroup *g in original.groups) { origBy[g.groupID] = g; [allIDs addObject:g.groupID]; }
    NSArray<NSNumber *> *sortedIDs = [allIDs.allObjects sortedArrayUsingSelector:@selector(compare:)];
    for (NSNumber *gid in sortedIDs) {
        ZBMessengerGroup *cur = curBy[gid];
        ZBMessengerGroup *orig = origBy[gid];
        NSString *gname = cur.groupName.length ? cur.groupName : orig.groupName;
        NSString *defaultKey = gname.length ? [NSString stringWithFormat:@"%@:%@", gid, gname] : [gid stringValue];
        NSString *key = cur.key ?: orig.key ?: defaultKey;
        NSMutableArray<NSString *> *entries = [NSMutableArray array];
        if (cur) {
            NSSet<NSNumber *> *removed = [NSSet setWithArray:cur.positions.allValues];
            for (NSUInteger i = 0; i < cur.lines.count; i++) {
                if (![removed containsObject:@(i)]) [entries addObject:cur.lines[i]];
            }
        }
        if (orig) {
            NSArray<NSNumber *> *pids = [orig.positions.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
                return [orig.positions[a] compare:orig.positions[b]];
            }];
            for (NSNumber *pid in pids) {
                NSUInteger index = orig.positions[pid].unsignedIntegerValue;
                NSUInteger insertAt = MIN(index, entries.count);
                [entries insertObject:orig.lines[index] atIndex:insertAt];
            }
        }
        if (cur.key && ![cur.key isEqualToString:key]) [result removeObjectForKey:cur.key];
        if (entries.count == 0 && orig.key == nil) [result removeObjectForKey:key];
        else result[key] = entries;
    }
    if ([result isEqualToDictionary:original.object]) return original.data;
    if (result.count == 0 && original.data == nil) return nil;
    if ([result isEqualToDictionary:self.object]) return self.data;
    return [NSJSONSerialization dataWithJSONObject:result
                                           options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                             error:error];
}

@end

#pragma mark - 诊断导出辅助

static NSString *msgDiagDirectory(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (!docs.length) return nil;
    NSString *dir = [docs stringByAppendingPathComponent:@"MessengerDiag"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}
static void msgWriteDiagData(NSString *name, NSData *data) {
    if (!name.length || !data.length) return;
    NSString *dir = msgDiagDirectory();
    if (!dir.length) return;
    [data writeToFile:[dir stringByAppendingPathComponent:name] options:NSDataWritingAtomic error:nil];
}
static BOOL msgBytesContainCI(const uint8_t *bytes, size_t length, const char *needle) {
    size_t nlen = strlen(needle);
    if (!bytes || !nlen || length < nlen) return NO;
    for (size_t i = 0; i + nlen <= length; i++) {
        size_t j = 0;
        while (j < nlen) {
            uint8_t a = bytes[i + j];
            if (a >= 'A' && a <= 'Z') a = (uint8_t)(a + 32);
            if (a != (uint8_t)needle[j]) break;
            j++;
        }
        if (j == nlen) return YES;
    }
    return NO;
}
static void msgScanBinaryFile(NSString *label, NSString *path, NSMutableString *out) {
    if (!path.length) return;
    NSError *readError = nil;
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:&readError];
    if (!data.length) {
        [out appendFormat:@"[%@] 无法读取 %@：%@\n", label, path, readError.localizedDescription ?: @"未知错误"];
        return;
    }
    const uint8_t *bytes = data.bytes;
    size_t length = data.length;
    [out appendFormat:@"[%@] %@ (%zu bytes)\n", label, path, (unsigned long)length];
    NSArray<NSString *> *needles = @[
        @"enable_liquid_glass_tab_bar", @"enable_liquid_glass_navigation",
        @"enable_liquid_glass_side_panel", @"enable_liquid_glass_nav_button_fix",
        @"METAIsLiquidGlassEnabled", @"setUsesLiquidGlassBackground",
        @"UIDesignRequiresCompatibility", @"DisableSolarium",
        @"mios_liquid_glass", @"m4ios_floating_tab_bar", @"MDSModernTabBar", @"MDSFloatingContainerView",
        @"UIGlassEffect", @"mc_overrides.json", @"floating_tab_bar_interactions",
        @"disable_visual_effect_view", @"hide_tab_titles", @"disable_rasterization"
    ];
    for (NSString *needle in needles) {
        NSData *nd = [needle dataUsingEncoding:NSASCIIStringEncoding];
        const uint8_t *nb = nd.bytes;
        size_t nl = nd.length;
        NSUInteger count = 0;
        if (nl && length >= nl) {
            const uint8_t *cursor = bytes;
            const uint8_t *end = bytes + length;
            while ((size_t)(end - cursor) >= nl) {
                const uint8_t *hit = memchr(cursor, nb[0], (size_t)(end - cursor) - nl + 1);
                if (!hit) break;
                if (memcmp(hit, nb, nl) == 0) {
                    count++;
                    if (count <= 2) {
                        size_t pos = (size_t)(hit - bytes);
                        size_t start = pos > 48 ? pos - 48 : 0;
                        size_t finish = pos + nl + 80;
                        if (finish > length) finish = length;
                        [out appendFormat:@"  命中 %@ #%lu @%zu: ", needle, (unsigned long)count, pos];
                        for (size_t k = start; k < finish; k++) {
                            uint8_t c = bytes[k];
                            [out appendFormat:@"%c", (c >= 32 && c < 127) ? c : ' '];
                        }
                        [out appendString:@"\n"];
                    }
                }
                cursor = hit + 1;
            }
        }
        [out appendFormat:@"计数 %@ = %lu\n", needle, (unsigned long)count];
    }
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSMutableArray<NSString *> *found = [NSMutableArray array];
    size_t i = 0;
    while (i < length && found.count < 150) {
        uint8_t c = bytes[i];
        if (c < 32 || c >= 127) { i++; continue; }
        size_t start = i;
        while (i < length && bytes[i] >= 32 && bytes[i] < 127) i++;
        size_t run = i - start;
        if (run >= 4 && run <= 400 &&
            (msgBytesContainCI(bytes + start, run, "glass") ||
             msgBytesContainCI(bytes + start, run, "solarium") ||
             msgBytesContainCI(bytes + start, run, "liquid") ||
             msgBytesContainCI(bytes + start, run, "floating_tab_bar"))) {
            NSString *s = [[NSString alloc] initWithBytes:bytes + start length:run encoding:NSASCIIStringEncoding];
            if (s.length && ![seen containsObject:s]) {
                [seen addObject:s];
                [found addObject:s];
            }
        }
    }
    [out appendFormat:@"关键词字符串（%lu 条）：\n", (unsigned long)found.count];
    for (NSString *s in found) [out appendFormat:@"  %@\n", s];
}

#pragma mark - Store

@implementation ZBMessengerStore

#pragma mark 路径与身份

+ (nullable NSString *)normalizedRoot:(NSString *)path error:(NSError **)error {
    if (![path isKindOfClass:NSString.class] || !path.length) {
        msgSetError(error, @"Messenger 共享目录路径无效。");
        return nil;
    }
    if ([path rangeOfString:@"\0"].location != NSNotFound ||
        [[path componentsSeparatedByString:@"/"] containsObject:@".."] ||
        [[path componentsSeparatedByString:@"/"] containsObject:@"."]) {
        msgSetError(error, @"Messenger 共享目录路径无效。");
        return nil;
    }
    NSString *root = [path stringByStandardizingPath];
    if ([root hasPrefix:@"/var/"]) root = [@"/private" stringByAppendingString:root];
    NSString *prefix = @"/private/var/mobile/Containers/Shared/AppGroup/";
    if (![root hasPrefix:prefix] ||
        ![NSUUID.alloc initWithUUIDString:[root substringFromIndex:prefix.length]]) {
        msgSetError(error, @"请填写 Messenger 的共享 AppGroup 容器根目录。");
        return nil;
    }
    return root;
}

+ (nullable NSString *)safePathUnderRoot:(NSString *)root relative:(NSString *)relative
                                directory:(BOOL)directory allowMissing:(BOOL)allowMissing
                                    error:(NSError **)error {
    NSArray<NSString *> *parts = [relative componentsSeparatedByString:@"/"];
    if ([parts containsObject:@".."] || [parts containsObject:@"."] || [parts containsObject:@""]) {
        msgSetError(error, @"Messenger 文件路径无效。");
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
            msgSetError(error, [NSString stringWithFormat:@"无法读取 Messenger 路径 %@（系统错误 %d）。", part, errno]);
            return nil;
        }
        mode_t expected = (index == lastIndex && !directory) ? S_IFREG : S_IFDIR;
        if ((info.st_mode & S_IFMT) != expected) {
            msgSetError(error, @"Messenger 路径包含符号链接或文件类型异常。");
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
        msgSetError(error, [NSString stringWithFormat:@"无法打开 Messenger 文件 %@（系统错误 %d），请检查连接设置。", path.lastPathComponent, errno]);
        return nil;
    }
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) {
        msgSetError(error, [NSString stringWithFormat:@"无法打开 Messenger 文件 %@（系统错误 %d），请检查连接设置。", path.lastPathComponent, errno]);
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
        msgSetError(error, @"Messenger 配置为空或过大。");
        return nil;
    }
    return data;
}

/// 递归收集 mobileconfig 下有限层级的条目（最多 3 层、200 项），用于配置结构识别。
+ (void)collectEntriesUnderRoot:(NSString *)root relative:(NSString *)relative depth:(NSInteger)depth
                         output:(NSMutableArray<NSString *> *)output {
    if (depth > 3 || output.count >= 200) return;
    NSString *path = [self safePathUnderRoot:root relative:relative directory:YES allowMissing:NO error:NULL];
    if (!path) return;
    NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:path error:nil];
    for (NSString *name in [names sortedArrayUsingSelector:@selector(compare:)]) {
        if (output.count >= 200) break;
        NSString *child = [relative stringByAppendingPathComponent:name];
        struct stat info;
        NSString *full = [root stringByAppendingPathComponent:child];
        if (lstat(full.fileSystemRepresentation, &info) != 0) continue;
        if (S_ISLNK(info.st_mode)) continue;
        if (S_ISDIR(info.st_mode)) {
            [output addObject:[child stringByAppendingString:@"/"]];
            [self collectEntriesUnderRoot:root relative:child depth:depth + 1 output:output];
        } else if (S_ISREG(info.st_mode)) {
            [output addObject:child];
        }
    }
}

/// 本应用经 hotd0g 访问时可能读不到共享容器的隐藏系统元数据；
/// 此时按 Messenger 自身的配置结构确认身份：mc_overrides.json 含 102680 组，
/// 或 mobileconfig 文本配置包含 102680:mios_liquid_glass / floating_tab_bar_interactions。
+ (BOOL)validateConfigurationIdentity:(NSString *)root log:(NSMutableString *)log error:(NSError **)error {
    NSMutableArray<NSString *> *entries = [NSMutableArray array];
    [self collectEntriesUnderRoot:root relative:kMsgRelative depth:0 output:entries];
    [log appendFormat:@"mobileconfig 目录项（%lu）：%@\n", (unsigned long)entries.count,
     entries.count ? [[entries subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)16, entries.count))] componentsJoinedByString:@", "] : @"(空)"];
    // 强信号：本地覆盖文件里已有 Messenger 的 102680 组。
    NSData *overrideData = [self readRoot:root relative:kMsgOverrideRelative maxSize:16 * 1024 * 1024 optional:YES error:NULL];
    if (overrideData.length) {
        id parsed = [NSJSONSerialization JSONObjectWithData:overrideData options:0 error:NULL];
        if ([parsed isKindOfClass:NSDictionary.class]) {
            for (id key in (NSDictionary *)parsed) {
                if ([key isKindOfClass:NSString.class] &&
                    ([key isEqualToString:@"102680"] || [key hasPrefix:@"102680:"])) {
                    [log appendString:@"通过 Messenger 本地覆盖组 102680 确认共享容器。\n"];
                    return YES;
                }
            }
        }
    }
    NSUInteger scanned = 0;
    BOOL facebookMarker = NO, messengerMarker = NO;
    NSString *messengerEntry = nil;
    for (NSString *entry in entries) {
        if ([entry hasSuffix:@"/"]) continue;
        NSString *lower = entry.lastPathComponent.lowercaseString;
        BOOL likelyText = [lower hasSuffix:@".txt"] || [lower hasSuffix:@".json"] ||
                          [lower hasSuffix:@".plist"] || [lower containsString:@"params_map"] ||
                          [lower containsString:@"admin"];
        if (!likelyText) continue;
        if (scanned >= 32) break;
        scanned++;
        NSData *data = [self readRoot:root relative:entry maxSize:4 * 1024 * 1024 optional:YES error:NULL];
        if (!data) continue;
        NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if (!text.length) continue;
        if ([text containsString:@"fbios_navigation_floating_tab_bar"]) facebookMarker = YES;
        if ([text containsString:@"mios_liquid_glass"] ||
            [text containsString:@"floating_tab_bar_interactions"] ||
            [text containsString:@"102680:"] ||
            [text containsString:@"\"102680\""]) {
            messengerMarker = YES;
            if (!messengerEntry) messengerEntry = entry;
        }
    }
    if (messengerMarker && !facebookMarker) {
        [log appendFormat:@"通过 Messenger 配置结构确认共享容器（%@）。\n", messengerEntry];
        return YES;
    }
    if (facebookMarker) {
        [log appendString:@"mobileconfig 含 Facebook 底栏组标记，判定为其他应用容器。\n"];
        return msgSetErrorCode(error, 3, @"共享目录属于 Facebook，不是 Messenger。");
    }
    return msgSetErrorCode(error, 2, @"无法确认 Messenger 共享容器标识，请检查连接设置。");
}

+ (BOOL)validateIdentity:(NSString *)root log:(NSMutableString *)log error:(NSError **)error {
    uint8_t bytes[512] = {0};
    ssize_t count = getxattr(root.fileSystemRepresentation, "com.apple.containermanager.identifier", bytes, sizeof(bytes), 0, 0);
    if (count > 0) {
        NSData *identData = [NSData dataWithBytes:bytes length:(NSUInteger)count];
        NSString *identity = [[NSString alloc] initWithData:identData encoding:NSUTF8StringEncoding];
        identity = [identity componentsSeparatedByString:@"\0"].firstObject;
        if (identity.length) {
            if (![identity isEqualToString:kMsgGroup]) {
                return msgSetError(error, @"共享目录标识属于其他应用，未进行修改。");
            }
            [log appendString:@"通过目录属性确认 Messenger 共享容器。\n"];
            return YES;
        }
    }
    NSError *metaError = nil;
    NSData *metadata = [self readRoot:root relative:@".com.apple.mobile_container_manager.metadata.plist"
                              maxSize:256 * 1024 optional:YES error:&metaError];
    if (metaError) {
        [log appendFormat:@"系统元数据不可读（%@），尝试 Messenger 配置校验。\n", metaError.localizedDescription];
        return [self validateConfigurationIdentity:root log:log error:error];
    }
    if (metadata) {
        id plist = [NSPropertyListSerialization propertyListWithData:metadata options:0 format:NULL error:nil];
        if ([plist isKindOfClass:NSDictionary.class] &&
            [((NSDictionary *)plist)[@"MCMMetadataIdentifier"] isEqual:kMsgGroup]) {
            [log appendString:@"通过系统元数据确认 Messenger 共享容器。\n"];
            return YES;
        }
        return msgSetError(error, @"共享目录元数据与 Messenger 不匹配，未进行修改。");
    }
    [log appendString:@"共享容器缺少可读的系统元数据，尝试 Messenger 配置校验。\n"];
    return [self validateConfigurationIdentity:root log:log error:error];
}

#pragma mark 发现与授权

+ (void)recordDiscovery:(NSString *)text log:(NSMutableString *)log {
    [log appendString:text];
    ZBDebugLog(@"Messenger 目录发现：%@", text);
}

+ (nullable NSString *)discoverWithLog:(NSMutableString *)log error:(NSError **)error {
    int64_t token = [ZBBackend.shared grantAccess:kMsgAppGroupParent];
    if (token < 0) {
        msgSetError(error, @"无法访问 Messenger 共享目录，请检查连接与签名设置。");
        return nil;
    }
    NSError *listError = nil;
    NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:kMsgAppGroupParent error:&listError];
    if (!names) {
        if (error) *error = msgError([@"无法列出 AppGroup 共享容器，请检查访问方式。\n" stringByAppendingString:listError.localizedDescription ?: @""]);
        return nil;
    }
    NSArray<NSString *> *sorted = [names sortedArrayUsingSelector:@selector(compare:)];
    NSMutableArray<NSString *> *matches = [NSMutableArray array];
    NSMutableArray<NSString *> *failures = [NSMutableArray array];
    NSMutableArray<NSString *> *unidentified = [NSMutableArray array];
    for (NSString *name in sorted) {
        if (![NSUUID.alloc initWithUUIDString:name]) continue;
        NSString *root = [kMsgAppGroupParent stringByAppendingPathComponent:name];
        struct stat info;
        NSString *relative = [root stringByAppendingPathComponent:kMsgRelative];
        if (lstat(relative.fileSystemRepresentation, &info) != 0 && errno == ENOENT) continue;
        NSError *candidateError = nil;
        BOOL ok = [self safePathUnderRoot:root relative:kMsgRelative directory:YES allowMissing:NO error:&candidateError] != nil;
        if (ok) ok = [self validateIdentity:root log:log error:&candidateError];
        if (ok) [matches addObject:root];
        else {
            if (candidateError.code == 2) [unidentified addObject:root];
            [failures addObject:[NSString stringWithFormat:@"容器 %@…，%@", [name substringToIndex:MIN((NSUInteger)8, name.length)],
                                      candidateError.localizedDescription ?: @"校验失败"]];
        }
    }
    // 系统元数据与配置结构均不可用时，若只有一个 non-Facebook 的 mobileconfig 容器，按排除法选为 Messenger。
    if (matches.count == 0 && unidentified.count == 1) {
        [matches addObject:unidentified[0]];
        [log appendFormat:@"仅剩一个未确认身份的 mobileconfig 共享容器，按排除法选为 Messenger：%@\n", unidentified[0]];
    }
    NSString *detail = [NSString stringWithFormat:@"扫描 %lu 项，命中 %lu 项。\n%@", (unsigned long)names.count,
                        (unsigned long)matches.count,
                        failures.count ? [[failures subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)5, failures.count))] componentsJoinedByString:@"\n"] : @""];
    [self recordDiscovery:detail log:log];
    if (matches.count == 1) return matches[0];
    if (error) {
        if (matches.count > 1) *error = msgError(@"发现多个 Messenger 共享目录，请在连接设置中指定当前目录。");
        else {
            NSString *reason = failures.count ? [[failures subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)5, failures.count))] componentsJoinedByString:@"\n"] : @"";
            *error = msgError([@"未能确认 Messenger 共享目录，请先登录并打开首页。\n" stringByAppendingString:reason]);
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
        msgSetError(error, @"无法访问 Messenger 共享目录，请检查连接与签名设置。");
        return nil;
    }
    if (![self validateIdentity:root log:log error:error]) return nil;
    return block(root, error);
}

#pragma mark 状态 / 基线

/// 解析映射文件（v2 增量格式），返回其中所有实验组：
/// @{@"id": NSNumber(十进制组号), @"name": NSString(组名), @"params": @{NSNumber: NSString}}。
+ (NSArray<NSDictionary *> *)groupsInMapping:(NSData *)data log:(NSMutableString *)log {
    NSMutableArray<NSDictionary *> *result = [NSMutableArray array];
    if (!data.length || data.length > 16 * 1024 * 1024) return result;
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!text.length) return result;
    text = [text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    if (![text hasPrefix:@"v2,"]) return result;
    NSArray<NSString *> *sections = [text componentsSeparatedByString:@"*"];
    for (NSUInteger sectionIndex = 1; sectionIndex < sections.count; sectionIndex++) {
        NSString *section = sections[sectionIndex];
        if (!section.length) continue;
        NSArray<NSString *> *rows = [section componentsSeparatedByString:@"\n"];
        if (!rows.count) continue;
        NSArray<NSString *> *header = [rows[0] componentsSeparatedByString:@","];
        if (header.count != 3) continue;
        long long groupID = -1;
        if (!msgHexNumber(header[2], &groupID) || groupID < 0 || groupID > INT_MAX) {
            [log appendFormat:@"映射段 %lu 的实验组编号无法解析，已跳过。\n", (unsigned long)sectionIndex];
            continue;
        }
        NSString *groupName = msgTrim(header[0]);
        NSMutableDictionary<NSNumber *, NSString *> *params = [NSMutableDictionary dictionary];
        long long paramID = -1;
        BOOL bad = NO;
        for (NSUInteger rowIndex = 1; rowIndex < rows.count; rowIndex++) {
            NSString *row = rows[rowIndex];
            if (!row.length) continue;
            NSArray<NSString *> *fields = [row componentsSeparatedByString:@","];
            if (fields.count < 2) { bad = YES; break; }
            long long delta = 1;
            if (msgTrim(fields[1]).length) {
                if (!msgHexNumber(fields[1], &delta) || delta <= 0 || delta > 65535 ||
                    paramID > 65535 - delta) {
                    bad = YES;
                    break;
                }
            }
            paramID += delta;
            if (paramID < 0 || paramID > INT_MAX) { bad = YES; break; }
            NSString *name = msgTrim(fields[0]);
            if (name.length) params[@((int)paramID)] = name;
        }
        if (bad) {
            [log appendFormat:@"映射组 %lld（%@）格式不兼容，已跳过。\n", groupID, groupName];
            continue;
        }
        if (!params.count) continue;
        [result addObject:@{@"id": @((int)groupID), @"name": groupName ?: @"", @"params": [params copy]}];
    }
    return result;
}

/// 查找 mobileconfig 根目录及一层账号子目录下的 params_map*（解析优先）和 params_names*（仅导出诊断）。
+ (NSArray<NSString *> *)mappingFilesUnderRoot:(NSString *)root {
    NSMutableArray<NSString *> *admin = [NSMutableArray array];
    NSMutableArray<NSString *> *others = [NSMutableArray array];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSString *base = [self safePathUnderRoot:root relative:kMsgRelative directory:YES allowMissing:NO error:NULL];
    if (!base) return @[];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *top = [[fm contentsOfDirectoryAtPath:base error:nil]
                                 sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *name in top) {
        NSString *relative = [kMsgRelative stringByAppendingPathComponent:name];
        NSString *full = [base stringByAppendingPathComponent:name];
        struct stat info;
        if (lstat(full.fileSystemRepresentation, &info) != 0 || S_ISLNK(info.st_mode)) continue;
        if (S_ISREG(info.st_mode)) {
            if ([self safePathUnderRoot:root relative:relative directory:NO allowMissing:NO error:NULL]) {
                if ([name isEqualToString:kMsgMappingAdmin]) [admin addObject:relative];
                else if ([name hasPrefix:@"params_map"]) [others addObject:relative];
                else if ([name hasPrefix:@"params_names"]) [names addObject:relative];
            }
            continue;
        }
        if (!S_ISDIR(info.st_mode)) continue;
        NSArray<NSString *> *children = [[fm contentsOfDirectoryAtPath:full error:nil]
                                         sortedArrayUsingSelector:@selector(compare:)];
        for (NSString *leaf in children) {
            if (![leaf isEqualToString:kMsgMappingAdmin] && ![leaf hasPrefix:@"params_map"] &&
                ![leaf hasPrefix:@"params_names"]) continue;
            NSString *childRelative = [relative stringByAppendingPathComponent:leaf];
            if (![self safePathUnderRoot:root relative:childRelative directory:NO allowMissing:NO error:NULL]) continue;
            if ([leaf isEqualToString:kMsgMappingAdmin]) [admin addObject:childRelative];
            else if ([leaf hasPrefix:@"params_map"]) [others addObject:childRelative];
            else [names addObject:childRelative];
        }
    }
    [admin addObjectsFromArray:others];
    [admin addObjectsFromArray:names];
    return [admin copy];
}

/// 把映射与当前覆盖复制到本应用 Documents/MessengerDiag，便于排查时读取。
+ (void)exportDiagnosticsForRoot:(NSString *)root files:(NSArray<NSString *> *)files {
    NSString *dir = msgDiagDirectory();
    if (!dir.length) return;
    for (NSString *relative in files) {
        if (![relative isKindOfClass:NSString.class] || !relative.length) continue;
        NSData *data = [self readRoot:root relative:relative maxSize:16 * 1024 * 1024 optional:YES error:NULL];
        if (!data) continue;
        NSArray<NSString *> *parts = [relative componentsSeparatedByString:@"/"];
        NSString *name = parts.count >= 3
            ? [NSString stringWithFormat:@"%@_%@", parts[parts.count - 2], parts.lastObject]
            : parts.lastObject;
        name = [name stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
        if (!name.length || [name isEqualToString:@"."] || [name isEqualToString:@".."]) continue;
        [data writeToFile:[dir stringByAppendingPathComponent:name] options:NSDataWritingAtomic error:nil];
    }
    NSArray<NSString *> *overrideFiles = [self overrideRelativesForRoot:root];
    for (NSString *relative in overrideFiles) {
        NSData *current = [self readRoot:root relative:relative maxSize:16 * 1024 * 1024
                                optional:YES error:NULL];
        if (!current.length) continue;
        NSString *outName = @"current_mc_overrides.json";
        NSArray<NSString *> *parts = [relative componentsSeparatedByString:@"/"];
        if (parts.count >= 3) {
            outName = [NSString stringWithFormat:@"current_%@_mc_overrides.json", parts[parts.count - 2]];
        }
        [current writeToFile:[dir stringByAppendingPathComponent:outName]
                     options:NSDataWritingAtomic error:nil];
    }
    NSString *base = [self safePathUnderRoot:root relative:kMsgRelative directory:YES allowMissing:NO error:NULL];
    if (base) {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSArray<NSString *> *top = [[fm contentsOfDirectoryAtPath:base error:nil]
                                     sortedArrayUsingSelector:@selector(compare:)];
        NSUInteger exported = 0;
        for (NSString *name in top) {
            if (exported >= 30) break;
            NSString *full = [base stringByAppendingPathComponent:name];
            struct stat info;
            if (lstat(full.fileSystemRepresentation, &info) != 0 || !S_ISDIR(info.st_mode)) continue;
            NSString *childRel = [kMsgRelative stringByAppendingPathComponent:name];
            NSArray<NSString *> *children = [[fm contentsOfDirectoryAtPath:full error:nil]
                                             sortedArrayUsingSelector:@selector(compare:)];
            for (NSString *leaf in children) {
                if (exported >= 30) break;
                if (![leaf hasSuffix:@".mctable"] && ![leaf hasSuffix:@".meta"] && ![leaf hasSuffix:@".idx"]) continue;
                NSString *rel = [childRel stringByAppendingPathComponent:leaf];
                NSData *data = [self readRoot:root relative:rel maxSize:8 * 1024 * 1024 optional:YES error:NULL];
                if (!data) continue;
                NSString *outName = [NSString stringWithFormat:@"%@_%@", name, leaf];
                [data writeToFile:[dir stringByAppendingPathComponent:outName]
                          options:NSDataWritingAtomic error:nil];
                exported++;
            }
        }
    }
}

+ (void)exportRuntimeDiagnosticsForRoot:(NSString *)root log:(NSMutableString *)log {
#if TARGET_OS_IPHONE
    static BOOL done = NO;
    if (done) return;
    done = YES;
    NSMutableString *report = [NSMutableString string];
    NSString *container = [ZBBackend.shared fastContainerForBundle:kMsgBundle log:NULL];
    [report appendFormat:@"Messenger 数据容器：%@\n", container ?: @"(nil)"];
    if (container.length) {
        NSString *prefsDir = [container stringByAppendingPathComponent:@"Library/Preferences"];
        [ZBBackend.shared grantAccess:prefsDir];
        NSString *prefsPath = [prefsDir stringByAppendingPathComponent:@"com.facebook.Messenger.plist"];
        NSData *prefsData = ZBReadData(prefsPath, NULL);
        [report appendFormat:@"偏好文件：%@（%lu bytes）\n", prefsData ? @"存在" : @"未读取到", (unsigned long)prefsData.length];
        if (prefsData.length) {
            id plist = [NSPropertyListSerialization propertyListWithData:prefsData options:0 format:NULL error:nil];
            if ([plist isKindOfClass:NSDictionary.class]) {
                NSDictionary *prefs = plist;
                id solarium = prefs[@"com.apple.SwiftUI.DisableSolarium"];
                [report appendFormat:@"DisableSolarium：%@\n", solarium ? [solarium description] : @"未设置"];
                NSArray<NSString *> *keys = [[prefs allKeys] sortedArrayUsingSelector:@selector(compare:)];
                NSArray<NSString *> *shown = keys.count > 60 ? [keys subarrayWithRange:NSMakeRange(0, 60)] : keys;
                [report appendFormat:@"偏好键（%lu）：%@%@\n", (unsigned long)keys.count,
                 [shown componentsJoinedByString:@", "], keys.count > 60 ? @" …" : @""];
            }
            msgWriteDiagData(@"messenger_prefs.plist", prefsData);
        }
        if ([ZBBackend.shared grantAccess:container] >= 0) {
            NSFileManager *diagFM = [NSFileManager defaultManager];
            NSArray<NSString *> *top = [[diagFM contentsOfDirectoryAtPath:container error:nil]
                                        sortedArrayUsingSelector:@selector(compare:)];
            NSUInteger shownTop = MIN((NSUInteger)12, top.count);
            [report appendFormat:@"数据容器顶层（%lu）：%@\n", (unsigned long)top.count,
             shownTop ? [[top subarrayWithRange:NSMakeRange(0, shownTop)] componentsJoinedByString:@", "] : @"(空)"];
            NSMutableArray<NSString *> *found = [NSMutableArray array];
            for (NSString *sub in @[@"Documents", @"Library", @"tmp"]) {
                NSString *dir = [container stringByAppendingPathComponent:sub];
                [ZBBackend.shared grantAccess:dir];
                NSArray<NSString *> *items = [[diagFM contentsOfDirectoryAtPath:dir error:nil]
                                              sortedArrayUsingSelector:@selector(compare:)];
                NSUInteger shown = MIN((NSUInteger)16, items.count);
                [report appendFormat:@"%@（%lu）：%@\n", sub, (unsigned long)items.count,
                 shown ? [[items subarrayWithRange:NSMakeRange(0, shown)] componentsJoinedByString:@", "] : @"(空)"];
                for (NSString *item in items) {
                    if ([item rangeOfString:@"mobileconfig" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                        [item rangeOfString:@"override" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                        [item hasSuffix:@".mctable"]) {
                        [found addObject:[sub stringByAppendingPathComponent:item]];
                    }
                }
            }
            [report appendFormat:@"数据容器内 mobileconfig/覆盖相关项：%@\n",
             found.count ? [found componentsJoinedByString:@", "] : @"无"];
        }
    }
    dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_LAZY | RTLD_LOCAL);
    Class proxyClass = NSClassFromString(@"LSApplicationProxy");
    id proxy = nil;
    SEL proxySel = NSSelectorFromString(@"applicationProxyForIdentifier:");
    if (proxyClass && [proxyClass respondsToSelector:proxySel]) {
        proxy = ((id (*)(id, SEL, NSString *))objc_msgSend)(proxyClass, proxySel, kMsgBundle);
    }
    NSString *bundlePath = nil;
    if (proxy) {
        for (NSString *key in @[@"bundleURL", @"executableURL", @"bundleContainerURL"]) {
            @try {
                id u = [proxy valueForKey:key];
                if ([u isKindOfClass:NSURL.class]) bundlePath = [(NSURL *)u path];
                else if ([u isKindOfClass:NSString.class]) bundlePath = u;
            } @catch (__unused NSException *e) {}
            if (!bundlePath.length) {
                SEL sel = NSSelectorFromString(key);
                if ([proxy respondsToSelector:sel]) {
                    id u = ((id (*)(id, SEL))objc_msgSend)(proxy, sel);
                    if ([u isKindOfClass:NSURL.class]) bundlePath = [(NSURL *)u path];
                    else if ([u isKindOfClass:NSString.class]) bundlePath = u;
                }
            }
            if (bundlePath.length) break;
        }
    }
    if (!bundlePath.length) {
        // LSApplicationProxy 在应用内可能返回空，直接枚举 Bundle 容器目录兜底。
        NSString *appsDir = @"/private/var/containers/Bundle/Application";
        [ZBBackend.shared grantAccess:appsDir];
        NSFileManager *fm = [NSFileManager defaultManager];
        NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:appsDir error:nil];
        [report appendFormat:@"应用包目录扫描：%lu 项\n", (unsigned long)entries.count];
        for (NSString *entry in entries) {
            NSString *container = [appsDir stringByAppendingPathComponent:entry];
            [ZBBackend.shared grantAccess:container];
            NSArray<NSString *> *children = [fm contentsOfDirectoryAtPath:container error:nil];
            for (NSString *child in children) {
                if (![child.pathExtension isEqualToString:@"app"]) continue;
                NSString *app = [container stringByAppendingPathComponent:child];
                [ZBBackend.shared grantAccess:app];
                NSData *infoData = [NSData dataWithContentsOfFile:[app stringByAppendingPathComponent:@"Info.plist"]];
                if (!infoData.length) continue;
                id infoObj = [NSPropertyListSerialization propertyListWithData:infoData options:0 format:NULL error:nil];
                if ([infoObj isKindOfClass:NSDictionary.class] && [infoObj[@"CFBundleIdentifier"] isEqual:kMsgBundle]) {
                    bundlePath = app;
                    break;
                }
            }
            if (bundlePath.length) break;
        }
    }
    [report appendFormat:@"应用包：%@\n", bundlePath ?: @"(nil)"];
    if (bundlePath.length) {
        [ZBBackend.shared grantAccess:bundlePath];
        NSData *infoData = [NSData dataWithContentsOfFile:[bundlePath stringByAppendingPathComponent:@"Info.plist"]
                                                  options:0 error:NULL];
        if (infoData.length) {
            msgWriteDiagData(@"messenger_Info.plist", infoData);
            id infoObj = [NSPropertyListSerialization propertyListWithData:infoData options:0 format:NULL error:nil];
            if ([infoObj isKindOfClass:NSDictionary.class]) {
                NSDictionary *info = infoObj;
                for (NSString *key in @[@"CFBundleShortVersionString", @"CFBundleVersion", @"UIDesignRequiresCompatibility",
                                        @"MinimumOSVersion", @"DTPlatformVersion", @"DTXcode"]) {
                    id v = info[key];
                    [report appendFormat:@"%@：%@\n", key, v ? [v description] : @"(未设置)"];
                }
                NSString *execName = [info[@"CFBundleExecutable"] isKindOfClass:NSString.class] ? info[@"CFBundleExecutable"] : @"Messenger";
                NSMutableString *scan = [NSMutableString string];
                msgScanBinaryFile(@"main", [bundlePath stringByAppendingPathComponent:execName], scan);
                for (NSString *fw in @[@"FBSharedFramework", @"FBUIKit", @"FBSharedDynamic"]) {
                    NSString *p = [bundlePath stringByAppendingPathComponent:
                                   [NSString stringWithFormat:@"Frameworks/%@.framework/%@", fw, fw]];
                    if ([[NSFileManager defaultManager] fileExistsAtPath:p]) msgScanBinaryFile(fw, p, scan);
                }
                NSString *fwDir = [bundlePath stringByAppendingPathComponent:@"Frameworks"];
                NSArray<NSString *> *allFW = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:fwDir error:NULL];
                [scan appendFormat:@"Frameworks 目录（%lu）：%@\n", (unsigned long)allFW.count,
                 allFW.count ? [allFW componentsJoinedByString:@", "] : @"(不可读或为空)"];
                msgWriteDiagData(@"messenger_scan.txt", [scan dataUsingEncoding:NSUTF8StringEncoding]);
                [report appendFormat:@"扫描报告：messenger_scan.txt（%lu 字符）\n", (unsigned long)scan.length];
            }
        } else {
            [report appendString:@"Info.plist：不可读取\n"];
        }
    }
    NSString *text = [report copy];
    msgWriteDiagData(@"runtime_diag.txt", [text dataUsingEncoding:NSUTF8StringEncoding]);
    [log appendFormat:@"运行时诊断：\n%@\n", text];
#else
    (void)root;
    (void)log;
#endif
}

+ (NSArray<NSDictionary *> *)managedGroupsForRoot:(NSString *)root log:(NSMutableString *)log {
    NSArray<NSString *> *files = [self mappingFilesUnderRoot:root];
    [self exportDiagnosticsForRoot:root files:files];
    [self exportRuntimeDiagnosticsForRoot:root log:log];
    if (!files.count) {
        [log appendString:@"未找到 adminMc 参数映射，只管理参数 176（浮动底栏交互）。\n"];
        return @[@{@"id": @(kMsgGroupID), @"name": kMsgGroupName,
                    @"params": @{@176: @"floating_tab_bar_interactions"}}];
    }
    NSMutableDictionary<NSNumber *, NSDictionary *> *merged = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *notes = [NSMutableArray array];
    for (NSString *relative in files) {
        if (![relative.lastPathComponent hasPrefix:@"params_map"]) continue;
        NSData *data = [self readRoot:root relative:relative maxSize:16 * 1024 * 1024 optional:YES error:NULL];
        if (!data) {
            [notes addObject:[NSString stringWithFormat:@"%@ 无法读取", relative]];
            continue;
        }
        NSArray<NSDictionary *> *groups = [self groupsInMapping:data log:log];
        if (!groups.count) {
            [notes addObject:[NSString stringWithFormat:@"%@ 未解析出参数组", relative]];
            continue;
        }
        [notes addObject:[NSString stringWithFormat:@"%@ → %lu 组", relative, (unsigned long)groups.count]];
        for (NSDictionary *group in groups) {
            NSNumber *gid = group[@"id"];
            NSDictionary *params = group[@"params"];
            NSDictionary *existing = merged[gid];
            if (!existing) {
                merged[gid] = group;
                continue;
            }
            NSMutableDictionary<NSNumber *, NSString *> *combined = [existing[@"params"] mutableCopy];
            for (NSNumber *pid in params) {
                if (!combined[pid]) combined[pid] = params[pid];
            }
            NSMutableDictionary *updated = [existing mutableCopy];
            updated[@"params"] = [combined copy];
            merged[gid] = updated;
        }
    }
    [log appendFormat:@"adminMc 映射文件：%@\n", notes.count ? [notes componentsJoinedByString:@"；"] : @"无"];
    NSArray<NSNumber *> *groupIDs = [merged.allKeys sortedArrayUsingSelector:@selector(compare:)];
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    for (NSNumber *gid in groupIDs) {
        NSDictionary *group = merged[gid];
        NSString *gname = group[@"name"] ?: @"";
        NSDictionary<NSNumber *, NSString *> *params = group[@"params"];
        NSArray<NSNumber *> *pids = [params.allKeys sortedArrayUsingSelector:@selector(compare:)];
        for (NSNumber *pid in pids) {
            NSString *pname = params[pid];
            NSString *lower = pname.lowercaseString;
            if ([lower containsString:@"glass"] || [lower containsString:@"liquid"] ||
                [lower containsString:@"tab_bar"] || [lower containsString:@"tabbar"] ||
                [lower containsString:@"floating"] || [lower containsString:@"native"]) {
                if (candidates.count < 80) {
                    [candidates addObject:[NSString stringWithFormat:@"%lld:%@·%@:%@",
                                           gid.longLongValue, gname, pid, pname]];
                }
            }
        }
    }
    [log appendFormat:@"映射中与玻璃/底栏相关的候选（%lu 项，共 %lu 个实验组）：%@\n",
     (unsigned long)candidates.count, (unsigned long)groupIDs.count,
     candidates.count ? [candidates componentsJoinedByString:@", "] : @"无"];
    NSMutableArray<NSDictionary *> *specs = [NSMutableArray array];
    BOOL has102680 = NO;
    for (NSNumber *gid in groupIDs) {
        NSDictionary *group = merged[gid];
        NSString *gname = group[@"name"] ?: @"";
        NSDictionary<NSNumber *, NSString *> *params = group[@"params"];
        BOOL liquidGroup = msgGroupIsLiquidGlass(gname);
        NSMutableDictionary<NSNumber *, NSString *> *managed = [NSMutableDictionary dictionary];
        NSMutableDictionary<NSNumber *, NSNumber *> *targets = [NSMutableDictionary dictionary];
        for (NSNumber *pid in params) {
            NSString *pname = params[pid];
            BOOL matched = liquidGroup ? msgIsManagedName(pname) : msgIsStrongGlassGateName(pname);
            if (matched) managed[pid] = pname;
        }
        if (msgGroupIsFloatingTabBar(gname)) {
            // 浮动底栏组带视觉材质相关参数：开启组、关闭禁用视觉特效/光栅化，
            // 并开启隐藏标题作为确认 Messenger 是否读取本地覆盖的探针。
            if ([params[@0] isEqualToString:@"enabled"]) {
                managed[@0] = params[@0];
                targets[@0] = @YES;
            }
            if ([params[@1] isEqualToString:@"hide_tab_titles"]) {
                managed[@1] = params[@1];
                targets[@1] = @YES;
            }
            if ([params[@14] isEqualToString:@"disable_rasterization"]) {
                managed[@14] = params[@14];
                targets[@14] = @NO;
            }
            if ([params[@15] isEqualToString:@"disable_visual_effect_view"]) {
                managed[@15] = params[@15];
                targets[@15] = @NO;
            }
        }
        if (gid.longLongValue == kMsgGroupID) {
            has102680 = YES;
            NSString *name176 = params[@176];
            if (!name176.length) name176 = @"floating_tab_bar_interactions";
            managed[@176] = name176;
        }
        if (managed.count) {
            NSMutableDictionary *spec = [NSMutableDictionary dictionaryWithDictionary:
                @{@"id": gid, @"name": gname, @"params": [managed copy]}];
            if (targets.count) spec[@"targets"] = [targets copy];
            [specs addObject:[spec copy]];
        }
    }
    if (!has102680) {
        [specs addObject:@{@"id": @(kMsgGroupID), @"name": kMsgGroupName,
                           @"params": @{@176: @"floating_tab_bar_interactions"}}];
    }
    [specs sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"id"] compare:b[@"id"]];
    }];
    NSMutableArray<NSString *> *summaries = [NSMutableArray array];
    for (NSDictionary *spec in specs) {
        NSDictionary<NSNumber *, NSString *> *pm = spec[@"params"];
        NSMutableArray<NSString *> *entries = [NSMutableArray array];
        for (NSNumber *pid in [pm.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            [entries addObject:[NSString stringWithFormat:@"%@:%@", pid, pm[pid]]];
        }
        [summaries addObject:[NSString stringWithFormat:@"%@:%@ → %@", spec[@"id"], spec[@"name"],
                              [entries componentsJoinedByString:@", "]]];
    }
    [log appendFormat:@"管理实验组（%lu 个）：%@\n", (unsigned long)specs.count,
     [summaries componentsJoinedByString:@"；"]];
    return [specs copy];
}

/// 解析 params_map_v4_u*.txt：每个 bool 参数记录 8 字节，返回 @{@"组号:参数号": @(槽位)}。
+ (nullable NSDictionary<NSString *, NSNumber *> *)boolSlotsInV4Map:(NSData *)data {
    if (![data isKindOfClass:NSData.class] || data.length < 72) return nil;
    const uint8_t *bytes = data.bytes;
    if (bytes[0] != 'v' || bytes[1] != '4') return nil;
    NSUInteger hashStart = NSNotFound;
    for (NSUInteger i = 2; i + 32 <= data.length; i++) {
        BOOL hex = YES;
        for (NSUInteger j = 0; j < 32; j++) {
            uint8_t c = bytes[i + j];
            if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) { hex = NO; break; }
        }
        if (hex) { hashStart = i; break; }
    }
    if (hashStart == NSNotFound) return nil;
    NSUInteger start = hashStart + 32;
    if (data.length < start + 8 || (data.length - start) % 8 != 0) return nil;
    NSMutableDictionary<NSString *, NSNumber *> *result = [NSMutableDictionary dictionary];
    for (NSUInteger off = start; off + 8 <= data.length; off += 8) {
        uint64_t r = 0;
        for (int k = 7; k >= 0; k--) r = (r << 8) | bytes[off + k];
        unsigned type = (unsigned)((r >> 11) & 7);
        if (type != 1) continue;
        unsigned slot = (unsigned)((r >> 16) & 0xffff);
        unsigned pid = (unsigned)((r >> 32) & 0xfff);
        unsigned cid = (unsigned)((r >> 44) & 0xfffff);
        if (!cid) continue;
        result[[NSString stringWithFormat:@"%u:%u", cid, pid]] = @(slot);
    }
    return result.count ? [result copy] : nil;
}

/// 找到 mobileconfig 下每个数字 .data 目录的 latest.idx、v4 映射和当前主表。
+ (NSArray<NSDictionary *> *)tableEntriesForRoot:(NSString *)root {
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
    NSString *base = [self safePathUnderRoot:root relative:kMsgRelative directory:YES allowMissing:NO error:NULL];
    if (!base) return @[];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *names = [[fm contentsOfDirectoryAtPath:base error:nil]
                                   sortedArrayUsingSelector:@selector(compare:)] ?: @[];
    for (NSString *name in names) {
        if (![name hasSuffix:@".data"] || name.length <= 5) continue;
        NSString *stem = [name substringToIndex:name.length - 5];
        if (!msgAllDigits(stem)) continue;
        NSString *dirRel = [kMsgRelative stringByAppendingPathComponent:name];
        NSString *full = [base stringByAppendingPathComponent:name];
        struct stat info;
        if (lstat(full.fileSystemRepresentation, &info) != 0 || S_ISLNK(info.st_mode) || !S_ISDIR(info.st_mode)) continue;
        NSArray<NSString *> *children = [[fm contentsOfDirectoryAtPath:full error:nil]
                                         sortedArrayUsingSelector:@selector(compare:)] ?: @[];
        NSString *mapLeaf = nil;
        for (NSString *leaf in children) {
            if ([leaf hasPrefix:@"params_map_v4_"] && [leaf hasSuffix:@".txt"]) { mapLeaf = leaf; break; }
        }
        if (!mapLeaf) continue;
        NSString *idxRel = [dirRel stringByAppendingPathComponent:@"latest.idx"];
        NSData *idx = [self readRoot:root relative:idxRel maxSize:64 optional:YES error:NULL];
        NSString *rev = idx.length ? msgTrim([[NSString alloc] initWithData:idx encoding:NSUTF8StringEncoding] ?: @"") : @"";
        if (!msgAllDigits(rev) || rev.length > 9) continue;
        NSString *tableRel = [dirRel stringByAppendingPathComponent:[rev stringByAppendingString:@".mctable"]];
        if (![self safePathUnderRoot:root relative:tableRel directory:NO allowMissing:NO error:NULL]) continue;
        [out addObject:@{@"data": name, @"rev": rev, @"idx": idxRel,
                         @"map": [dirRel stringByAppendingPathComponent:mapLeaf], @"table": tableRel}];
    }
    return [out copy];
}

/// 管理组（含目标值）在当前映射里的 bool 槽位表：@{@(slot): @(目标值)}。
+ (NSDictionary<NSNumber *, NSNumber *> *)slotTargetsForMap:(NSDictionary<NSString *, NSNumber *> *)map
                                                     groups:(NSArray<NSDictionary *> *)groups {
    NSMutableDictionary<NSNumber *, NSNumber *> *result = [NSMutableDictionary dictionary];
    for (NSDictionary *spec in groups) {
        NSNumber *gid = spec[@"id"];
        NSDictionary *params = spec[@"params"];
        NSDictionary *targets = spec[@"targets"];
        for (NSNumber *pid in params) {
            NSNumber *slot = map[[NSString stringWithFormat:@"%@:%@", gid, pid]];
            if (!slot) continue;
            NSNumber *target = targets[pid];
            result[slot] = @([target isKindOfClass:NSNumber.class] ? target.boolValue : YES);
        }
    }
    return [result copy];
}

/// 定位 mctable 容器内 bool 向量（flatbuffer field 1）。offset/length 为整文件偏移。
+ (BOOL)boolVectorOfTable:(NSData *)table offset:(NSUInteger *)outOffset length:(NSUInteger *)outLength {
    if (![table isKindOfClass:NSData.class] || table.length < 20) return NO;
    const uint8_t *b = table.bytes;
    if (b[0] != 0x3c || b[1] != 0xf1 || b[2] != 0x01 || b[3] != 0x08) return NO;
    uint32_t total = msgLE32(b + 4);
    if (total < 20 || (NSUInteger)total > table.length) return NO;
    NSUInteger bodyStart = 8;
    NSUInteger bodyLen = (NSUInteger)total - 10;
    if (bodyStart + bodyLen > table.length) return NO;
    const uint8_t *body = b + bodyStart;
    uint32_t root = msgLE32(body);
    if ((NSUInteger)root + 8 > bodyLen) return NO;
    int32_t vtRel = (int32_t)msgLE32(body + root);
    if (vtRel <= 0 || (NSUInteger)vtRel > root) return NO;
    NSUInteger vt = (NSUInteger)root - (NSUInteger)vtRel;
    if (vt + 8 > bodyLen) return NO;
    uint16_t vlen = msgLE16(body + vt);
    if (vlen < 8 || vt + vlen > bodyLen) return NO;
    uint16_t fieldOffset = msgLE16(body + vt + 6);
    if (!fieldOffset) return NO;
    NSUInteger fieldPos = (NSUInteger)root + fieldOffset;
    if (fieldPos + 4 > bodyLen) return NO;
    uint32_t vecRel = msgLE32(body + fieldPos);
    if (!vecRel || fieldPos + (NSUInteger)vecRel + 4 > bodyLen) return NO;
    NSUInteger vecPos = fieldPos + (NSUInteger)vecRel;
    uint32_t vecLen = msgLE32(body + vecPos);
    NSUInteger dataStart = vecPos + 4;
    if (dataStart + (NSUInteger)vecLen > bodyLen) return NO;
    if (outOffset) *outOffset = bodyStart + dataStart;
    if (outLength) *outLength = (NSUInteger)vecLen;
    return YES;
}

/// 把槽位目标值写入 bool 向量（只改 bit7，不动 flatbuffer 结构）。返回值表示解析成功。
+ (BOOL)applyBoolTargets:(NSDictionary<NSNumber *, NSNumber *> *)targets
             toTableData:(NSMutableData *)table
                 changed:(NSMutableArray<NSString *> *)changed
               satisfied:(NSMutableArray<NSString *> *)satisfied
                   error:(NSError **)error {
    NSUInteger offset = 0, length = 0;
    if (![self boolVectorOfTable:table offset:&offset length:&length]) {
        msgSetError(error, @"Messenger 主表结构无法解析，未修改。");
        return NO;
    }
    uint8_t *bytes = table.mutableBytes;
    NSArray<NSNumber *> *slots = [targets.allKeys sortedArrayUsingSelector:@selector(compare:)];
    for (NSNumber *slotKey in slots) {
        NSUInteger slot = slotKey.unsignedIntegerValue;
        if (slot >= length) continue;
        BOOL want = targets[slotKey].boolValue;
        BOOL current = (bytes[offset + slot] & 0x80) != 0;
        if (current == want) {
            [satisfied addObject:slotKey.stringValue];
            continue;
        }
        if (want) bytes[offset + slot] = (uint8_t)(bytes[offset + slot] | 0x80);
        else bytes[offset + slot] = (uint8_t)(bytes[offset + slot] & (uint8_t)~0x80);
        [changed addObject:slotKey.stringValue];
    }
    return YES;
}

/// 只读检查当前主表中管理参数与目标的符合情况，写入日志。
+ (void)logTableStateForRoot:(NSString *)root groups:(NSArray<NSDictionary *> *)groups log:(NSMutableString *)log {
    NSArray<NSDictionary *> *entries = [self tableEntriesForRoot:root];
    NSMutableArray<NSString *> *notes = [NSMutableArray array];
    for (NSDictionary *entry in entries) {
        NSData *mapData = [self readRoot:root relative:entry[@"map"] maxSize:16 * 1024 * 1024 optional:YES error:NULL];
        NSDictionary<NSString *, NSNumber *> *boolMap = mapData ? [self boolSlotsInV4Map:mapData] : nil;
        if (!boolMap) continue;
        NSDictionary<NSNumber *, NSNumber *> *slotTargets = [self slotTargetsForMap:boolMap groups:groups];
        if (!slotTargets.count) continue;
        NSData *table = [self readRoot:root relative:entry[@"table"] maxSize:8 * 1024 * 1024 optional:YES error:NULL];
        if (!table) continue;
        NSUInteger offset = 0, length = 0;
        if (![self boolVectorOfTable:table offset:&offset length:&length]) {
            [notes addObject:[NSString stringWithFormat:@"%@ 主表结构无法解析", entry[@"data"]]];
            continue;
        }
        const uint8_t *bytes = table.bytes;
        NSUInteger match = 0, total = 0;
        for (NSNumber *slotKey in [slotTargets.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            NSUInteger slot = slotKey.unsignedIntegerValue;
            if (slot >= length) continue;
            total++;
            BOOL value = (bytes[offset + slot] & 0x80) != 0;
            BOOL want = slotTargets[slotKey].boolValue;
            if (value == want) match++;
        }
        NSString *tableLeaf = [(NSString *)entry[@"table"] lastPathComponent];
        [notes addObject:[NSString stringWithFormat:@"%@ %@（%lu/%lu 槽位符合目标）", entry[@"data"],
                          tableLeaf, (unsigned long)match, (unsigned long)total]];
    }
    [log appendFormat:@"主表状态：%@\n", notes.count ? [notes componentsJoinedByString:@"；"] : @"未找到可管理的主表"];
}

/// 覆盖文件候选位置：mobileconfig 根目录（旧版全账号路径）与每个数字账号目录下的 mc_overrides.json。
+ (NSArray<NSString *> *)overrideRelativesForRoot:(NSString *)root {
    NSMutableArray<NSString *> *result = [NSMutableArray arrayWithObject:kMsgOverrideRelative];
    NSString *base = [self safePathUnderRoot:root relative:kMsgRelative directory:YES allowMissing:NO error:NULL];
    if (!base) return result;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *entries = [[fm contentsOfDirectoryAtPath:base error:nil]
                                     sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *name in entries) {
        if (![name hasSuffix:@".data"] || name.length <= 5) continue;
        NSString *stem = [name substringToIndex:name.length - 5];
        BOOL digits = YES;
        for (NSUInteger i = 0; i < stem.length; i++) {
            unichar c = [stem characterAtIndex:i];
            if (c < '0' || c > '9') { digits = NO; break; }
        }
        if (!digits) continue;
        struct stat info;
        NSString *full = [base stringByAppendingPathComponent:name];
        if (lstat(full.fileSystemRepresentation, &info) != 0 || S_ISLNK(info.st_mode) || !S_ISDIR(info.st_mode)) continue;
        NSString *relative = [NSString stringWithFormat:@"%@/%@/mc_overrides.json", kMsgRelative, name];
        if ([self safePathUnderRoot:root relative:relative directory:NO allowMissing:YES error:NULL]) {
            [result addObject:relative];
        }
    }
    return [result copy];
}

+ (nullable NSDictionary<NSString *, ZBMessengerOverrides *> *)loadStatesRoot:(NSString *)root
                                                                   relatives:(NSArray<NSString *> *)relatives
                                                                      groups:(NSArray<NSDictionary *> *)groups
                                                                       error:(NSError **)error {
    NSMutableDictionary<NSString *, ZBMessengerOverrides *> *states = [NSMutableDictionary dictionary];
    for (NSString *relative in relatives) {
        NSError *readError = nil;
        NSData *data = [self readRoot:root relative:relative maxSize:16 * 1024 * 1024 optional:YES error:&readError];
        if (readError) {
            if (error) *error = readError;
            return nil;
        }
        ZBMessengerOverrides *overrides = [[ZBMessengerOverrides alloc] initWithData:data groups:groups error:error];
        if (!overrides) return nil;
        states[relative] = overrides;
    }
    return [states copy];
}

+ (NSString *)baselineURLForRoot:(NSString *)root {
    return [[ZBBackupDir(@"Messenger") stringByAppendingPathComponent:@"OriginalOverrides"]
            stringByAppendingPathComponent:[root.lastPathComponent stringByAppendingString:@".plist"]];
}

/// 读取基线文件：format 1（仅根覆盖）转换为统一的 targets 记录；format 2 按覆盖文件路径区分。
+ (nullable NSDictionary *)loadBaselineFileForRoot:(NSString *)root error:(NSError **)error {
    NSString *url = [self baselineURLForRoot:root];
    NSData *raw = [NSData dataWithContentsOfFile:url];
    if (!raw.length) {
        msgSetError(error, @"没有可用的 Messenger 本地覆盖备份。");
        return nil;
    }
    id parsed = [NSPropertyListSerialization propertyListWithData:raw options:0 format:NULL error:error];
    if (![parsed isKindOfClass:NSDictionary.class]) {
        msgSetError(error, @"没有可用的 Messenger 本地覆盖备份。");
        return nil;
    }
    NSDictionary *value = parsed;
    if (![value[@"format"] isKindOfClass:NSNumber.class] ||
        ![value[@"container"] isEqual:root.lastPathComponent]) {
        msgSetError(error, @"没有可用的 Messenger 本地覆盖备份。");
        return nil;
    }
    NSInteger format = [value[@"format"] integerValue];
    if (format == 1) {
        BOOL existed = [value[@"existed"] isKindOfClass:NSNumber.class] && [value[@"existed"] boolValue];
        NSData *data = value[@"data"];
        if (![value[@"existed"] isKindOfClass:NSNumber.class] ||
            (data && ![data isKindOfClass:NSData.class]) || existed != (data != nil)) {
            msgSetError(error, @"Messenger 本地覆盖备份不完整。");
            return nil;
        }
        NSMutableDictionary *record = [NSMutableDictionary dictionaryWithDictionary:@{@"existed": @(existed)}];
        if (data) record[@"data"] = data;
        return @{@"format": @3, @"legacy": @YES, @"targets": @{kMsgOverrideRelative: [record copy]}, @"tables": @{}};
    }
    if (format != 2 && format != 3) {
        msgSetError(error, @"没有可用的 Messenger 本地覆盖备份。");
        return nil;
    }
    id targets = value[@"targets"];
    if (![targets isKindOfClass:NSDictionary.class]) {
        msgSetError(error, @"Messenger 本地覆盖备份不完整。");
        return nil;
    }
    for (id key in (NSDictionary *)targets) {
        id record = ((NSDictionary *)targets)[key];
        if (![key isKindOfClass:NSString.class] || ![record isKindOfClass:NSDictionary.class]) {
            msgSetError(error, @"Messenger 本地覆盖备份不完整。");
            return nil;
        }
        BOOL existed = [record[@"existed"] isKindOfClass:NSNumber.class] && [record[@"existed"] boolValue];
        NSData *data = record[@"data"];
        if (![record[@"existed"] isKindOfClass:NSNumber.class] ||
            (data && ![data isKindOfClass:NSData.class]) || existed != (data != nil)) {
            msgSetError(error, @"Messenger 本地覆盖备份不完整。");
            return nil;
        }
    }
    NSMutableDictionary *tables = [NSMutableDictionary dictionary];
    if (format == 3) {
        id rawTables = value[@"tables"];
        if (![rawTables isKindOfClass:NSDictionary.class]) {
            msgSetError(error, @"Messenger 本地覆盖备份不完整。");
            return nil;
        }
        for (id key in (NSDictionary *)rawTables) {
            id record = ((NSDictionary *)rawTables)[key];
            if (![key isKindOfClass:NSString.class] || ![record isKindOfClass:NSDictionary.class]) {
                msgSetError(error, @"Messenger 本地覆盖备份不完整。");
                return nil;
            }
            NSData *data = record[@"data"];
            id slots = record[@"slots"];
            if (![data isKindOfClass:NSData.class] || !data.length || ![slots isKindOfClass:NSDictionary.class]) {
                msgSetError(error, @"Messenger 本地覆盖备份不完整。");
                return nil;
            }
            for (id slotKey in (NSDictionary *)slots) {
                if (![slotKey isKindOfClass:NSString.class] || ![slots[slotKey] isKindOfClass:NSNumber.class]) {
                    msgSetError(error, @"Messenger 本地覆盖备份不完整。");
                    return nil;
                }
            }
            tables[key] = record;
        }
    }
    return @{@"format": @3, @"legacy": @NO, @"targets": [(NSDictionary *)targets copy], @"tables": [tables copy]};
}

+ (nullable ZBMessengerOverrides *)baselineOverridesFromRecord:(nullable NSDictionary *)record
                                                         groups:(NSArray<NSDictionary *> *)groups
                                                          error:(NSError **)error {
    NSData *data = nil;
    if (record) {
        BOOL existed = [record[@"existed"] isKindOfClass:NSNumber.class] && [record[@"existed"] boolValue];
        id raw = record[@"data"];
        if (raw && ![raw isKindOfClass:NSData.class]) {
            msgSetError(error, @"Messenger 本地覆盖备份不完整。");
            return nil;
        }
        if (existed != (raw != nil)) {
            msgSetError(error, @"Messenger 本地覆盖备份不完整。");
            return nil;
        }
        data = raw;
    }
    NSError *overrideError = nil;
    ZBMessengerOverrides *overrides = [[ZBMessengerOverrides alloc] initWithData:data groups:groups error:&overrideError];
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

/// 冻结/解冻目录下的主表与 latest.idx。
+ (void)setFrozenEntry:(NSDictionary *)entry root:(NSString *)root frozen:(BOOL)frozen {
    NSString *tablePath = [self safePathUnderRoot:root relative:entry[@"table"] directory:NO
                                     allowMissing:NO error:NULL];
    if (tablePath) msgSetFileFrozen(tablePath, frozen);
    NSString *idxPath = [self safePathUnderRoot:root relative:entry[@"idx"] directory:NO
                                   allowMissing:YES error:NULL];
    if (idxPath) msgSetFileFrozen(idxPath, frozen);
}

+ (nullable NSDictionary *)baselineTableRecordForDir:(NSString *)dataDir tables:(NSDictionary *)tables {
    NSString *prefix = [NSString stringWithFormat:@"%@/%@/", kMsgRelative, dataDir];
    for (id key in tables) {
        if (![key isKindOfClass:NSString.class]) continue;
        if ([key hasPrefix:prefix] && [tables[key] isKindOfClass:NSDictionary.class]) return tables[key];
    }
    return nil;
}

+ (nullable NSString *)changeContainer:(NSString *)container restore:(BOOL)restore enabled:(BOOL)enabled
                                    log:(NSMutableString *)log error:(NSError **)error {
    __block NSString *resultMessage = nil;
    NSError *opError = nil;
    id ok = [self accessContainer:container log:log error:&opError block:^id _Nullable(NSString *root, NSError **err) {
        NSArray<NSDictionary *> *groups = [self managedGroupsForRoot:root log:log];
        NSArray<NSString *> *relatives = [self overrideRelativesForRoot:root];
        [log appendFormat:@"覆盖文件位置（%lu）：%@\n", (unsigned long)relatives.count,
         [relatives componentsJoinedByString:@", "]];
        NSDictionary<NSString *, ZBMessengerOverrides *> *states =
            [self loadStatesRoot:root relatives:relatives groups:groups error:err];
        if (!states) return nil;
        NSString *originalPath = [self baselineURLForRoot:root];
        BOOL hasBaselineFile = ZBFileExists(originalPath);
        NSDictionary *baselineInfo = nil;
        if (hasBaselineFile) {
            baselineInfo = [self loadBaselineFileForRoot:root error:err];
            if (!baselineInfo) return nil;
        }
        NSMutableDictionary<NSString *, id> *replacements = [NSMutableDictionary dictionary];
        NSMutableArray<NSString *> *changedOverrides = [NSMutableArray array];
        for (NSString *relative in relatives) {
            ZBMessengerOverrides *overrides = states[relative];
            NSData *replacement = nil;
            if (restore) {
                if (!baselineInfo) {
                    if (err) *err = msgError(@"没有可用的 Messenger 本地覆盖备份。");
                    return nil;
                }
                NSDictionary *record = baselineInfo[@"targets"][relative] ?: @{@"existed": @NO};
                ZBMessengerOverrides *baseline = [self baselineOverridesFromRecord:record groups:groups error:err];
                if (!baseline) return nil;
                replacement = [overrides restoring:baseline error:err];
                if (err && *err) return nil;
            } else {
                replacement = [overrides setting:enabled error:err];
                if (!replacement && err && *err) return nil;
            }
            BOOL same = replacement == nil ? overrides.data == nil : msgSameData(replacement, overrides.data);
            replacements[relative] = replacement ?: NSNull.null;
            if (!same) [changedOverrides addObject:relative];
        }
        // 主表（mctable）：客户端实际读取的服务端配置缓存，直接改目标槽位的 bool 位。
        NSArray<NSDictionary *> *entries = [self tableEntriesForRoot:root];
        NSDictionary *baselineTables = baselineInfo[@"tables"] ?: @{};
        NSMutableArray<NSDictionary *> *tablePlans = [NSMutableArray array];
        for (NSDictionary *entry in entries) {
            NSString *tableRel = entry[@"table"];
            NSData *mapData = [self readRoot:root relative:entry[@"map"] maxSize:16 * 1024 * 1024 optional:YES error:NULL];
            NSDictionary<NSString *, NSNumber *> *boolMap = mapData ? [self boolSlotsInV4Map:mapData] : nil;
            if (!boolMap) continue;
            NSData *tableData = [self readRoot:root relative:tableRel maxSize:8 * 1024 * 1024 optional:YES error:NULL];
            if (!tableData) continue;
            if (restore) {
                NSDictionary *exact = baselineTables[tableRel];
                NSDictionary *record = [exact isKindOfClass:NSDictionary.class] ? exact
                    : [self baselineTableRecordForDir:entry[@"data"] tables:baselineTables];
                if (!record) continue;
                NSMutableData *work = nil;
                NSData *saved = record[@"data"];
                if (exact && [saved isKindOfClass:NSData.class] && saved.length &&
                    [self boolVectorOfTable:saved offset:NULL length:NULL]) {
                    work = [saved mutableCopy];
                } else {
                    work = [tableData mutableCopy];
                    NSUInteger offset = 0, length = 0;
                    if (![self boolVectorOfTable:work offset:&offset length:&length]) continue;
                    NSDictionary *slots = record[@"slots"];
                    uint8_t *bytes = work.mutableBytes;
                    for (id slotKey in slots) {
                        if (![slotKey isKindOfClass:NSString.class] || ![slots[slotKey] isKindOfClass:NSNumber.class]) continue;
                        NSUInteger slot = (NSUInteger)[slotKey longLongValue];
                        if (slot < length) bytes[offset + slot] = (uint8_t)[slots[slotKey] unsignedCharValue];
                    }
                }
                if (!msgSameData(work, tableData)) {
                    [tablePlans addObject:@{@"entry": entry, @"original": tableData, @"patched": [work copy], @"changed": @YES}];
                }
            } else {
                NSMutableDictionary<NSNumber *, NSNumber *> *slotTargets =
                    [[self slotTargetsForMap:boolMap groups:groups] mutableCopy];
                if (!slotTargets.count) continue;
                if (!enabled) {
                    for (NSNumber *slotKey in slotTargets.allKeys) slotTargets[slotKey] = @NO;
                }
                NSUInteger offset = 0, length = 0;
                if (![self boolVectorOfTable:tableData offset:&offset length:&length]) {
                    [log appendFormat:@"主表 %@ 结构无法解析，已跳过。\n", tableRel];
                    continue;
                }
                NSMutableData *work = [tableData mutableCopy];
                NSMutableArray<NSString *> *changedSlots = [NSMutableArray array];
                NSMutableArray<NSString *> *satisfied = [NSMutableArray array];
                if (![self applyBoolTargets:slotTargets toTableData:work changed:changedSlots satisfied:satisfied error:err]) return nil;
                NSMutableDictionary<NSString *, NSNumber *> *originalSlots = [NSMutableDictionary dictionary];
                const uint8_t *origBytes = tableData.bytes;
                for (NSNumber *slotKey in slotTargets) {
                    NSUInteger slot = slotKey.unsignedIntegerValue;
                    if (slot < length) originalSlots[slotKey.stringValue] = @(origBytes[offset + slot]);
                }
                [tablePlans addObject:@{@"entry": entry, @"original": tableData, @"patched": [work copy],
                                        @"changed": @(changedSlots.count > 0), @"changedSlots": [changedSlots copy],
                                        @"originalSlots": [originalSlots copy]}];
            }
        }
        NSMutableArray<NSDictionary *> *changedTables = [NSMutableArray array];
        for (NSDictionary *plan in tablePlans) {
            if ([plan[@"changed"] boolValue]) [changedTables addObject:plan];
        }
        BOOL overrideChanged = changedOverrides.count > 0;
        BOOL tableChanged = changedTables.count > 0;
        if (!overrideChanged && !tableChanged) {
            if (!restore) {
                // 目标状态已满足时仍把主表与索引冻结，避免下次同步把数值改回去。
                for (NSDictionary *plan in tablePlans) {
                    [self setFrozenEntry:plan[@"entry"] root:root frozen:YES];
                }
            }
            resultMessage = @"本地覆盖与主表已是目标状态，无需重复写入。";
            [log appendString:@"无需写入。\n"];
            return @YES;
        }
        NSString *history = [[ZBBackupDir(@"Messenger") stringByAppendingPathComponent:@"History"]
                             stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        if (![[NSFileManager defaultManager] createDirectoryAtPath:history withIntermediateDirectories:YES
                                       attributes:nil error:err]) return nil;
        for (NSString *relative in changedOverrides) {
            NSData *originalData = states[relative].data;
            if (!originalData) continue;
            NSString *fileName = [relative stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
            if (![originalData writeToURL:[NSURL fileURLWithPath:[history stringByAppendingPathComponent:fileName]]
                               options:NSDataWritingAtomic error:err]) return nil;
        }
        NSMutableArray<NSString *> *changedTableRels = [NSMutableArray array];
        for (NSDictionary *plan in changedTables) {
            NSData *originalData = plan[@"original"];
            NSString *fileName = [plan[@"entry"][@"table"] stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
            if (![originalData writeToURL:[NSURL fileURLWithPath:[history stringByAppendingPathComponent:fileName]]
                               options:NSDataWritingAtomic error:err]) return nil;
            [changedTableRels addObject:plan[@"entry"][@"table"]];
        }
        NSDictionary *operationRecord = @{@"container": root, @"targets": [changedOverrides copy],
                                          @"tables": [changedTableRels copy]};
        if (![self savePlist:operationRecord
                       toURL:[NSURL fileURLWithPath:[history stringByAppendingPathComponent:@"operation.plist"]]
                       error:err]) return nil;
        // 写前重新读取，确认配置未在操作期间变化。
        if (changedOverrides.count) {
            NSDictionary<NSString *, ZBMessengerOverrides *> *current =
                [self loadStatesRoot:root relatives:changedOverrides groups:groups error:err];
            if (!current) return nil;
            for (NSString *relative in changedOverrides) {
                if (!msgSameData(current[relative].data, states[relative].data)) {
                    if (err) *err = msgError(@"Messenger 配置刚刚发生变化，请完全退出 Messenger 后刷新重试。");
                    return nil;
                }
            }
        }
        for (NSDictionary *plan in changedTables) {
            NSData *currentTable = [self readRoot:root relative:plan[@"entry"][@"table"] maxSize:8 * 1024 * 1024
                                         optional:YES error:NULL];
            if (!msgSameData(currentTable, plan[@"original"])) {
                if (err) *err = msgError(@"Messenger 主表刚刚发生变化，请完全退出 Messenger 后刷新重试。");
                return nil;
            }
        }
        if (!restore) {
            NSMutableDictionary *targets = [NSMutableDictionary dictionary];
            id savedTargets = baselineInfo[@"targets"];
            if ([savedTargets isKindOfClass:NSDictionary.class]) [targets addEntriesFromDictionary:savedTargets];
            BOOL added = NO;
            for (NSString *relative in relatives) {
                if (targets[relative]) continue;
                NSMutableDictionary *record = [@{@"existed": @(states[relative].data != nil)} mutableCopy];
                if (states[relative].data) record[@"data"] = states[relative].data;
                targets[relative] = [record copy];
                added = YES;
            }
            NSMutableDictionary *tables = [NSMutableDictionary dictionary];
            id savedTables = baselineInfo[@"tables"];
            if ([savedTables isKindOfClass:NSDictionary.class]) [tables addEntriesFromDictionary:savedTables];
            BOOL tableAdded = NO;
            for (NSDictionary *plan in changedTables) {
                NSDictionary *entry = plan[@"entry"];
                NSString *tableRel = entry[@"table"];
                if (tables[tableRel]) continue;
                NSDictionary *originalSlots = plan[@"originalSlots"];
                if (!originalSlots.count) continue;
                tables[tableRel] = @{@"table": tableRel, @"data": plan[@"original"], @"slots": originalSlots};
                tableAdded = YES;
            }
            BOOL needsSave = !hasBaselineFile || [baselineInfo[@"legacy"] boolValue] || added || tableAdded;
            if (needsSave) {
                NSDictionary *plist = @{@"format": @3, @"container": root.lastPathComponent,
                                        @"targets": [targets copy], @"tables": [tables copy]};
                if (![self savePlist:plist toURL:[NSURL fileURLWithPath:originalPath] error:err]) return nil;
            }
        }
        NSMutableDictionary<NSString *, NSDictionary *> *attributes = [NSMutableDictionary dictionary];
        NSError *opFailure = nil;
        BOOL wroteAll = YES;
        for (NSString *relative in changedOverrides) {
            NSString *target = [self safePathUnderRoot:root relative:relative
                                             directory:NO allowMissing:YES error:err];
            if (!target) return nil;
            NSDictionary *attrs = @{};
            if (states[relative].data) {
                NSError *attrError = nil;
                NSDictionary *found = [[NSFileManager defaultManager] attributesOfItemAtPath:target error:&attrError];
                if (!found) {
                    if (err) *err = attrError;
                    return nil;
                }
                attrs = found;
            }
            attributes[relative] = attrs;
            id rep = replacements[relative];
            NSData *data = [rep isKindOfClass:NSData.class] ? rep : nil;
            if (![self writeOverride:data target:target attributes:attrs error:&opFailure]) {
                wroteAll = NO;
                break;
            }
        }
        if (wroteAll) {
            for (NSString *relative in changedOverrides) {
                NSError *verifyError = nil;
                NSData *readback = [self readRoot:root relative:relative maxSize:16 * 1024 * 1024
                                         optional:YES error:&verifyError];
                id rep = replacements[relative];
                NSData *expected = [rep isKindOfClass:NSData.class] ? rep : nil;
                if (!msgSameData(readback, expected)) {
                    wroteAll = NO;
                    opFailure = verifyError ?: msgError(@"Messenger 写后回读不一致。");
                    break;
                }
            }
        }
        for (NSDictionary *plan in changedTables) {
            if (!wroteAll) break;
            NSDictionary *entry = plan[@"entry"];
            NSString *target = [self safePathUnderRoot:root relative:entry[@"table"] directory:NO
                                           allowMissing:NO error:err];
            if (!target) { wroteAll = NO; opFailure = err && *err ? *err : msgError(@"Messenger 主表路径无效。"); break; }
            NSError *attrError = nil;
            NSDictionary *found = [[NSFileManager defaultManager] attributesOfItemAtPath:target error:&attrError];
            if (found) attributes[entry[@"table"]] = found;
            msgSetFileFrozen(target, NO);
            NSString *idxPath = [self safePathUnderRoot:root relative:entry[@"idx"] directory:NO
                                           allowMissing:YES error:NULL];
            if (idxPath) msgSetFileFrozen(idxPath, NO);
            NSData *patched = plan[@"patched"];
            if (![patched writeToFile:target options:NSDataWritingAtomic error:&opFailure]) { wroteAll = NO; break; }
            [self preserveAttributes:attributes[entry[@"table"]] ?: @{} atPath:target error:NULL];
            NSData *readback = [self readRoot:root relative:entry[@"table"] maxSize:8 * 1024 * 1024
                                     optional:YES error:NULL];
            if (!msgSameData(readback, patched)) {
                wroteAll = NO;
                opFailure = msgError(@"Messenger 主表写后回读不一致。");
                break;
            }
        }
        if (!wroteAll) {
            NSString *cause = opFailure.localizedDescription ?: @"Messenger 写入失败。";
            BOOL rollbackOK = YES;
            for (NSString *relative in changedOverrides) {
                NSData *original = states[relative].data;
                NSData *readback = [self readRoot:root relative:relative maxSize:16 * 1024 * 1024
                                         optional:YES error:nil];
                if (msgSameData(readback, original)) continue;
                NSString *target = [self safePathUnderRoot:root relative:relative
                                                 directory:NO allowMissing:YES error:nil];
                NSError *rbError = nil;
                NSDictionary *attrs = attributes[relative] ?: @{};
                if (!target || ![self writeOverride:original target:target attributes:attrs error:&rbError]) {
                    rollbackOK = NO;
                    break;
                }
                NSData *after = [self readRoot:root relative:relative maxSize:16 * 1024 * 1024
                                       optional:YES error:nil];
                if (!msgSameData(after, original)) { rollbackOK = NO; break; }
            }
            for (NSDictionary *plan in changedTables) {
                if (!rollbackOK) break;
                NSDictionary *entry = plan[@"entry"];
                NSString *target = [self safePathUnderRoot:root relative:entry[@"table"] directory:NO
                                               allowMissing:NO error:nil];
                if (!target) { rollbackOK = NO; break; }
                NSData *readback = [self readRoot:root relative:entry[@"table"] maxSize:8 * 1024 * 1024
                                         optional:YES error:nil];
                if (msgSameData(readback, plan[@"original"])) continue;
                msgSetFileFrozen(target, NO);
                NSString *idxPath = [self safePathUnderRoot:root relative:entry[@"idx"] directory:NO
                                               allowMissing:YES error:NULL];
                if (idxPath) msgSetFileFrozen(idxPath, NO);
                if (![plan[@"original"] writeToFile:target options:NSDataWritingAtomic error:nil]) { rollbackOK = NO; break; }
                NSData *after = [self readRoot:root relative:entry[@"table"] maxSize:8 * 1024 * 1024
                                       optional:YES error:nil];
                if (!msgSameData(after, plan[@"original"])) { rollbackOK = NO; break; }
            }
            if (err) {
                *err = rollbackOK
                    ? msgError([@"Messenger 操作未完成，已保留备份。" stringByAppendingString:cause])
                    : msgError([NSString stringWithFormat:@"Messenger 写入失败且回滚未完成，原文件位于 %@。%@", history, cause]);
            }
            return nil;
        }
        // 成功：开启时冻结主表与索引，避免客户端同步覆盖补丁；恢复后解冻。
        if (!restore && enabled) {
            for (NSDictionary *plan in tablePlans) [self setFrozenEntry:plan[@"entry"] root:root frozen:YES];
        } else if (restore) {
            for (NSDictionary *entry in entries) [self setFrozenEntry:entry root:root frozen:NO];
        }
        if (changedOverrides.count) {
            [log appendFormat:@"已写入覆盖文件：%@\n", [changedOverrides componentsJoinedByString:@", "]];
        }
        if (changedTableRels.count) {
            [log appendFormat:@"已写入主表：%@\n", [changedTableRels componentsJoinedByString:@", "]];
        }
        if (restore) {
            resultMessage = @"已恢复首次操作前的底栏覆盖与主表数值，其他灰度保持当前值，请重新打开 Messenger。";
        } else if (enabled) {
            NSUInteger paramCount = 0;
            for (NSDictionary *group in groups) paramCount += [group[@"params"] count];
            resultMessage = [NSString stringWithFormat:
                @"已写入本地覆盖（%lu 个文件）并同步主表数值（%lu 个主表、%lu 个参数；%lu 个实验组）：已启用悬浮底栏视觉特效视图并解除光栅化限制，请从后台完全退出 Messenger 后重新打开。",
                (unsigned long)changedOverrides.count, (unsigned long)changedTables.count,
                (unsigned long)paramCount, (unsigned long)groups.count];
        } else {
            resultMessage = @"已写入关闭覆盖并还原主表数值，请重新打开 Messenger。";
        }
        return @YES;
    }];
    if (!ok) {
        if (error) *error = opError ?: msgError(@"Messenger 操作失败");
        return nil;
    }
    [log appendFormat:@"%@\n", resultMessage];
    return resultMessage;
}

+ (ZBResult *)inspectWithLog:(NSMutableString *)log {
    [log appendString:@"正在检查 Messenger 共享配置（只读）…\n"];
    NSError *error = nil;
    NSString *container = [self discoverWithLog:log error:&error];
    if (!container) return ZBRes(NO, error.localizedDescription, log, nil);
    [log appendFormat:@"共享容器：%@\n", container];
    NSError *opError = nil;
    id state = [self accessContainer:container log:log error:&opError block:^id _Nullable(NSString *root, NSError **err) {
        NSArray<NSDictionary *> *groups = [self managedGroupsForRoot:root log:log];
        NSArray<NSString *> *relatives = [self overrideRelativesForRoot:root];
        NSDictionary<NSString *, ZBMessengerOverrides *> *states =
            [self loadStatesRoot:root relatives:relatives groups:groups error:err];
        if (!states) return nil;
        BOOL canRestore = ZBFileExists([self baselineURLForRoot:root]) &&
                          [self loadBaselineFileForRoot:root error:nil] != nil;
        BOOL allEnabled = YES;
        NSInteger valueCount = 0;
        NSMutableArray<NSString *> *fileNotes = [NSMutableArray array];
        for (NSString *relative in relatives) {
            ZBMessengerOverrides *overrides = states[relative];
            valueCount += overrides.managedValueCount;
            if (!overrides.enabled) allEnabled = NO;
            NSArray<NSString *> *parts = [relative componentsSeparatedByString:@"/"];
            NSString *shortName = parts.count >= 3
                ? [NSString stringWithFormat:@"%@/%@", parts[parts.count - 2], relative.lastPathComponent]
                : relative.lastPathComponent;
            [fileNotes addObject:[NSString stringWithFormat:@"%@(%@)", shortName, overrides.status ?: @""]];
        }
        [self logTableStateForRoot:root groups:groups log:log];
        NSString *status = allEnabled ? @"已设置底栏与液态玻璃灰度覆盖"
            : (valueCount == 0 ? @"未设置本地覆盖，跟随 Messenger 灰度" : @"已有部分底栏覆盖");
        NSMutableArray<NSString *> *managed = [NSMutableArray array];
        for (NSDictionary *group in groups) {
            NSDictionary<NSNumber *, NSString *> *pm = group[@"params"];
            NSMutableArray<NSString *> *entries = [NSMutableArray array];
            for (NSNumber *pid in [pm.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
                [entries addObject:[NSString stringWithFormat:@"%@:%@", pid, pm[pid]]];
            }
            [managed addObject:[NSString stringWithFormat:@"%@:%@ → %@", group[@"id"], group[@"name"],
                                [entries componentsJoinedByString:@", "]]];
        }
        return @{@"container": root, @"enabled": @(allEnabled),
                 @"status": status, @"canRestore": @(canRestore),
                 @"managed": [managed componentsJoinedByString:@", "],
                 @"files": [fileNotes componentsJoinedByString:@", "]};
    }];
    if (!state) return ZBRes(NO, opError.localizedDescription ?: @"Messenger 检查失败", log, nil);
    BOOL enabled = [state[@"enabled"] boolValue];
    [log appendFormat:@"覆盖文件：%@\n底栏覆盖：%@；原始备份：%@\n管理组：%@\n", state[@"files"],
     state[@"status"], [state[@"canRestore"] boolValue] ? @"有" : @"无", state[@"managed"] ?: @""];
    return ZBRes(YES, enabled ? @"Messenger 底栏覆盖已开启" : @"Messenger 底栏覆盖未开启", log, @{
        @"enabled": @(enabled), @"container": state[@"container"], @"status": state[@"status"] ?: @"",
        @"canRestore": state[@"canRestore"] ?: @NO
    });
}

+ (ZBResult *)setEnabled:(BOOL)enabled log:(NSMutableString *)log {
    [log appendString:enabled ? @"正在写入 Messenger 底栏与液态玻璃灰度覆盖…\n" : @"正在写入 Messenger 关闭覆盖…\n"];
    NSError *error = nil;
    NSString *container = [self discoverWithLog:log error:&error];
    if (!container) return ZBRes(NO, error.localizedDescription, log, @{@"enabled": @NO});
    [log appendFormat:@"共享容器：%@\n", container];
    NSString *message = [self changeContainer:container restore:NO enabled:enabled log:log error:&error];
    if (!message) return ZBRes(NO, error.localizedDescription, log, @{@"enabled": @NO});
    ZBResult *check = [self inspectWithLog:log];
    if (check.ok) return ZBRes(YES, message, log, check.info);
    return ZBRes(YES, [message stringByAppendingFormat:@"\n配置已写入，但重新检测失败：%@", check.message],
                 log, @{@"enabled": @(enabled)});
}

+ (ZBResult *)restoreLog:(NSMutableString *)log {
    [log appendString:@"正在恢复 Messenger 原始底栏覆盖…\n"];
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
