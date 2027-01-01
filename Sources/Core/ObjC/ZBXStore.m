//
//  ZBXStore.m
//  直板也要玻璃 —— X（Twitter）液态玻璃
//
//  写入模型移植自 GlassAssistant 2.1.0（build 36，ssdsl0126，GPL-3.0-or-later）的
//  Sources/XGlassStore.m / XFeatureArchive.m：
//    * 按账号改写 Documents/com.twitter.TFSFeatureSwitches.config/app.featureswitches.4.<accountID>
//      的 overrideConfig.values：七项布尔灰度（主开关、快捷发帖、缩放、滚动、jetfuel、
//      两项官方高光入口条件）与兼容字符串 dummy_test1；
//    * 当前登录账号同步 Library/Preferences/com.atebits.Tweetie2.plist 的
//      T1LiquidGlassRedesignPersistedGate 与 LiquidGlassTabBarHighlightsEnabled；
//    * 官方高光入口默认开放、Highlight selected tab 默认关闭，用户可在 X 外观设置中开启；
//    * 备份到本 App Documents/Backups/X（OriginalSettings 按字段基线 + History 操作快照），
//      写前并发校验、写后回读，第二文件写入失败自动回滚。
//

#import "ZBStores.h"
#import "ZBBackend.h"
#import "ZBXFeatureArchive.h"
#import <CoreFoundation/CoreFoundation.h>
#import <sys/stat.h>
#import <TargetConditionals.h>

static NSString *const kXBundle = @"com.atebits.Tweetie2";
static NSString *const kXArchiveDirectory = @"Documents/com.twitter.TFSFeatureSwitches.config";
static NSString *const kXArchivePrefix = @"app.featureswitches.4.";
static NSString *const kXPreferencesRelative = @"Library/Preferences/com.atebits.Tweetie2.plist";
static NSString *const kXGateKey = @"T1LiquidGlassRedesignPersistedGate";
static NSString *const kXHighlightsPreferenceKey = @"LiquidGlassTabBarHighlightsEnabled";

static BOOL ZBXPreferenceBool(id value) {
    return value && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
}
static NSError *ZBXError(NSString *message) {
    return [NSError errorWithDomain:@"XGlass" code:1 userInfo:@{NSLocalizedDescriptionKey: message ?: @"X 操作失败"}];
}
static BOOL ZBXSetError(NSError **error, NSString *message) {
    if (error) *error = ZBXError(message);
    return NO;
}

#pragma mark - 路径与账号

