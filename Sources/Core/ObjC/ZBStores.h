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

#pragma mark - X（com.atebits.Tweetie2，12.53 七项灰度与官方高光入口）

@interface ZBXStore : NSObject
/// 只读检查全部 X 账号；account 为空时默认选择当前登录账号或首个可读取账号。
+ (ZBResult *)inspectLog:(NSMutableString *)log account:(nullable NSString *)account;
/// 按账号开启/关闭：开启写入七项布尔灰度与兼容字符串；当前登录账号同步本机偏好（官方高光默认关闭）。
+ (ZBResult *)setEnabled:(BOOL)enabled account:(nullable NSString *)account log:(NSMutableString *)log;
/// 按字段恢复指定账号首次操作前的原始设置与本地偏好。
+ (ZBResult *)restoreLog:(NSMutableString *)log account:(nullable NSString *)account;
@end

#pragma mark - Messenger（com.facebook.Messenger 共享配置）

@interface ZBMessengerStore : NSObject
/// 只读检查 Messenger 共享 AppGroup 内的本地覆盖状态。
+ (ZBResult *)inspectWithLog:(NSMutableString *)log;
/// 只合并 mobileconfig/mc_overrides.json 中组 102680 的参数 176（floating_tab_bar_interactions）。
+ (ZBResult *)setEnabled:(BOOL)enabled log:(NSMutableString *)log;
/// 恢复首次操作前的底栏覆盖，保留其他灰度当前值。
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

#pragma mark - TikTok（com.zhiliaoapp.musically / com.ss.iphone.ugc.Ame，48.3.0）

@interface ZBTikTokStore : NSObject
/// 只读检查 TikTok 启动快照、Libra groupData 与辅助缓存状态（不写目标文件）。
+ (ZBResult *)inspectWithLog:(NSMutableString *)log;
+ (ZBResult *)inspectWithLog:(NSMutableString *)log bundle:(nullable NSString *)bundle;
/// 同步启用/关闭：同一个 SQLite 事务内更新 groupData、persistDataKey 与 chunk/元数据。
+ (ZBResult *)setEnabled:(BOOL)enabled log:(NSMutableString *)log;
+ (ZBResult *)setEnabled:(BOOL)enabled bundle:(nullable NSString *)bundle log:(NSMutableString *)log;
/// 按首次基线恢复两个玻璃开关；没有新基线时回退清理旧版遗留备份。
+ (ZBResult *)restoreLog:(NSMutableString *)log;
+ (ZBResult *)restoreLog:(NSMutableString *)log bundle:(nullable NSString *)bundle;
@end

#pragma mark - Facebook（com.facebook.Facebook，591.0.0 共享配置）

@interface ZBFacebookStore : NSObject
/// 只读检查 Facebook 共享 AppGroup 内的本地覆盖状态。
+ (ZBResult *)inspectWithLog:(NSMutableString *)log;
/// 只合并 mobileconfig/mc_overrides.json 组 80843 的参数 0、139。
+ (ZBResult *)setEnabled:(BOOL)enabled log:(NSMutableString *)log;
/// 恢复首次操作前的两项底栏覆盖，保留其他灰度当前值。
+ (ZBResult *)restoreLog:(NSMutableString *)log;
@end

#pragma mark - Instagram（com.burbn.instagram，459.1.0）

@interface ZBInstagramStore : NSObject
/// 只读检查 Instagram 共享容器内已登录账号的配置；account 为空时默认选择首个可读账号。
+ (ZBResult *)inspectLog:(NSMutableString *)log account:(nullable NSString *)account;
/// 按账号写入本地底栏覆盖：style 2 = 系统原生（默认），1 = Instagram 自制；关闭写 0。
+ (ZBResult *)setEnabled:(BOOL)enabled style:(long long)style account:(nullable NSString *)account
                      log:(NSMutableString *)log;
/// 恢复指定账号首次操作前的本地覆盖；account 为空时选择首个可读账号。
+ (ZBResult *)restoreLog:(NSMutableString *)log account:(nullable NSString *)account;
@end

#pragma mark - YouTube（com.google.ios.youtube，21.51.1 冷配置实验标志）

@interface ZBYouTubeStore : NSObject
/// 只读检查 [coldConfigGroup]data 中实验标志 0x2ba0165 / 0x2ba0166 的状态。
+ (ZBResult *)inspectWithLog:(NSMutableString *)log;
/// enabled=YES 写入 enable=true、style=2（clear）；NO 写入 enable=false、style=0。
+ (ZBResult *)setEnabled:(BOOL)enabled log:(NSMutableString *)log;
/// 还原首次操作前的实验标志值（保留服务器后续更新的其他配置）；无当前文件时回退备份归档。
+ (ZBResult *)restoreLog:(NSMutableString *)log;
@end

#pragma mark - 腾讯视频（com.tencent.live4iphone，9.05.10 折叠屏身份覆盖）

@interface ZBTencentVideoStore : NSObject
/// 只读检查偏好键 iOS_folable_iphone_platform_str 是否与当前设备 hw.machine 匹配。
+ (ZBResult *)inspectWithLog:(NSMutableString *)log;
/// enabled=YES 写入覆盖键为当前设备机型；NO 移除覆盖键（关闭但不还原）。
+ (ZBResult *)setEnabled:(BOOL)enabled log:(NSMutableString *)log;
/// 按首次基线恢复该键原始状态（原值或移除）；基线绑定容器。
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

#pragma mark - Spotify（com.spotify.client，9.2.10 调研与实验性注入）

@interface ZBSpotifyStore : NSObject
/// 只读扫描 Spotify 数据容器与 App Group 容器，搜索 is_liquid_glass_tab_bar_enabled 等远程配置关键字，
/// 将报告、文件清单与命中样本导出到本 App Documents/SpotifyProbe/；同时报告当前 RC 注入状态。
+ (ZBResult *)probeLog:(NSMutableString *)log;
/// 实验性写入（enabled=NO 等价于 restoreLog）：备份后向 remote-config GranularConfiguration、
/// PersistentCache properties.bin、NSURLCache 响应体与偏好 plist 写入底栏玻璃开关=true。
+ (ZBResult *)setEnabled:(BOOL)enabled log:(NSMutableString *)log;
/// 按首次注入前保存的 manifest 与原始备份还原所有被写入文件。
+ (ZBResult *)restoreLog:(NSMutableString *)log;
@end

NS_ASSUME_NONNULL_END
