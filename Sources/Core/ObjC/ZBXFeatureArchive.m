//
//  ZBXFeatureArchive.m
//  直板也要玻璃 —— X 12.53 TFSFeatureSwitches 灰度归档读写
//
//  移植自 GlassAssistant 2.1.0（build 36，ssdsl0126，GPL-3.0-or-later）的
//  Sources/XFeatureArchive.m。原实现通过 GLText 做本地化，本项目直接使用中文文案。
//

#import "ZBXFeatureArchive.h"
#import <CoreFoundation/CoreFoundation.h>
#import <dlfcn.h>

NSString *const ZBXGlassMainKey = @"ios_liquid_glass_redesign_enabled";
NSString *const ZBXGlassSecondKey = @"dummy_test1";
NSString *const ZBXGlassNoHighlightsKey = @"ios_liquid_glass_tab_bar_no_highlights_enabled";
NSString *const ZBXGlassHighlightsSettingKey = @"ios_liquid_glass_tab_bar_highlights_setting_enabled";
NSString *const ZBXGlassQuickComposerKey = @"ios_liquid_glass_redesign_quick_composer_enabled";
NSString *const ZBXGlassPostZoomKey = @"ios_liquid_glass_post_zoom_enabled";
NSString *const ZBXGlassScrollStepsKey = @"ios_liquid_glass_coverage_scroll_steps_enabled";
NSString *const ZBXGlassJetfuelKey = @"ios_jetfuel_liquid_glass_enabled";

static NSArray<NSString *> *ZBXExtensionKeys(void) {
    return @[ZBXGlassQuickComposerKey, ZBXGlassPostZoomKey, ZBXGlassScrollStepsKey, ZBXGlassJetfuelKey];
}
static BOOL ZBXIsBool(id value) {
    return value && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
}
static CFTypeID (*ZBXUIDType)(void);
static uint32_t (*ZBXUIDValueFn)(CFTypeRef);
static CFTypeRef (*ZBXUIDCreateFn)(CFAllocatorRef, uint32_t);
static BOOL ZBXFail(NSError **error, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"XGlassArchive" code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
    return NO;
}
static BOOL ZBXUIDReady(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ZBXUIDType = dlsym(RTLD_DEFAULT, "_CFKeyedArchiverUIDGetTypeID");
        ZBXUIDValueFn = dlsym(RTLD_DEFAULT, "_CFKeyedArchiverUIDGetValue");
        ZBXUIDCreateFn = dlsym(RTLD_DEFAULT, "_CFKeyedArchiverUIDCreate");
    });
    return ZBXUIDType && ZBXUIDValueFn && ZBXUIDCreateFn;
}
static BOOL ZBXIsUID(id value) {
    return value && ZBXUIDReady() && CFGetTypeID((__bridge CFTypeRef)value) == ZBXUIDType();
}
static id ZBXUID(NSUInteger value) {
    return CFBridgingRelease(ZBXUIDCreateFn(kCFAllocatorDefault, (uint32_t)value));
}
static NSString *ZBXSecondValue(void) {
    // 来自 X 12.49 的本地第二条件校验，字符串只作为灰度值使用。
    static NSString *value;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSData *data = [[NSData alloc] initWithBase64EncodedString:@"N2QyNUhJZlh1NmNoaGQyRUx6R0VsS0c4ckNucGowaHBfaWZfeW91X2FyZV9yZWFkaW5nX3RoaXNfeW91X2hhdmVfdG9vX211Y2hfZnJlZV90aW1lX2dldF9hX2pvYl9hbmRfZm9sbG93X21ubWl0eXVzaGtpbl9vbl94XyU+W1t8LiVgPi99OjxfO15dI0AtPiYjPiwpeyMoJF4j" options:0];
        value = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    });
    return value;
}

@interface ZBXArchiveGraph : NSObject
@property (nonatomic, strong) NSMutableDictionary *plist;
@property (nonatomic, strong) NSMutableArray *objects;
@property (nonatomic, strong) NSMutableDictionary *root;
@property (nonatomic, strong) NSDictionary *config;
@property (nonatomic, strong) NSDictionary *overrides;
@property (nonatomic, strong) NSDictionary<NSString *, id> *configValues;
@property (nonatomic, strong) NSDictionary<NSString *, id> *overrideValues;
@property (nonatomic, copy) NSString *account;
- (id)resolve:(id)reference;
- (id)add:(id)object;
- (NSDictionary *)referencesInDictionary:(id)reference error:(NSError **)error;
- (instancetype)initWithData:(NSData *)data error:(NSError **)error;
@end

@implementation ZBXArchiveGraph