static NSString *ZBXNormalizeContainer(NSString *path, NSError **error) {
    if (![path isKindOfClass:NSString.class] || !path.length) {
        ZBXSetError(error, @"X 数据容器路径无效");
        return nil;
    }
    if ([path hasSuffix:@"/"]) path = [path substringToIndex:path.length - 1];
    NSString *prefix = nil;
    for (NSString *candidate in @[@"/private/var/mobile/Containers/Data/Application/",
                                  @"/var/mobile/Containers/Data/Application/"]) {
        if ([path hasPrefix:candidate]) { prefix = candidate; break; }
    }
    if (!prefix) {
        ZBXSetError(error, @"X 数据容器路径无效");
        return nil;
    }
    NSString *uuid = [path substringFromIndex:prefix.length];
    if (uuid.length != 36 || ![[NSUUID alloc] initWithUUIDString:uuid]) {
        ZBXSetError(error, @"X 数据容器路径无效");
        return nil;
    }
    return path;
}
static NSString *ZBXIdentityRoot(NSString *root) {
    if (![root isKindOfClass:NSString.class] || !root.length) return nil;
    return [root hasPrefix:@"/private/var/"] ? [root substringFromIndex:8] : root;
}
static BOOL ZBXAccountValid(NSString *account) {
    if (![account isKindOfClass:NSString.class] || !account.length || account.length > 160 ||
        [account isEqual:@"."] || [account isEqual:@".."]) return NO;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-"];
    return [account rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound;
}
static NSString *ZBXArchiveRelative(NSString *account) {
    return [kXArchiveDirectory stringByAppendingPathComponent:[kXArchivePrefix stringByAppendingString:account]];
}
static NSString *ZBXFullPath(NSString *root, NSString *relative) {
    return [root stringByAppendingPathComponent:relative];
}

/// 校验相对路径各层均不是符号链接，目标文件/目录类型符合预期。
static BOOL ZBXSafePath(NSString *root, NSString *relative, BOOL directory, BOOL allowMissing, NSError **error) {
    NSArray<NSString *> *parts = [relative componentsSeparatedByString:@"/"];
    if ([parts containsObject:@".."] || [parts containsObject:@"."] || [parts containsObject:@""]) {
        ZBXSetError(error, @"X 文件路径无效。");
        return NO;
    }
    NSString *cursor = root;
    NSInteger lastIndex = (NSInteger)parts.count;
    for (NSInteger index = 0; index <= lastIndex; index++) {
        NSString *part = index == 0 ? @"" : parts[(NSUInteger)(index - 1)];
        if (part.length) cursor = [cursor stringByAppendingPathComponent:part];
        struct stat info;
        if (lstat(cursor.fileSystemRepresentation, &info) != 0) {
            if (allowMissing && index == lastIndex && errno == ENOENT) return YES;
            ZBXSetError(error, [NSString stringWithFormat:@"无法读取 X 路径 %@（系统错误 %d）。", part, errno]);
            return NO;
        }
        mode_t expected = (index == lastIndex && !directory) ? S_IFREG : S_IFDIR;
        if ((info.st_mode & S_IFMT) != expected) {
            ZBXSetError(error, @"X 路径包含符号链接或文件类型异常。");
            return NO;
        }
    }
    return YES;
}

static NSData *ZBXReadFile(NSString *root, NSString *relative, NSError **error) {
    if (!ZBXSafePath(root, relative, NO, NO, error)) return nil;
    NSString *path = ZBXFullPath(root, relative);
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) {
        ZBXSetError(error, @"X 文件无法读取。");
        return nil;
    }
    if (st.st_size < 0 || st.st_size > 16 * 1024 * 1024) {
        ZBXSetError(error, @"X 文件为空或过大。");
        return nil;
    }
    NSError *readError = nil;
    NSData *data = [NSData dataWithContentsOfFile:path options:0 error:&readError];
    if (!data && error) *error = readError ?: ZBXError(@"X 文件无法读取。");
    return data;
}

static BOOL ZBXWriteFile(NSData *data, NSString *path, NSError **error) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *attributes = [fm attributesOfItemAtPath:path error:error];
    if (!attributes || ![data writeToFile:path options:NSDataWritingAtomic error:error]) return NO;
    NSMutableDictionary *kept = [NSMutableDictionary dictionary];
    if (attributes[NSFilePosixPermissions]) kept[NSFilePosixPermissions] = attributes[NSFilePosixPermissions];
#if TARGET_OS_IPHONE
    if (attributes[NSFileProtectionKey]) kept[NSFileProtectionKey] = attributes[NSFileProtectionKey];
#endif
    if (kept.count && ![fm setAttributes:kept ofItemAtPath:path error:error]) return NO;
    NSData *readback = [NSData dataWithContentsOfFile:path];
    return readback && [readback isEqualToData:data];
}

static NSDictionary *ZBXReadPrefs(NSString *root, NSData **rawOut, NSPropertyListFormat *formatOut, NSError **error) {
    NSData *raw = ZBXReadFile(root, kXPreferencesRelative, error);
    if (!raw) return nil;
    NSPropertyListFormat format = NSPropertyListBinaryFormat_v1_0;
    id prefs = [NSPropertyListSerialization propertyListWithData:raw options:0 format:&format error:error];
    if (![prefs isKindOfClass:NSDictionary.class]) {
        if (error && !*error) ZBXSetError(error, @"X 偏好文件无法读取，请先登录并打开 X 一次");
        return nil;
    }
    if (rawOut) *rawOut = raw;
    if (formatOut) *formatOut = format;
    return prefs;
}

