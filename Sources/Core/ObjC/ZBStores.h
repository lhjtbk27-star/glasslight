//
//  ZBStores.h
//  直板也要玻璃 —— 各目标 App 的本地配置读写模块（Objective-C 数据层）
//
//  所有模块共用 ZBBackend（hotd0g / worse_query 混合路由）取得数据容器访问权。
//  微信与微博模块分别复用 WCDuoGlass 与 WBDuoGlass 的上游实现（GPL-3.0）。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface ZBResult : NSObject
@property (nonatomic) BOOL ok;
@property (nonatomic, copy) NSString *message;
@property (nonatomic, copy) NSString *log;
@property (nonatomic, copy) NSDictionary *info;
@end

ZBResult *ZBRes(BOOL ok, NSString *message, NSString *log, NSDictionary *_Nullable info);

/// 各类错误文本映射（共享少量辅助）。
NSString *ZBErrText(NSError *_Nullable err);

/// 十六进制 MD5 / SHA256。
NSString *ZBMD5Hex(NSData *data);
NSString *ZBSHA256Hex(NSData *data);

/// 递归枚举 URL，深度受限。
NSArray<NSURL *> *ZBEnumerate(NSString *root, NSUInteger maxDepth, BOOL dirsOnly);

/// 备份根目录（App 沙盒 Documents/Backups/<name>）。
NSString *ZBBackupDir(NSString *name);

/// 原子写 + 可选保留原文件属性。
BOOL ZBWritePreserve(NSString *path, NSData *data, NSError *_Nullable *_Nullable err);

/// 更换 Bundle ID 后，把旧 App 容器里的 Documents/Backups 迁到新容器（只补缺，不覆盖）。
void ZBMigrateLegacyBackups(void);

/// 申请访问 iCloud 云盘目录（/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs）的沙盒句柄。
/// 优先 hotd0g 书签路由 hd_grant，失败后回退通用 grantAccess；成功返回 >=0 的句柄，失败返回 -1。
/// 可能阻塞数秒，请在后台线程调用；句柄在进程生命期内保持有效。
int64_t ZBCloudDriveGrant(NSString *path);

#pragma mark - Mall / 美团 / 拼多多 不纳入
// 按用户要求：拼多多、美团无法使用，未纳入本工具。

#pragma mark - QQ

@interface ZBQQStore : NSObject
+ (ZBResult *)inspectWithLog:(NSMutableString *)log;
+ (ZBResult *)setEnabled:(BOOL)enabled log:(NSMutableString *)log;
+ (ZBResult *)restoreLog:(NSMutableString *)log;
@end

#pragma mark - WeChat（整合 WCLab 的 WCLabExptEngine / ExptStore）

@interface ZBWeChatStore : NSObject
+ (ZBResult *)inspectWithLog:(NSMutableString *)log;
+ (ZBResult *)setEnabled:(BOOL)enabled log:(NSMutableString *)log;
+ (ZBResult *)restoreLog:(NSMutableString *)log;
@end

#pragma mark - X

@interface ZBXStore : NSObject
+ (ZBResult *)inspectWithLog:(NSMutableString *)log;
+ (ZBResult *)setEnabled:(BOOL)enabled log:(NSMutableString *)log;
+ (ZBResult *)restoreLog:(NSMutableString *)log;
@end

#pragma mark - 京东

@interface ZBJDStore : NSObject
+ (ZBResult *)inspectWithLog:(NSMutableString *)log;
+ (ZBResult *)setEnabled:(BOOL)enabled log:(NSMutableString *)log;
+ (ZBResult *)restoreLog:(NSMutableString *)log;
@end

#pragma mark - 微博（复用 WBDuoGlass 的 WBABStore）

@interface ZBWeiboStore : NSObject
+ (ZBResult *)inspectWithLog:(NSMutableString *)log;
+ (ZBResult *)setEnabled:(BOOL)enabled log:(NSMutableString *)log;
+ (ZBResult *)restoreLog:(NSMutableString *)log;
@end

#pragma mark - 淘宝

@interface ZBTaobaoStore : NSObject
+ (ZBResult *)inspectWithLog:(NSMutableString *)log;
+ (ZBResult *)setEnabled:(BOOL)enabled log:(NSMutableString *)log;
+ (ZBResult *)restoreLog:(NSMutableString *)log;
@end

#pragma mark - B站（移植自 Bilibili-GlassHelper）

@interface ZBBiliStore : NSObject
+ (ZBResult *)performBundle:(NSString *)bundleID restore:(BOOL)restore log:(NSMutableString *)log;
/// 只读检查当前配置状态（不写文件）；info[@"enabled"] 表示是否已开启。
+ (ZBResult *)inspectBundle:(NSString *)bundleID log:(NSMutableString *)log;
@end

#pragma mark - 大众点评（移植自 DP-GlassHelper）

@interface ZBDPStore : NSObject
+ (ZBResult *)applyLog:(NSMutableString *)log;
+ (ZBResult *)restoreLog:(NSMutableString *)log;
/// 只读检查当前配置状态（不写文件）；info[@"enabled"] 表示是否已开启。
+ (ZBResult *)inspectLog:(NSMutableString *)log;
@end

#pragma mark - 小红书（按公开配置资料重写）

@interface ZBXHSStore : NSObject
/// mode: 0 = 全局版（activation-profile），1 = 直板优化版（phone-profile）
+ (ZBResult *)applyMode:(NSInteger)mode log:(NSMutableString *)log;
+ (ZBResult *)restoreLog:(NSMutableString *)log;
/// 无原始备份时的兜底关闭：写入关闭值并移除当前机型的折叠匹配项。
+ (ZBResult *)disableLog:(NSMutableString *)log;
/// 只读检查当前配置状态（不写文件）；info[@"enabled"] 表示实际是否已开启。
+ (ZBResult *)inspectWithLog:(NSMutableString *)log;
/// 解除旧版本遗留的配置锁定（只读权限/UF_IMMUTABLE），避免小红书无法加载 MMKV。
+ (void)unlockLegacyLocks;
@end

#pragma mark - TikTok（com.zhiliaoapp.musically，48.2.0）

@interface ZBTikTokStore : NSObject
/// 只读检查 TikTok 容器中的液态玻璃配置（不写目标文件、不复制样本/报告）。
+ (ZBResult *)inspectWithLog:(NSMutableString *)log;
/// 还原旧版本留下的 TikTok 原始配置备份。
+ (ZBResult *)restoreLog:(NSMutableString *)log;
@end

#pragma mark - 企业微信（com.tencent.ww，5.0.16 Solarium 开关）

@interface ZBWeComStore : NSObject
/// 只读检查当前状态（不写文件）；info[@"enabled"] 表示 ForceEnabled 是否为 -1（已开启液态玻璃）。
+ (ZBResult *)inspectWithLog:(NSMutableString *)log;
/// enabled=YES 追加 WWKLegacyUIKitAppearanceForceEnabled=-1；NO 追加 1（强制回退旧外观）。
+ (ZBResult *)setEnabled:(BOOL)enabled log:(NSMutableString *)log;
/// 还原企业微信外观为关闭状态（追加 ForceEnabled=1，保留后来追加的其他配置条目）。
+ (ZBResult *)restoreLog:(NSMutableString *)log;
@end

NS_ASSUME_NONNULL_END
