//
//  ZBTencentVideoStore.m
//  直板也要玻璃 —— 腾讯视频（按 9.05.10 的静态逆向结论）
//
//  腾讯视频 9.05.10 内置完整的 iPhone Duo 原生系统底栏路径：
//    * `-[QLTabBarWrapperView kmmTabBarView]` 与 `-[KMMTabBarManager getTabbarView]` 都以 isIPhoneDuo
//      为门控：为真时挂载系统 UITabBarController.tabBar（iOS 26 起自动呈现 Liquid Glass），
//      否则使用 Compose KMM 自绘底栏。
//    * `isIPhoneDuo` 最终落到 `UIDevice isFoldableIPhone`：除硬编码 `iPhone19,4` 外，会读取
//      NSUserDefaults 字符串键 `iOS_folable_iphone_platform_str`（原始拼写如此），
//      其值与当前设备 `hw.machine`（ql_platform）完全相等即判定为折叠屏 iPhone。
//    * 判定结果在进程内只计算一次（dispatch_once 缓存），写入后必须完全重启腾讯视频。
//
//  本模块通过 hotd0g 访问目标容器 Library/Preferences/com.tencent.live4iphone.plist，
//  写入 `iOS_folable_iphone_platform_str = 当前设备机型标识`；首次操作前把原键状态与原始 plist
//  备份到本 App Documents/Backups/TencentVideo/（基线绑定容器），写入后回读校验，失败回滚。
//
//  注意：这会把整台设备伪装成 iPhone Duo，触发 133+ 处折叠屏适配（导航/侧边栏，
//  HomeChannel2025 实验被显式禁用等），直板机上可能出现布局或行为异常；
//  请先完全退出腾讯视频再操作。
//

#import "ZBStores.h"
#import "ZBBackend.h"
#import <sys/stat.h>
#import <sys/sysctl.h>

static NSString *const kTVBundle = @"com.tencent.live4iphone";
static NSString *const kTVPrefsRelative = @"Library/Preferences/com.tencent.live4iphone.plist";
static NSString *const kTVPlatformKey = @"iOS_folable_iphone_platform_str";
static NSString *const kTVBackupName = @"TencentVideo";

static NSError *ZBTVError(NSString *message) {
    return [NSError errorWithDomain:@"TencentVideoGlass" code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"腾讯视频操作失败"}];
}

static BOOL ZBTVFail(NSError **error, NSString *message) {
    if (error) *error = ZBTVError(message);
    return NO;
}

static NSString *ZBTVIdentity(NSString *path) {
    if (![path isKindOfClass:NSString.class] || !path.length) return nil;
    NSString *p = [path hasSuffix:@"/"] ? [path substringToIndex:path.length - 1] : path;
    return [p hasPrefix:@"/private/var/"] ? [p substringFromIndex:8] : p;
}

/// 与 App 内 `ql_platform` 相同的设备机型标识（hw.machine，例如 iPhone18,1）。
static NSString *ZBTVDeviceModel(void) {
    char buf[256] = {0};
    size_t len = sizeof(buf);
    if (sysctlbyname("hw.machine", buf, &len, NULL, 0) == 0 && len > 0) {
        buf[sizeof(buf) - 1] = '\0';
        NSString *model = [NSString stringWithUTF8String:buf];
        if (model.length) return model;
    }
    const char *sim = getenv("SIMULATOR_MODEL_IDENTIFIER");
    if (sim) {
        NSString *model = [NSString stringWithUTF8String:sim];
        if (model.length) return model;
    }
    return nil;
}

static NSString *ZBTVPrefsPath(NSString *root) {
    return [root stringByAppendingPathComponent:kTVPrefsRelative];
}

static void ZBTVGrantPaths(NSString *root) {
    [ZBBackend.shared grantAccess:root];
    [ZBBackend.shared grantAccess:[root stringByAppendingPathComponent:@"Library/Preferences"]];
    [ZBBackend.shared grantAccess:ZBTVPrefsPath(root)];
}