static BOOL ZBXSaveRecord(NSDictionary *record, NSString *path, NSError **error) {
    if (![[NSFileManager defaultManager] createDirectoryAtPath:path.stringByDeletingLastPathComponent
                                  withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:record format:NSPropertyListBinaryFormat_v1_0
                                                              options:0 error:error];
    if (!data || ![data writeToFile:path options:NSDataWritingAtomic error:error]) return NO;
    NSData *readback = [NSData dataWithContentsOfFile:path];
    return readback && [readback isEqualToData:data];
}

static void ZBXGrantPaths(NSString *root) {
    [ZBBackend.shared grantAccess:root];
    [ZBBackend.shared grantAccess:ZBXFullPath(root, kXArchiveDirectory)];
    [ZBBackend.shared grantAccess:ZBXFullPath(root, @"Library/Preferences")];
    [ZBBackend.shared grantAccess:ZBXFullPath(root, kXPreferencesRelative)];
}

#pragma mark - 备份

static NSString *ZBXBaselinePathForKey(NSString *containerIdentity, NSString *account) {
    NSString *key = [NSString stringWithFormat:@"%@/%@", containerIdentity, account];
    NSData *data = [key dataUsingEncoding:NSUTF8StringEncoding];
    return [[ZBBackupDir(@"X") stringByAppendingPathComponent:@"OriginalSettings"]
            stringByAppendingPathComponent:[ZBSHA256Hex(data) stringByAppendingString:@".plist"]];
}
static NSString *ZBXLegacyBaselinePath(NSString *account) {
    return [[ZBBackupDir(@"X") stringByAppendingPathComponent:account]
            stringByAppendingPathComponent:@"OriginalFiles.plist"];
}
/// 查找已有基线（新格式规范路径、/private 语义兼容路径、本项目旧版按账号目录的备份）。
static NSString *ZBXExistingBaselinePath(NSString *root, NSString *account) {
    NSString *canonical = ZBXIdentityRoot(root);
    if (!canonical.length || !ZBXAccountValid(account)) return nil;
    NSString *path = ZBXBaselinePathForKey(canonical, account);
    if (ZBFileExists(path)) return path;
    if ([canonical hasPrefix:@"/var/"]) {
        NSString *legacy = ZBXBaselinePathForKey([@"/private" stringByAppendingString:canonical], account);
        if (ZBFileExists(legacy)) return legacy;
    }
    NSString *old = ZBXLegacyBaselinePath(account);
    if (ZBFileExists(old)) return old;
    return nil;
}
/// 准备基线路径；若只有本项目旧版备份，则先校验并迁移为新的按字段基线。
static NSString *ZBXPrepareBaselinePath(NSString *root, NSString *account, NSMutableString *log, NSError **error) {
    NSString *canonical = ZBXIdentityRoot(root);
    if (!canonical.length || !ZBXAccountValid(account)) {
        ZBXSetError(error, @"X 账号标识无效");
        return nil;
    }
    NSString *path = ZBXBaselinePathForKey(canonical, account);
    if (ZBFileExists(path)) return path;
    if ([canonical hasPrefix:@"/var/"]) {
        NSString *legacy = ZBXBaselinePathForKey([@"/private" stringByAppendingString:canonical], account);
        if (ZBFileExists(legacy)) return legacy;
    }
    NSString *oldPath = ZBXLegacyBaselinePath(account);
    if (!ZBFileExists(oldPath)) return path;
    NSError *readError = nil;
    NSDictionary *meta = [NSDictionary dictionaryWithContentsOfFile:oldPath];
    if (![meta isKindOfClass:NSDictionary.class]) {
        ZBXSetError(error, @"X 原始设置备份无法读取，已停止修改");
        return nil;
    }
    NSString *oldContainer = [meta[@"container"] isKindOfClass:NSString.class] ? meta[@"container"] : nil;
    NSData *archive = [meta[@"archive"] isKindOfClass:NSData.class] ? meta[@"archive"] : nil;
    if (!archive || ![ZBXIdentityRoot(oldContainer) isEqual:canonical]) return path;
    NSMutableDictionary *record = [NSMutableDictionary dictionary];
    record[@"account"] = account;
    record[@"container"] = root;
    record[@"archive"] = archive;
    record[@"gateExisted"] = [meta[@"gatePresent"] isKindOfClass:NSNumber.class] ? @([meta[@"gatePresent"] boolValue]) : @NO;
    if (meta[@"gateValue"]) record[@"gateValue"] = meta[@"gateValue"];
    record[@"highlightsArchive"] = archive;
    record[@"extensionsArchive"] = archive;
    if (!ZBXSaveRecord(record, path, error)) {
        if (error && !*error) ZBXSetError(error, @"无法保存 X 原始设置，已停止修改");
        return nil;
    }
    if (log) [log appendFormat:@"已将旧版 X 备份迁移为 12.53 字段备份：%@\n", account];
    (void)readError;
    return path;
}

#pragma mark - 状态摘要

static NSString *ZBXStateText(NSDictionary *item) {
    BOOL enabled = [item[@"enabled"] boolValue], active = [item[@"active"] boolValue];
    if (!enabled) return active ? @"当前登录 · 未开启" : @"未开启";
    NSString *status = active ? @"当前登录 · 已开启" : @"已预设开启";
    if (![item[@"configurationReady"] boolValue]) return [status stringByAppendingString:@" · 灰度待补齐"];
    if (!active) return [status stringByAppendingString:@" · 官方高光入口已配置"];
    return [status stringByAppendingString:[item[@"highlightsEnabled"] boolValue] ? @" · 高光已开启" : @" · 高光已关闭"];
}

@implementation ZBXStore

#pragma mark 检查

+ (ZBResult *)inspectLog:(NSMutableString *)log account:(nullable NSString *)requestedAccount {
    [log appendString:@"正在检查 X 账号配置（只读）…\n"];
    NSString *container = [ZBBackend.shared containerForBundle:kXBundle log:log];
    if (!container.length) return ZBRes(NO, @"未找到 X 数据目录，请确认已安装并启动过", log, nil);
    NSError *error = nil;
    NSString *root = ZBXNormalizeContainer(container, &error);
    if (!root) return ZBRes(NO, error.localizedDescription, log, nil);
    ZBXGrantPaths(root);
    NSData *prefData = nil;
    NSPropertyListFormat format = 0;
    NSDictionary *prefs = ZBXReadPrefs(root, &prefData, &format, &error);
    if (!prefs) {
        return ZBRes(NO, error.localizedDescription ?: @"X 偏好文件无法读取，请先登录并打开 X 一次", log, nil);
    }
    if (!ZBXSafePath(root, kXArchiveDirectory, YES, NO, &error)) {
        return ZBRes(NO, @"X 账号灰度目录无法读取", log, nil);
    }
    NSString *directory = ZBXFullPath(root, kXArchiveDirectory);
    NSError *listError = nil;
    NSArray<NSString *> *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:directory error:&listError];
    if (!files) {
        return ZBRes(NO, [@"X 账号灰度目录无法读取：" stringByAppendingString:listError.localizedDescription ?: @"未知错误"], log, nil);
    }
    NSMutableArray<NSDictionary *> *accounts = [NSMutableArray array];
    for (NSString *name in [files sortedArrayUsingSelector:@selector(compare:)]) {
        if (![name hasPrefix:kXArchivePrefix]) continue;
        NSString *account = [name substringFromIndex:kXArchivePrefix.length];
        if (!ZBXAccountValid(account)) continue;
        NSError *accountError = nil;
        NSData *data = ZBXReadFile(root, ZBXArchiveRelative(account), &accountError);
        NSDictionary *state = data ? [ZBXFeatureArchive stateFromData:data error:&accountError] : nil;
        if (state && ![state[@"account"] isEqual:account]) continue;
        NSMutableDictionary *item = state ? [state mutableCopy] : [@{@"account": account, @"enabled": @NO} mutableCopy];
        item[@"id"] = account;
        item[@"readable"] = @(state != nil);
        item[@"error"] = state ? @"" : (accountError.localizedDescription ?: @"账号灰度文件无法解析");
        item[@"active"] = @([prefs[@"currentAccountID"] isEqual:account]);
        BOOL localHighlights = ZBXPreferenceBool(prefs[kXHighlightsPreferenceKey]) && [prefs[kXHighlightsPreferenceKey] boolValue];
        // 入口配置与用户的高光偏好分开报告，关闭官方开关不代表配置缺失。
        item[@"highlightsReady"] = @([state[@"highlightsOverridesReady"] boolValue]);
        item[@"highlightsEnabled"] = @([item[@"active"] boolValue] && localHighlights);
        item[@"localSettingsReady"] = @(![item[@"active"] boolValue] ||
            (ZBXPreferenceBool(prefs[kXHighlightsPreferenceKey]) && [prefs[kXGateKey] boolValue]));
        item[@"canRestore"] = @(ZBXExistingBaselinePath(root, account) != nil);
        item[@"stateText"] = ZBXStateText(item);
        if (!state) [log appendFormat:@"账号 %@：%@\n", account, item[@"error"]];
        [accounts addObject:item];
        if (accounts.count >= 200) break;
    }
    NSString *selected = requestedAccount.length ? requestedAccount : @"";
    BOOL selectedPresent = NO;
    for (NSDictionary *item in accounts) {
        if ([item[@"id"] isEqual:selected]) { selectedPresent = YES; break; }
    }
    if (!selectedPresent) {
        selected = @"";
        NSString *activeID = [prefs[@"currentAccountID"] isKindOfClass:NSString.class] ? prefs[@"currentAccountID"] : @"";
        for (NSDictionary *item in accounts) {
            if ([item[@"id"] isEqual:activeID]) { selected = activeID; break; }
        }
        if (!selected.length) {
            for (NSDictionary *item in accounts) {
                if ([item[@"readable"] boolValue]) { selected = item[@"id"]; break; }
            }
        }
        if (!selected.length) selected = accounts.firstObject[@"id"] ?: @"";
    }
    NSDictionary *chosen = nil;
    NSUInteger readableCount = 0;
    for (NSDictionary *item in accounts) {
        if ([item[@"readable"] boolValue]) readableCount++;
        if ([item[@"id"] isEqual:selected]) chosen = item;
    }
    BOOL enabled = chosen ? [chosen[@"enabled"] boolValue] : NO;
    BOOL canRestore = chosen ? [chosen[@"canRestore"] boolValue] : NO;
    NSString *version = [prefs[@"previousApplicationVersion"] isKindOfClass:NSString.class] ? prefs[@"previousApplicationVersion"] : @"未知";
    NSString *activeAccount = [prefs[@"currentAccountID"] isKindOfClass:NSString.class] ? prefs[@"currentAccountID"] : @"";
    BOOL startupGate = [prefs[kXGateKey] boolValue];
    BOOL highlightsPreference = ZBXPreferenceBool(prefs[kXHighlightsPreferenceKey]) && [prefs[kXHighlightsPreferenceKey] boolValue];
    [log appendFormat:@"X %@：识别到 %lu 个账号灰度缓存，其中 %lu 个可读取；当前登录账号：%@；启动缓存：%@；本地滑动高亮：%@\n",
     version, (unsigned long)accounts.count, (unsigned long)readableCount,
     activeAccount.length ? activeAccount : @"(无)", startupGate ? @"已开启" : @"已关闭",
     highlightsPreference ? @"已开启" : @"未开启"];
    for (NSDictionary *item in accounts) {
        [log appendFormat:@"账号 %@：%@%@\n", item[@"id"], item[@"stateText"],
         [item[@"readable"] boolValue] ? @"" : [@"（" stringByAppendingFormat:@"%@）", item[@"error"]]];
    }
    BOOL ok = accounts.count > 0;
    NSString *message = ok
        ? [NSString stringWithFormat:@"已识别 %lu 个 X 账号配置，其中 %lu 个可读取", (unsigned long)accounts.count, (unsigned long)readableCount]
        : @"未找到 X 账号灰度缓存，请先登录 X 并进入首页后完全退出";
    return ZBRes(ok, message, log, @{
        @"container": root, @"accounts": accounts, @"selectedAccount": selected,
        @"enabled": @(enabled), @"canRestore": @(canRestore), @"version": version,
        @"activeAccount": activeAccount, @"startupGate": @(startupGate),
        @"highlightsPreference": @(highlightsPreference)
    });
}