- (id)resolve:(id)reference {
    if (!ZBXIsUID(reference)) return nil;
    uint32_t index = ZBXUIDValueFn((__bridge CFTypeRef)reference);
    return index < self.objects.count ? self.objects[index] : nil;
}

- (id)add:(id)object {
    [self.objects addObject:object];
    return ZBXUID(self.objects.count - 1);
}

- (NSString *)className:(NSDictionary *)object {
    id type = [self resolve:object[@"$class"]];
    return [type isKindOfClass:NSDictionary.class] ? type[@"$classname"] : nil;
}

- (NSDictionary *)referencesInDictionary:(id)reference error:(NSError **)error {
    id value = [self resolve:reference];
    if (![value isKindOfClass:NSDictionary.class] ||
        ![@[@"NSDictionary", @"NSMutableDictionary"] containsObject:[self className:value]]) {
        ZBXFail(error, @"X 灰度字典类型不支持");
        return nil;
    }
    NSArray *keys = value[@"NS.keys"], *values = value[@"NS.objects"];
    if (![keys isKindOfClass:NSArray.class] || ![values isKindOfClass:NSArray.class] || keys.count != values.count) {
        ZBXFail(error, @"X 灰度字典引用不完整");
        return nil;
    }
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < keys.count; i++) {
        id key = [self resolve:keys[i]], object = [self resolve:values[i]];
        if (![key isKindOfClass:NSString.class] || !object || result[key]) {
            ZBXFail(error, @"X 灰度字典含有无效或重复的键");
            return nil;
        }
        result[key] = values[i];
    }
    return result;
}

- (instancetype)initWithData:(NSData *)data error:(NSError **)error {
    if (!(self = [super init])) return nil;
    if (!ZBXUIDReady()) { ZBXFail(error, @"当前系统无法保留 X 归档引用"); return nil; }
    if (!data.length || data.length > 16 * 1024 * 1024) { ZBXFail(error, @"X 灰度文件为空或过大"); return nil; }
    id p = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListMutableContainersAndLeaves format:NULL error:error];
    if (![p isKindOfClass:NSDictionary.class] || ![p[@"$archiver"] isEqual:@"NSKeyedArchiver"] ||
        ![p[@"$objects"] isKindOfClass:NSArray.class] || [p[@"$objects"] count] > 100000 ||
        ![p[@"$top"] isKindOfClass:NSDictionary.class]) {
        ZBXFail(error, @"不是支持的 X 灰度归档");
        return nil;
    }
    self.plist = p;
    self.objects = p[@"$objects"];
    id root = [self resolve:p[@"$top"][@"root"]];
    if (![root isKindOfClass:NSDictionary.class] ||
        ![@[@"TFSFeatureSwitches", @"TFSFeatureSwitchesPersistable"] containsObject:[self className:root]]) {
        ZBXFail(error, @"X 灰度归档的根类型不支持");
        return nil;
    }
    self.root = root;
    self.account = [self resolve:root[@"accountID"]];
    self.config = [self resolve:root[@"config"]];
    if (![self.account isKindOfClass:NSString.class] || !self.account.length ||
        ![self.config isKindOfClass:NSDictionary.class] || ![[self className:self.config] isEqual:@"TFSFeatureSwitchesConfig"]) {
        ZBXFail(error, @"X 账号或灰度配置不完整");
        return nil;
    }
    self.configValues = [self referencesInDictionary:self.config[@"values"] error:error];
    if (!self.configValues) return nil;
    id overrides = [self resolve:root[@"overrideConfig"]];
    if (overrides && ![overrides isEqual:@"$null"]) {
        if (![overrides isKindOfClass:NSDictionary.class] || ![[self className:overrides] isEqual:@"TFSFeatureSwitchesConfig"]) {
            ZBXFail(error, @"X 覆盖配置的类型不支持");
            return nil;
        }
        self.overrides = overrides;
        self.overrideValues = [self referencesInDictionary:overrides[@"values"] error:error];
        if (!self.overrideValues) return nil;
    } else {
        self.overrideValues = @{};
    }
    return self;
}

- (id)rawValueForKey:(NSString *)key error:(NSError **)error {
    id reference = self.overrideValues[key] ?: self.configValues[key];
    if (!reference) return nil;
    id wrapper = [self resolve:reference];
    if (![wrapper isKindOfClass:NSDictionary.class] || ![[self className:wrapper] isEqual:@"TFSFeatureSwitchesValue"]) {
        ZBXFail(error, @"X 目标开关的值类型不支持");
        return nil;
    }
    id raw = [self resolve:wrapper[@"value"]];
    if (([key isEqual:ZBXGlassMainKey] && ![raw isKindOfClass:NSNumber.class]) ||
        ([key isEqual:ZBXGlassSecondKey] && ![raw isKindOfClass:NSString.class]) ||
        (([key isEqual:ZBXGlassNoHighlightsKey] || [key isEqual:ZBXGlassHighlightsSettingKey] ||
          [ZBXExtensionKeys() containsObject:key]) && !ZBXIsBool(raw))) {
        ZBXFail(error, @"X 目标开关的原始值无法识别");
        return nil;
    }
    return raw;
}