static NSDictionary *ZBTVReadPrefs(NSString *root, NSData **rawOut, NSPropertyListFormat *formatOut, NSError **error) {
    NSError *readError = nil;
    NSData *raw = ZBReadData(ZBTVPrefsPath(root), &readError);
    if (!raw.length) {
        NSString *reason = readError ? ZBErrText(readError) : @"文件不存在或为空";
        ZBTVFail(error, [NSString stringWithFormat:@"腾讯视频偏好文件无法读取（%@），请先打开腾讯视频一次并完全退出", reason]);
        return nil;
    }
    NSPropertyListFormat format = NSPropertyListBinaryFormat_v1_0;
    NSError *parseError = nil;
    id prefs = [NSPropertyListSerialization propertyListWithData:raw options:0 format:&format error:&parseError];
    if (![prefs isKindOfClass:NSDictionary.class]) {
        ZBTVFail(error, parseError ? [NSString stringWithFormat:@"腾讯视频偏好文件解析失败：%@", ZBErrText(parseError)]
                                   : @"腾讯视频偏好文件结构异常，已停止修改");
        return nil;
    }
    if (rawOut) *rawOut = raw;
    if (formatOut) *formatOut = format;
    return prefs;
}

/// 写入并回读校验；失败时尝试用 raw 恢复原文件。
static BOOL ZBTVWritePrefs(NSString *root, NSDictionary *prefs, NSDictionary *newPrefs,
                           NSPropertyListFormat format, NSData *raw, NSError **error) {
    if ([newPrefs isEqualToDictionary:prefs]) return YES;
    NSError *encodeError = nil;
    NSData *newData = [NSPropertyListSerialization dataWithPropertyList:newPrefs
                                                                format:format options:0 error:&encodeError];
    if (!newData.length) {
        ZBTVFail(error, [NSString stringWithFormat:@"腾讯视频偏好编码失败：%@", ZBErrText(encodeError)]);
        return NO;
    }
    NSString *path = ZBTVPrefsPath(root);
    // 写前复核：文件在读入与写入之间不能发生变化（避免腾讯视频尚未退干净时相互覆盖）。
    NSData *latest = ZBReadData(path, NULL);
    if (![latest isEqualToData:raw]) {
        ZBTVFail(error, @"腾讯视频正在更新偏好文件，请完全退出腾讯视频后重试");
        return NO;
    }
    NSError *writeError = nil;
    if (!ZBWritePreserve(path, newData, &writeError)) {
        ZBWritePreserve(path, raw, NULL);
        ZBTVFail(error, [NSString stringWithFormat:@"腾讯视频偏好写入失败，已尝试恢复原文件：%@", ZBErrText(writeError)]);
        return NO;
    }
    NSData *readback = ZBReadData(path, NULL);
    id reparsed = readback.length ? [NSPropertyListSerialization propertyListWithData:readback options:0 format:NULL error:NULL] : nil;
    if (![reparsed isKindOfClass:NSDictionary.class] || ![reparsed isEqualToDictionary:newPrefs]) {
        ZBWritePreserve(path, raw, NULL);
        ZBTVFail(error, @"腾讯视频偏好回读校验失败，已恢复原偏好文件");
        return NO;
    }
    return YES;
}

#pragma mark - 备份基线

static NSString *ZBTVStatePath(void) {
    return [ZBBackupDir(kTVBackupName) stringByAppendingPathComponent:@"state.plist"];
}
static NSString *ZBTVOriginalPrefsPath(void) {
    return [ZBBackupDir(kTVBackupName) stringByAppendingPathComponent:@"OriginalPreferences.plist"];
}

/// 读取并校验基线；不存在返回 nil 且 error 保持为 nil。
static NSDictionary *ZBTVLoadState(NSError **error) {
    if (!ZBFileExists(ZBTVStatePath())) return nil;
    NSData *data = ZBReadData(ZBTVStatePath(), NULL);
    if (!data.length) {
        ZBTVFail(error, @"腾讯视频原始设置备份为空，已停止修改");
        return nil;
    }
    id state = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
    if (![state isKindOfClass:NSDictionary.class] ||
        ![state[@"container"] isKindOfClass:NSString.class] ||
        !(state[@"keyExisted"] && [state[@"keyExisted"] isKindOfClass:NSNumber.class])) {
        ZBTVFail(error, @"腾讯视频原始设置备份格式无效，已停止修改");
        return nil;
    }
    return state;
}