#pragma mark 写入

+ (nullable NSString *)changeRoot:(NSString *)root requestedAccount:(nullable NSString *)requested
                          restore:(BOOL)restore enabled:(BOOL)enabled
                              log:(NSMutableString *)log error:(NSError **)error {
    NSError *failure = nil;
    NSData *prefData = nil;
    NSPropertyListFormat format = 0;
    NSDictionary *prefs = ZBXReadPrefs(root, &prefData, &format, &failure);
    if (!prefs) {
        if (error) *error = failure ?: ZBXError(@"X 偏好文件无法读取，请先登录并打开 X 一次");
        return nil;
    }
    NSString *account = requested ?: @"";
    if (account.length && !ZBXAccountValid(account)) {
        if (error) *error = ZBXError(@"X 账号标识无效");
        return nil;
    }
    if (!account.length) {
        NSString *current = [prefs[@"currentAccountID"] isKindOfClass:NSString.class] ? prefs[@"currentAccountID"] : @"";
        if (ZBXAccountValid(current) && ZBXReadFile(root, ZBXArchiveRelative(current), NULL)) {
            account = current;
        } else if (ZBXSafePath(root, kXArchiveDirectory, YES, NO, NULL)) {
            NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:ZBXFullPath(root, kXArchiveDirectory) error:nil];
            for (NSString *name in [names sortedArrayUsingSelector:@selector(compare:)]) {
                if (![name hasPrefix:kXArchivePrefix]) continue;
                NSString *candidate = [name substringFromIndex:kXArchivePrefix.length];
                if (ZBXAccountValid(candidate)) { account = candidate; break; }
            }
        }
        if (!account.length) {
            if (error) *error = ZBXError(@"未找到可操作的 X 账号灰度缓存，请先登录 X 并进入首页。");
            return nil;
        }
    }
    [log appendFormat:@"账号：%@\n", account];
    NSString *archiveRelative = ZBXArchiveRelative(account);
    NSData *archiveData = ZBXReadFile(root, archiveRelative, &failure);
    NSDictionary *state = archiveData ? [ZBXFeatureArchive stateFromData:archiveData error:&failure] : nil;
    if (!state || ![state[@"account"] isEqual:account]) {
        if (error) *error = failure ?: ZBXError(@"X 账号配置与偏好读取失败");
        return nil;
    }
    BOOL isActive = [prefs[@"currentAccountID"] isEqual:account];
    if (isActive && prefs[kXHighlightsPreferenceKey] && !ZBXPreferenceBool(prefs[kXHighlightsPreferenceKey])) {
        if (error) *error = ZBXError(@"X 本地高亮设置不是布尔类型，已停止修改");
        return nil;
    }
    NSString *baselinePath = ZBXPrepareBaselinePath(root, account, log, error);
    if (!baselinePath) return nil;
    BOOL hasBaseline = ZBFileExists(baselinePath);
    NSMutableDictionary *original = nil;
    if (hasBaseline) {
        NSDictionary *loaded = [NSDictionary dictionaryWithContentsOfFile:baselinePath];
        if (![loaded isKindOfClass:NSDictionary.class]) {
            if (error) *error = ZBXError(@"X 原始设置备份无法读取，已停止修改");
            return nil;
        }
        original = [loaded mutableCopy];
    }
    if (restore && !original) {
        if (error) *error = ZBXError(@"这个 X 账号还没有原始设置备份");
        return nil;
    }
    BOOL baselineChanged = original == nil;
    if (!original) {
        original = [@{
            @"account": account, @"container": root, @"archive": archiveData,
            @"gateExisted": @(prefs[kXGateKey] != nil), @"gateValue": prefs[kXGateKey] ?: @NO
        } mutableCopy];
    }
    NSString *originalContainer = [original[@"container"] isKindOfClass:NSString.class] ? original[@"container"] : nil;
    if (![original[@"account"] isEqual:account] ||
        ![ZBXIdentityRoot(originalContainer) isEqual:ZBXIdentityRoot(root)] ||
        ![original[@"archive"] isKindOfClass:NSData.class]) {
        if (error) *error = ZBXError(@"X 原始设置备份无效");
        return nil;
    }
    // 不同批次的字段分别保存首次修改前的归档，不覆盖旧版基线。
    if (!original[@"highlightsArchive"]) {
        original[@"highlightsArchive"] = archiveData;
        baselineChanged = YES;
    }
    if (![original[@"highlightsArchive"] isKindOfClass:NSData.class]) {
        if (error) *error = ZBXError(@"X 高亮原始设置备份无效");
        return nil;
    }
    if (!original[@"extensionsArchive"]) {
        original[@"extensionsArchive"] = archiveData;
        baselineChanged = YES;
    }
    for (NSString *key in @[@"archive", @"highlightsArchive", @"extensionsArchive"]) {
        if (![original[key] isKindOfClass:NSData.class]) {
            if (error) *error = ZBXError(@"X 原始设置备份无效");
            return nil;
        }
        NSError *baselineError = nil;
        NSDictionary *baselineState = [ZBXFeatureArchive stateFromData:original[key] error:&baselineError];
        if (!baselineState || ![baselineState[@"account"] isEqual:account]) {
            if (error) *error = ZBXError(@"X 原始设置归档与账号不匹配");
            return nil;
        }
    }
    if (original[@"highlightsPreferenceCaptured"] && !ZBXPreferenceBool(original[@"highlightsPreferenceCaptured"])) {
        if (error) *error = ZBXError(@"X 高亮偏好备份格式无效");
        return nil;
    }
    BOOL firstActiveOperation = ![original[@"highlightsPreferenceCaptured"] boolValue];
    // 全局偏好只在首次为当前登录账号操作时记录，预设其他账号不占用它的基线。
    if (isActive && ![original[@"highlightsPreferenceCaptured"] boolValue]) {
        original[@"highlightsPreferenceCaptured"] = @YES;
        original[@"highlightsPreferenceExisted"] = @(prefs[kXHighlightsPreferenceKey] != nil);
        original[@"highlightsPreferenceValue"] = prefs[kXHighlightsPreferenceKey] ?: @NO;
        baselineChanged = YES;
    }
    if ([original[@"highlightsPreferenceCaptured"] boolValue] &&
        (!ZBXPreferenceBool(original[@"highlightsPreferenceExisted"]) ||
         !ZBXPreferenceBool(original[@"highlightsPreferenceValue"]))) {
        if (error) *error = ZBXError(@"X 高亮偏好备份值无效");
        return nil;
    }
    if (baselineChanged && !ZBXSaveRecord(original, baselinePath, &failure)) {
        if (error) *error = ZBXError(@"无法保存 X 原始设置，已停止修改");
        return nil;
    }
    NSData *newArchive = nil;
    if (restore || !enabled) {
        newArchive = [ZBXFeatureArchive restoreData:archiveData
                                           original:original[@"archive"]
                                 highlightsOriginal:original[@"highlightsArchive"]
                                 extensionsOriginal:original[@"extensionsArchive"]
                                              error:&failure];
    } else {
        newArchive = archiveData;
    }
    if (!restore && newArchive) {
        newArchive = [ZBXFeatureArchive patchData:newArchive enabled:enabled error:&failure];
    }
    if (!newArchive) {
        if (error) *error = failure ?: ZBXError(@"X 灰度改写校验失败");
        return nil;
    }
    NSMutableDictionary *newPrefsDict = [prefs mutableCopy];
    if (isActive) {
        if (restore) {
            if ([original[@"gateExisted"] boolValue]) newPrefsDict[kXGateKey] = original[@"gateValue"];
            else [newPrefsDict removeObjectForKey:kXGateKey];
        } else {
            newPrefsDict[kXGateKey] = @(enabled);
        }
        if (restore || !enabled) {
            if ([original[@"highlightsPreferenceExisted"] boolValue]) {
                newPrefsDict[kXHighlightsPreferenceKey] = original[@"highlightsPreferenceValue"];
            } else {
                [newPrefsDict removeObjectForKey:kXHighlightsPreferenceKey];
            }
        } else if (firstActiveOperation || ![state[@"enabled"] boolValue] || !prefs[kXHighlightsPreferenceKey]) {
            // 默认只开放官方入口，高光保持关闭；补齐已有配置时保留用户的选择。
            newPrefsDict[kXHighlightsPreferenceKey] = @NO;
        }
    }
    NSData *newPrefs = [NSPropertyListSerialization dataWithPropertyList:newPrefsDict format:format options:0 error:&failure];
    if (!newPrefs) {
        if (error) *error = ZBXError(@"X 启动偏好无法编码");
        return nil;
    }
    id reparsedPrefs = [NSPropertyListSerialization propertyListWithData:prefData options:0 format:NULL error:NULL];
    if ([newPrefsDict isEqual:reparsedPrefs]) newPrefs = prefData;
    BOOL archiveChanged = ![newArchive isEqualToData:archiveData];
    BOOL prefsChanged = ![newPrefs isEqualToData:prefData];
    NSString *history = [[ZBBackupDir(@"X") stringByAppendingPathComponent:@"History"]
                         stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSDictionary *operationRecord = @{@"account": account, @"container": root, @"archive": archiveData, @"preferences": prefData};
    if (!ZBXSaveRecord(operationRecord, [history stringByAppendingPathComponent:@"OriginalFiles.plist"], &failure)) {
        if (error) *error = ZBXError(@"X 操作备份失败");
        return nil;
    }
    // 写前重新读取，确认文件未在操作期间变化。
    if (![ZBXReadFile(root, archiveRelative, NULL) isEqual:archiveData] ||
        ![ZBXReadFile(root, kXPreferencesRelative, NULL) isEqual:prefData]) {
        if (error) *error = ZBXError(@"X 正在更新文件，请完全退出后重试");
        return nil;
    }
    NSString *archivePath = ZBXFullPath(root, archiveRelative);
    NSString *prefsPath = ZBXFullPath(root, kXPreferencesRelative);
    if (archiveChanged && !ZBXWriteFile(newArchive, archivePath, &failure)) {
        BOOL recovered = ZBXWriteFile(archiveData, archivePath, NULL);
        if (error) *error = recovered ? ZBXError(@"X 灰度写入失败，已还原原文件") : ZBXError(@"X 灰度写入失败，请从操作备份恢复");
        return nil;
    }
    if (prefsChanged && !ZBXWriteFile(newPrefs, prefsPath, &failure)) {
        BOOL first = archiveChanged ? ZBXWriteFile(archiveData, archivePath, NULL) : YES;
        BOOL second = ZBXWriteFile(prefData, prefsPath, NULL);
        if (error) *error = (first && second) ? ZBXError(@"X 启动偏好写入失败，两个文件已回滚") : ZBXError(@"X 写入失败，请从操作备份恢复");
        return nil;
    }
    NSString *message = restore ? @"已恢复这个账号的原始设置"
        : enabled ? @"已开启这个 X 账号的液态玻璃与官方高光设置" : @"已关闭这个 X 账号的液态玻璃";
    if (!isActive) {
        message = [message stringByAppendingString:(enabled && !restore)
            ? @"；切换到该账号后，回助手同步本地设置并重新启动 X"
            : @"；切换到该账号后再重新启动 X"];
    } else {
        message = [message stringByAppendingString:@"，请重新启动 X"];
    }
    [log appendFormat:@"%@\n", message];
    return message;
}

