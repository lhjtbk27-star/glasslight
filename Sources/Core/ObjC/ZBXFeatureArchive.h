//
//  ZBXFeatureArchive.h
//  直板也要玻璃 —— X 12.53 TFSFeatureSwitches 灰度归档读写
//
//  移植自 GlassAssistant 2.1.0（build 36，ssdsl0126，GPL-3.0-or-later）的
//  Sources/XFeatureArchive.h / XFeatureArchive.m：
//    * 校验并读写 NSKeyedArchiver 归档中的 overrideConfig.values；
//    * 管理七项液态玻璃布尔灰度与兼容字符串 dummy_test1；
//    * 支持按字段恢复原始覆盖，保留其他灰度与服务端配置。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const ZBXGlassMainKey;
extern NSString *const ZBXGlassSecondKey;
extern NSString *const ZBXGlassNoHighlightsKey;
extern NSString *const ZBXGlassHighlightsSettingKey;
extern NSString *const ZBXGlassQuickComposerKey;
extern NSString *const ZBXGlassPostZoomKey;
extern NSString *const ZBXGlassScrollStepsKey;
extern NSString *const ZBXGlassJetfuelKey;

@interface ZBXFeatureArchive : NSObject
/// 解析账号归档并返回主开关、兼容字符串、高光入口及扩展灰度的状态。
+ (nullable NSDictionary *)stateFromData:(NSData *)data error:(NSError **)error;
/// 开启时写入七项布尔灰度与兼容字符串；关闭时仅把主开关写为 false。
+ (nullable NSData *)patchData:(NSData *)data enabled:(BOOL)enabled error:(NSError **)error;
/// 按字段恢复原始覆盖：主开关与兼容字符串取 original，高光两项取 highlightsOriginal，其余扩展取 extensionsOriginal。
+ (nullable NSData *)restoreData:(NSData *)data original:(NSData *)original
              highlightsOriginal:(NSData *)highlightsOriginal
              extensionsOriginal:(NSData *)extensionsOriginal
                           error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