/// 首次操作保存基线；容器变化时把旧基线归档到 stale-<时间戳>/ 再建新基线。
static NSDictionary *ZBTVPrepareBaseline(NSString *root, NSDictionary *prefs, NSData *raw,
                                        NSMutableString *log, NSError **error) {
    NSError *loadError = nil;
    NSDictionary *existing = ZBTVLoadState(&loadError);
    if (loadError) {
        if (error) *error = loadError;
        return nil;
    }
    if (existing) {
        NSString *baseContainer = existing[@"container"];
        if ([ZBTVIdentity(baseContainer) isEqual:ZBTVIdentity(root)]) return existing;
        // 数据容器已变化（重装或更换容器）：归档旧基线，不覆盖。
        NSString *archiveDir = [ZBBackupDir(kTVBackupName) stringByAppendingPathComponent:
            [NSString stringWithFormat:@"stale-%lld", (long long)[NSDate date].timeIntervalSince1970]];
        NSError *archiveError = nil;
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm createDirectoryAtPath:archiveDir withIntermediateDirectories:YES attributes:nil error:&archiveError] ||
            ![fm moveItemAtPath:ZBTVStatePath() toPath:[archiveDir stringByAppendingPathComponent:@"state.plist"] error:&archiveError]) {
            ZBTVFail(error, [NSString stringWithFormat:@"无法归档旧的腾讯视频备份：%@", ZBErrText(archiveError)]);
            return nil;
        }
        if (ZBFileExists(ZBTVOriginalPrefsPath())) {
            [fm moveItemAtPath:ZBTVOriginalPrefsPath()
                         toPath:[archiveDir stringByAppendingPathComponent:@"OriginalPreferences.plist"] error:nil];
        }
        [log appendFormat:@"检测到新的腾讯视频数据容器，旧备份已归档到 %@\n", archiveDir];
        existing = nil;
    }
    BOOL keyExisted = (prefs[kTVPlatformKey] != nil);
    NSMutableDictionary *record = [NSMutableDictionary dictionary];
    record[@"container"] = root;
    record[@"key"] = kTVPlatformKey;
    record[@"keyExisted"] = @(keyExisted);
    if (keyExisted) record[@"keyValue"] = prefs[kTVPlatformKey];
    record[@"deviceModel"] = ZBTVDeviceModel() ?: @"";
    record[@"createdAt"] = [NSString stringWithFormat:@"%.0f", [NSDate date].timeIntervalSince1970];
    NSError *saveError = nil;
    if (![raw writeToFile:ZBTVOriginalPrefsPath() options:NSDataWritingAtomic error:&saveError]) {
        ZBTVFail(error, [NSString stringWithFormat:@"无法保存腾讯视频原始偏好备份：%@", ZBErrText(saveError)]);
        return nil;
    }
    NSData *stateData = [NSPropertyListSerialization dataWithPropertyList:record format:NSPropertyListBinaryFormat_v1_0 options:0 error:&saveError];
    if (!stateData.length || ![stateData writeToFile:ZBTVStatePath() options:NSDataWritingAtomic error:&saveError]) {
        ZBTVFail(error, [NSString stringWithFormat:@"无法保存腾讯视频原始设置：%@", ZBErrText(saveError)]);
        return nil;
    }
    [log appendFormat:@"已保存腾讯视频原始设置基线（原键%@）\n", keyExisted ? @"存在" : @"不存在"];
    return record;
}

static BOOL ZBTVCanRestore(NSString *root) {
    NSError *stateError = nil;
    NSDictionary *state = ZBTVLoadState(&stateError);
    if (!state || stateError) return NO;
    return [ZBTVIdentity(state[@"container"]) isEqual:ZBTVIdentity(root)];
}

@implementation ZBTencentVideoStore