+ (ZBResult *)setEnabled:(BOOL)enabled account:(nullable NSString *)account log:(NSMutableString *)log {
    [log appendString:enabled ? @"正在开启 X 液态玻璃…\n" : @"正在关闭 X 液态玻璃…\n"];
    NSError *error = nil;
    NSString *container = [ZBBackend.shared containerForBundle:kXBundle log:log];
    if (!container.length) return ZBRes(NO, @"未找到 X 数据目录，请确认已安装并启动过", log, @{@"enabled": @NO});
    NSString *root = ZBXNormalizeContainer(container, &error);
    if (!root) return ZBRes(NO, error.localizedDescription, log, @{@"enabled": @NO});
    ZBXGrantPaths(root);
    NSString *message = [self changeRoot:root requestedAccount:account restore:NO enabled:enabled log:log error:&error];
    if (!message) return ZBRes(NO, error.localizedDescription ?: @"X 操作失败", log, @{@"enabled": @NO});
    ZBResult *check = [self inspectLog:log account:account];
    if (check.ok) return ZBRes(YES, message, log, check.info);
    return ZBRes(YES, [message stringByAppendingFormat:@"\n配置已写入，但重新检测失败：%@", check.message],
                 log, @{@"enabled": @(enabled)});
}

+ (ZBResult *)restoreLog:(NSMutableString *)log account:(nullable NSString *)account {
    [log appendString:@"正在恢复 X 账号的原始设置…\n"];
    NSError *error = nil;
    NSString *container = [ZBBackend.shared containerForBundle:kXBundle log:log];
    if (!container.length) return ZBRes(NO, @"未找到 X 数据目录，请确认已安装并启动过", log, @{@"enabled": @NO});
    NSString *root = ZBXNormalizeContainer(container, &error);
    if (!root) return ZBRes(NO, error.localizedDescription, log, @{@"enabled": @NO});
    ZBXGrantPaths(root);
    NSString *message = [self changeRoot:root requestedAccount:account restore:YES enabled:NO log:log error:&error];
    if (!message) return ZBRes(NO, error.localizedDescription ?: @"X 操作失败", log, @{@"enabled": @YES});
    ZBResult *check = [self inspectLog:log account:account];
    if (check.ok) return ZBRes(YES, message, log, check.info);
    return ZBRes(YES, [message stringByAppendingFormat:@"\n配置已恢复，但重新检测失败：%@", check.message],
                 log, @{@"enabled": @NO});
}

@end