- (id)classReference:(NSString *)name {
    for (NSUInteger i = 0; i < self.objects.count; i++) {
        id object = self.objects[i];
        if ([object isKindOfClass:NSDictionary.class] && [object[@"$classname"] isEqual:name]) return ZBXUID(i);
    }
    return [self add:@{@"$classname": name, @"$classes": @[name, @"NSObject"]}];
}

- (void)replaceOverrides:(NSDictionary<NSString *, id> *)references {
    NSMutableArray *keys = [NSMutableArray array], *values = [NSMutableArray array];
    for (NSString *key in [references.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        [keys addObject:[self add:key]];
        [values addObject:references[key]];
    }
    id dictionary = [self add:@{@"NS.keys": keys, @"NS.objects": values, @"$class": [self classReference:@"NSDictionary"]}];
    NSMutableDictionary *config = self.overrides ? [self.overrides mutableCopy] : [NSMutableDictionary dictionary];
    if (!self.overrides) {
        config[@"$class"] = self.config[@"$class"];
        for (NSString *field in @[@"embeddedDarkmoded", @"featureSwitchesVersion", @"ceolAllowlist", @"createdOn",
                                  @"featureSetToken", @"experimentsVersion", @"settingsVersion"]) {
            config[field] = ZBXUID(0);
        }
    }
    config[@"values"] = dictionary;
    self.root[@"overrideConfig"] = [self add:config];
}

// 导入原始目标值的引用闭包，避免归档重新编号后恢复到错误对象。
- (id)importObject:(id)object from:(ZBXArchiveGraph *)source mapping:(NSMutableDictionary *)mapping depth:(NSUInteger)depth {
    if (depth > 100) return nil;
    if (ZBXIsUID(object)) {
        NSNumber *index = @(ZBXUIDValueFn((__bridge CFTypeRef)object));
        if (mapping[index]) return mapping[index];
        id original = [source resolve:object];
        if (!original) return nil;
        id reference = [self add:@"$null"];
        mapping[index] = reference;
        id copied = [self importObject:original from:source mapping:mapping depth:depth + 1];
        if (!copied) return nil;
        self.objects[ZBXUIDValueFn((__bridge CFTypeRef)reference)] = copied;
        return reference;
    }
    if ([object isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *copy = [NSMutableDictionary dictionary];
        for (NSString *key in object) {
            id v = [self importObject:object[key] from:source mapping:mapping depth:depth + 1];
            if (!v) return nil;
            copy[key] = v;
        }
        return copy;
    }
    if ([object isKindOfClass:NSArray.class]) {
        NSMutableArray *copy = [NSMutableArray array];
        for (id entry in object) {
            id v = [self importObject:entry from:source mapping:mapping depth:depth + 1];
            if (!v) return nil;
            [copy addObject:v];
        }
        return copy;
    }
    return object;
}

- (NSData *)encoded:(NSError **)error {
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:self.plist
                                                             format:NSPropertyListBinaryFormat_v1_0
                                                            options:0 error:error];
    if (data && ![[ZBXArchiveGraph alloc] initWithData:data error:error]) return nil;
    return data;
}

@end

@implementation ZBXFeatureArchive

+ (NSDictionary *)stateFromData:(NSData *)data error:(NSError **)error {
    ZBXArchiveGraph *g = [[ZBXArchiveGraph alloc] initWithData:data error:error];
    if (!g) return nil;
    NSError *failure = nil;
    id main = [g rawValueForKey:ZBXGlassMainKey error:&failure];
    id second = [g rawValueForKey:ZBXGlassSecondKey error:&failure];
    id noHighlights = [g rawValueForKey:ZBXGlassNoHighlightsKey error:&failure];
    id highlightSetting = [g rawValueForKey:ZBXGlassHighlightsSettingKey error:&failure];
    BOOL extensionsReady = YES;
    for (NSString *key in ZBXExtensionKeys()) {
        id raw = [g rawValueForKey:key error:&failure];
        if (!g.overrideValues[key] || ![raw boolValue]) extensionsReady = NO;
    }
    if (failure) {
        if (error) *error = failure;
        return nil;
    }
    BOOL primary = [main boolValue], secondary = [second isEqual:ZBXSecondValue()];
    BOOL highlightsReady = g.overrideValues[ZBXGlassNoHighlightsKey] && g.overrideValues[ZBXGlassHighlightsSettingKey] &&
        [noHighlights boolValue] && [highlightSetting boolValue];
    BOOL baseOverridesReady = g.overrideValues[ZBXGlassMainKey] && g.overrideValues[ZBXGlassSecondKey] &&
        primary && secondary;
    return @{@"account": g.account, @"mainEnabled": @(primary), @"secondEnabled": @(secondary),
             @"enabled": @(primary && secondary),
             @"highlightsOverridesReady": @(highlightsReady), @"extensionsOverridesReady": @(extensionsReady),
             @"configurationReady": @(baseOverridesReady && highlightsReady && extensionsReady)};
}

+ (NSData *)patchData:(NSData *)data enabled:(BOOL)enabled error:(NSError **)error {
    if (![self stateFromData:data error:error]) return nil;
    ZBXArchiveGraph *g = [[ZBXArchiveGraph alloc] initWithData:data error:error];
    NSMutableDictionary *references = [g.overrideValues mutableCopy];
    NSMutableDictionary *targets = [@{ZBXGlassMainKey: @(enabled)} mutableCopy];
    if (enabled) {
        targets[ZBXGlassSecondKey] = ZBXSecondValue();
        // 两项同为 true 才开放官方高光入口；实际高光由本机偏好决定。
        targets[ZBXGlassNoHighlightsKey] = @YES;
        targets[ZBXGlassHighlightsSettingKey] = @YES;
        for (NSString *key in ZBXExtensionKeys()) targets[key] = @YES;
    }
    BOOL changed = NO;
    for (NSString *key in targets) {
        id current = [g rawValueForKey:key error:NULL], target = targets[key];
        if (references[key] && [current isEqual:target] && (![target isKindOfClass:NSNumber.class] || ZBXIsBool(current))) continue;
        // 新建包装对象，避免改动其他键共享的布尔引用。
        references[key] = [g add:@{@"value": [g add:target], @"$class": [g classReference:@"TFSFeatureSwitchesValue"]}];
        changed = YES;
    }
    if (!changed) return data;
    [g replaceOverrides:references];
    return [g encoded:error];
}

+ (NSData *)restoreData:(NSData *)data original:(NSData *)original
      highlightsOriginal:(NSData *)highlightsOriginal
      extensionsOriginal:(NSData *)extensionsOriginal
                   error:(NSError **)error {
    ZBXArchiveGraph *g = [[ZBXArchiveGraph alloc] initWithData:data error:error];
    ZBXArchiveGraph *old = [[ZBXArchiveGraph alloc] initWithData:original error:error];
    ZBXArchiveGraph *highlights = [[ZBXArchiveGraph alloc] initWithData:highlightsOriginal error:error];
    ZBXArchiveGraph *extensions = [[ZBXArchiveGraph alloc] initWithData:extensionsOriginal error:error];
    if (!g || !old || !highlights || !extensions) return nil;
    if (![g.account isEqual:old.account] || ![g.account isEqual:highlights.account] || ![g.account isEqual:extensions.account]) {
        ZBXFail(error, @"X 备份与当前账号不匹配");
        return nil;
    }
    NSMutableDictionary *references = [g.overrideValues mutableCopy];
    NSMutableDictionary *mapping = [NSMutableDictionary dictionary];
    NSMutableDictionary *highlightMapping = [NSMutableDictionary dictionary];
    NSMutableDictionary *extensionMapping = [NSMutableDictionary dictionary];
    NSArray *keys = [@[ZBXGlassMainKey, ZBXGlassSecondKey, ZBXGlassNoHighlightsKey, ZBXGlassHighlightsSettingKey]
                     arrayByAddingObjectsFromArray:ZBXExtensionKeys()];
    for (NSString *key in keys) {
        BOOL highlight = [key isEqual:ZBXGlassNoHighlightsKey] || [key isEqual:ZBXGlassHighlightsSettingKey];
        BOOL extension = [ZBXExtensionKeys() containsObject:key];
        ZBXArchiveGraph *source = highlight ? highlights : extension ? extensions : old;
        id value = source.overrideValues[key];
        if (!value) {
            [references removeObjectForKey:key];
            continue;
        }
        id copy = [g importObject:value from:source
                          mapping:highlight ? highlightMapping : extension ? extensionMapping : mapping
                            depth:0];
        if (!copy) {
            ZBXFail(error, @"X 原始开关的引用无法恢复");
            return nil;
        }
        references[key] = copy;
    }
    if (!references.count && !old.overrides) [g.root removeObjectForKey:@"overrideConfig"];
    else [g replaceOverrides:references];
    NSData *out = [g encoded:error];
    return out && [self stateFromData:out error:error] ? out : nil;
}

@end