+ (ZBResult *)inspectWithLog:(NSMutableString *)log {
    [log appendString:@"正在检查腾讯视频配置（只读）…\n"];
    NSError *error = nil;
    NSString *container = [ZBBackend.shared containerForBundle:kTVBundle log:log];
    if (!container.length) {
        return ZBRes(NO, @"未找到腾讯视频数据目录，请确认已安装并启动过腾讯视频", log, nil);
    }
    ZBTVGrantPaths(container);
    [log appendFormat:@"腾讯视频容器：%@\n", container];
    NSData *raw = nil;
    NSPropertyListFormat format = 0;
    NSDictionary *prefs = ZBTVReadPrefs(container, &raw, &format, &error);
    if (!prefs) {
        return ZBRes(NO, error.localizedDescription ?: @"腾讯视频偏好文件无法读取，请先打开腾讯视频一次并完全退出", log, nil);
    }
    NSString *model = ZBTVDeviceModel();
    id value = prefs[kTVPlatformKey];
    BOOL present = (value != nil);
    BOOL isString = [value isKindOfClass:NSString.class];
    BOOL match = isString && model.length && [value isEqualToString:model];
    BOOL enabled = match;
    NSInteger major = NSProcessInfo.processInfo.operatingSystemVersion.majorVersion;
    [log appendFormat:@"系统版本：%@（原生玻璃底栏需要 iOS 26 及以上，当前%@要求）\n",
                     NSProcessInfo.processInfo.operatingSystemVersionString,
                     major >= 26 ? @"满足" : @"不满足"];
    [log appendFormat:@"当前设备机型标识（hw.machine）：%@\n", model ?: @"(无法读取)"];
    if (!present) {
        [log appendFormat:@"偏好键 %@：未设置（普通直板机将使用 Compose KMM 自绘底栏）\n", kTVPlatformKey];
    } else if (!isString) {
        [log appendFormat:@"偏好键 %@：类型不是字符串（%@），腾讯视频会忽略\n",
                         kTVPlatformKey, NSStringFromClass([value class])];
    } else {
        [log appendFormat:@"偏好键 %@：%@（%@）\n",
                         kTVPlatformKey, value, match ? @"与当前机型一致" : @"与当前机型不一致"];
    }
    BOOL canRestore = ZBTVCanRestore(container);
    [log appendFormat:@"原始设置备份：%@\n", canRestore ? @"已保存（绑定当前容器）" : @"无或属于另一安装"];
    BOOL locked = ZBIsFrozen(ZBTVPrefsPath(container));
    [log appendFormat:@"偏好文件锁定：%@\n", locked ? @"已锁定（UF_IMMUTABLE + 只读，腾讯视频无法写回覆盖）" : @"未锁定（可能被腾讯视频写回覆盖）"];
    if (enabled && !locked) {
        [log appendString:@"提示：覆盖键已生效但偏好文件未锁定，建议重新开启一次以锁定文件。\n"];
    }
    [log appendString:@"注意：界面适配存在较多问题，多个页面可能出现布局或功能异常。\n"];
    NSString *message;
    if (enabled) {
        message = locked ? @"腾讯视频已开启折叠屏（iPhone Duo）覆盖并已锁定偏好文件，完全重启后生效"
                         : @"腾讯视频已开启折叠屏（iPhone Duo）覆盖，但偏好文件未锁定，可能被写回";
    } else if (present && isString && [(NSString *)value length] > 0) {
        message = @"覆盖设置与当前机型不匹配，请重新开启一次";
    } else {
        message = @"腾讯视频未开启折叠屏（iPhone Duo）覆盖";
    }
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    info[@"enabled"] = @(enabled);
    info[@"keyPresent"] = @(present);
    info[@"canRestore"] = @(canRestore);
    info[@"locked"] = @(locked);
    info[@"deviceModel"] = model ?: @"";
    info[@"systemMajor"] = @(major);
    if (isString) info[@"keyValue"] = value;
    return ZBRes(YES, message, log, info);
}

