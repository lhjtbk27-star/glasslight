//
//  ISBBuiltinModules.m
//  IoSBosed —— 内置模块的自注册（类比 LSPosed 的 xposed_init 清单）
//
//  每个目标 App 在此登记一个处理块，块内转发给对应的 ZB*Store。登记发生在 +load，
//  因此 Swift 侧只需按 moduleID 做一次 ISBModuleRegistry.perform 统一分发，取代原来
//  run(module:action:) 的大 switch。动作与 store 方法的映射逐条对应原 switch，行为等价。
//

#import "ISBModule.h"
#import "ZBStores.h"

/// 标准模块：inspect/enable/disable/restore 四连，映射到 inspectWithLog: / setEnabled:log: /
/// restoreLog:，且支持 disable。涵盖 QQ / 微信 / X / 京东 / 微博 / 淘宝。
#define ISB_REGISTER_STD(mid, bundle, Klass)                                              \
    [ISBModuleRegistry registerModuleID:(mid) bundleIDs:@[(bundle)] supportsDisable:YES   \
        handler:^ISBResult *(ISBAction action, ISBContext *ctx) {                         \
            NSMutableString *log = ctx.log;                                               \
            switch (action) {                                                             \
                case ISBActionInspect: return [Klass inspectWithLog:log];                 \
                case ISBActionEnable:  return [Klass setEnabled:YES log:log];             \
                case ISBActionDisable: return [Klass setEnabled:NO log:log];              \
                case ISBActionRestore: return [Klass restoreLog:log];                     \
            }                                                                             \
            return [Klass inspectWithLog:log];                                            \
        }]

@interface ISBBuiltinModules : NSObject
@end

@implementation ISBBuiltinModules

+ (void)load {
    @autoreleasepool {
        ISB_REGISTER_STD(@"qq",     @"com.tencent.mqq",          ZBQQStore);
        ISB_REGISTER_STD(@"wechat", @"com.tencent.xin",          ZBWeChatStore);
        ISB_REGISTER_STD(@"x",      @"com.atebits.Tweetie2",     ZBXStore);
        ISB_REGISTER_STD(@"jd",     @"com.360buy.jdmobile",      ZBJDStore);
        ISB_REGISTER_STD(@"weibo",  @"com.sina.weibo",           ZBWeiboStore);
        ISB_REGISTER_STD(@"taobao", @"com.taobao.taobao4iphone", ZBTaobaoStore);

        // 企业微信：标准四连；关闭时优先还原原始备份（setToggle 先走 restore），无备份时 disable 追加强制回退值 1。
        ISB_REGISTER_STD(@"wecom",  @"com.tencent.ww",           ZBWeComStore);

        // 哔哩哔哩：国内 / 国际版同逻辑、不同包名；disable 与 restore 都走 restore:YES（与原 switch 一致）。
        // 目标包名必须由模块配置显式给出（module.bundleID），缺配置时直接报错，不再按 variant 猜测。
        ISBModuleHandler biliHandler = ^ISBResult *(ISBAction action, ISBContext *ctx) {
            NSString *bundle = ctx.bundleID;
            if (!bundle.length) {
                return ISBRes(NO, @"哔哩哔哩模块缺少包名配置，未执行操作", @"未配置 bundleID", nil);
            }
            NSMutableString *log = ctx.log;
            switch (action) {
                case ISBActionInspect: return [ZBBiliStore inspectBundle:bundle log:log];
                case ISBActionEnable:  return [ZBBiliStore performBundle:bundle restore:NO log:log];
                case ISBActionDisable:
                case ISBActionRestore: return [ZBBiliStore performBundle:bundle restore:YES log:log];
            }
            return [ZBBiliStore inspectBundle:bundle log:log];
        };
        [ISBModuleRegistry registerModuleID:@"bili"     bundleIDs:@[@"tv.danmaku.bilianime"] supportsDisable:NO handler:biliHandler];
        [ISBModuleRegistry registerModuleID:@"biliIntl" bundleIDs:@[@"com.bilibili.inter"]   supportsDisable:NO handler:biliHandler];

        // 大众点评：disable 与 restore 都走 restore（与原 switch 一致）。
        [ISBModuleRegistry registerModuleID:@"dp" bundleIDs:@[@"com.dianping.dpscope"] supportsDisable:NO
            handler:^ISBResult *(ISBAction action, ISBContext *ctx) {
                NSMutableString *log = ctx.log;
                switch (action) {
                    case ISBActionInspect: return [ZBDPStore inspectLog:log];
                    case ISBActionEnable:  return [ZBDPStore applyLog:log];
                    case ISBActionDisable:
                    case ISBActionRestore: return [ZBDPStore restoreLog:log];
                }
                return [ZBDPStore inspectLog:log];
            }];

        // 小红书：enable 带变体（0=全局 / 1=直板优化）；支持「关闭但不还原」——无备份时走 disableLog 兜底。
        [ISBModuleRegistry registerModuleID:@"xhs" bundleIDs:@[@"com.xingin.discover"] supportsDisable:YES
            handler:^ISBResult *(ISBAction action, ISBContext *ctx) {
                NSMutableString *log = ctx.log;
                switch (action) {
                    case ISBActionInspect: return [ZBXHSStore inspectWithLog:log];
                    case ISBActionEnable:  return [ZBXHSStore applyMode:ctx.variant log:log];
                    case ISBActionDisable: return [ZBXHSStore disableLog:log];
                    case ISBActionRestore: return [ZBXHSStore restoreLog:log];
                }
                return [ZBXHSStore inspectWithLog:log];
            }];

        // TikTok：enable 带变体（0=全开 / 1=仅底栏），但当前版本暂不生效，enable 直接拒绝且不写任何文件；
        // disable 与 restore 都走 restore（与原 switch 一致）。
        [ISBModuleRegistry registerModuleID:@"tiktok" bundleIDs:@[@"com.zhiliaoapp.musically"] supportsDisable:NO
            handler:^ISBResult *(ISBAction action, ISBContext *ctx) {
                NSMutableString *log = ctx.log;
                switch (action) {
                    case ISBActionInspect: return [ZBTikTokStore inspectWithLog:log];
                    case ISBActionEnable:
                        return ISBRes(NO, @"TikTok 液态玻璃暂不生效，本次未写入任何文件",
                                      @"已跳过 TikTok 写入（当前版本暂不生效）", @{@"enabled": @NO});
                    case ISBActionDisable:
                    case ISBActionRestore: return [ZBTikTokStore restoreLog:log];
                }
                return [ZBTikTokStore inspectWithLog:log];
            }];
    }
}

@end

#undef ISB_REGISTER_STD