+ (ZBResult *)setEnabled:(BOOL)enabled log:(NSMutableString *)log {
    [log appendString:enabled ? @"正在开启腾讯视频折叠屏原生底栏覆盖…\n" : @"正在关闭腾讯视频折叠屏覆盖…\n"];
    NSError *error = nil;
    NSString *container = [ZBBackend.shared containerForBundle:kTVBundle log:log];
    if (!container.length) {
        return ZBRes(NO, @"未找到腾讯视频数据目录，请确认已安装并启动过腾讯视频", log, @{@"enabled": @NO});
    }
    ZBTVGrantPaths(container);
    [log appendFormat:@"腾讯视频容器：%@\n", container];
    NSData *raw = nil;
    NSPropertyListFormat format = 0;
    NSDictionary *prefs = ZBTVReadPrefs(container, &raw, &format, &error);
    if (!prefs) {
        return ZBRes(NO, error.localizedDescription ?: @"腾讯视频偏好文件无法读取，请先打开腾讯视频一次并完全退出", log, @{@"enabled": @NO});
    }
    NSString *model = ZBTVDeviceModel();
    if (enabled && !model.length) {
        return ZBRes(NO, @"无法读取当前设备机型标识（hw.machine）", log, @{@"enabled": @NO});
    }
    NSDictionary *state = ZBTVPrepareBaseline(container, prefs, raw, log, &error);
    if (!state) {
        return ZBRes(NO, error.localizedDescription ?: @"无法保存腾讯视频原始设置，已停止修改", log, @{@"enabled": @NO});
    }
    NSMutableDictionary *newPrefs = [prefs mutableCopy];
    id current = prefs[kTVPlatformKey];
    id target = enabled ? model : nil;
    BOOL changing = target ? !(current && [current isEqual:target]) : (current != nil);
    if (changing) {
        if (target) {
            newPrefs[kTVPlatformKey] = target;
            [log appendFormat:@"偏好键 %@：%@ → %@\n", kTVPlatformKey, current ?: @"(未设置)", target];
        } else {
            [newPrefs removeObjectForKey:kTVPlatformKey];
            [log appendFormat:@"偏好键 %@：%@ → (移除)\n", kTVPlatformKey, current ?: @"(未设置)"];
        }
        if (!ZBTVWritePrefs(container, prefs, newPrefs, format, raw, &error)) {
            return ZBRes(NO, error.localizedDescription ?: @"腾讯视频偏好写入失败", log, @{@"enabled": @(enabled)});
        }
        [log appendString:@"偏好已写入并回读校验通过。\n"];
    } else {
        [log appendString:@"偏好键已是目标状态，无需改写。\n"];
    }
    NSString *prefsPath = ZBTVPrefsPath(container);
    BOOL lockOK = ZBSetFrozen(prefsPath, enabled);
    if (enabled) {
        if (lockOK) [log appendString:@"已锁定腾讯视频偏好文件（禁止腾讯视频写回覆盖）。\n"];
        else [log appendString:@"警告：偏好文件锁定失败，腾讯视频仍可能写回覆盖。\n"];
    } else {
        if (lockOK) [log appendString:@"已解除腾讯视频偏好文件锁定。\n"];
        else [log appendString:@"警告：解除偏好文件锁定失败。\n"];
    }
    [log appendString:@"请完全退出腾讯视频后重新打开；若未完全退出，判定缓存不会刷新，修改不会生效。\n"];
    NSString *message;
    if (changing) {
        message = enabled
            ? [NSString stringWithFormat:@"已开启腾讯视频原生底栏覆盖%@，请完全重启腾讯视频后生效；界面适配问题较多，出现异常请关闭开关还原", lockOK ? @"并锁定偏好文件" : @"，但锁定失败（可能被写回）"]
            : @"已关闭腾讯视频折叠屏覆盖（已移除覆盖键），请完全重启腾讯视频";
    } else {
        message = enabled
            ? (lockOK ? @"腾讯视频已是开启状态，偏好文件已锁定，请完全重启腾讯视频" : @"腾讯视频已是开启状态，但偏好文件锁定失败")
            : @"腾讯视频已是关闭状态，请完全重启腾讯视频";
    }
    [log appendFormat:@"%@\n", message];
    ZBResult *check = [self inspectWithLog:log];
    if (check.ok) return ZBRes(YES, message, log, check.info);
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithDictionary:@{@"enabled": @(enabled)}];
    if (model.length) info[@"deviceModel"] = model;
    return ZBRes(YES, [message stringByAppendingFormat:@"\n（重新检测失败：%@）", check.message], log, info);
}

+ (ZBResult *)restoreLog:(NSMutableString *)log {
    [log appendString:@"正在恢复腾讯视频原始设置…\n"];
    NSError *error = nil;
    NSString *container = [ZBBackend.shared containerForBundle:kTVBundle log:log];
    if (!container.length) {
        return ZBRes(NO, @"未找到腾讯视频数据目录，请确认已安装并启动过腾讯视频", log, @{@"enabled": @NO});
    }
    ZBTVGrantPaths(container);
    [log appendFormat:@"腾讯视频容器：%@\n", container];
    if (!ZBFileExists(ZBTVStatePath())) {
        return ZBRes(NO, @"腾讯视频还没有原始设置备份", log, @{@"enabled": @NO});
    }
    NSDictionary *state = ZBTVLoadState(&error);
    if (!state) {
        return ZBRes(NO, error.localizedDescription ?: @"腾讯视频原始设置备份无法读取", log, @{@"enabled": @NO});
    }
    if (![ZBTVIdentity(state[@"container"]) isEqual:ZBTVIdentity(container)]) {
        return ZBRes(NO, @"腾讯视频原始设置备份属于另一安装，当前容器无可恢复基线", log, @{@"enabled": @NO});
    }
    NSData *raw = nil;
    NSPropertyListFormat format = 0;
    NSDictionary *prefs = ZBTVReadPrefs(container, &raw, &format, &error);
    if (!prefs) {
        return ZBRes(NO, error.localizedDescription ?: @"腾讯视频偏好文件无法读取，请先打开腾讯视频一次并完全退出", log, @{@"enabled": @NO});
    }
    BOOL keyExisted = [state[@"keyExisted"] boolValue];
    id original = state[@"keyValue"];
    if (keyExisted && !original) {
        return ZBRes(NO, @"腾讯视频原始设置备份缺少键值，已停止还原", log, @{@"enabled": @NO});
    }
    id current = prefs[kTVPlatformKey];
    NSMutableDictionary *newPrefs = [prefs mutableCopy];
    BOOL changing;
    if (keyExisted) {
        changing = !(current && [current isEqual:original]);
        newPrefs[kTVPlatformKey] = original;
        if (changing) {
            [log appendFormat:@"偏好键 %@：%@ → %@（恢复原值）\n", kTVPlatformKey, current ?: @"(未设置)", original];
        }
    } else {
        changing = (current != nil);
        [newPrefs removeObjectForKey:kTVPlatformKey];
        if (changing) {
            [log appendFormat:@"偏好键 %@：%@ → (移除)\n", kTVPlatformKey, current ?: @"(未设置)"];
        }
    }
    if (changing) {
        if (!ZBTVWritePrefs(container, prefs, newPrefs, format, raw, &error)) {
            return ZBRes(NO, error.localizedDescription ?: @"腾讯视频偏好还原失败", log, @{@"enabled": @YES});
        }
        [log appendString:@"偏好已还原并回读校验通过。\n"];
    } else {
        [log appendString:@"偏好已是原始状态，无需改写。\n"];
    }
    BOOL unlockOK = ZBSetFrozen(ZBTVPrefsPath(container), NO);
    if (unlockOK) [log appendString:@"已解除腾讯视频偏好文件锁定。\n"];
    else [log appendString:@"警告：解除偏好文件锁定失败。\n"];
    NSString *message = @"已恢复腾讯视频原始设置，请完全退出腾讯视频后重新打开";
    [log appendFormat:@"%@\n", message];
    ZBResult *check = [self inspectWithLog:log];
    if (check.ok) return ZBRes(YES, message, log, check.info);
    return ZBRes(YES, message, log, @{@"enabled": @NO});
}

@end
