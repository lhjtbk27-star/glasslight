//
//  ZBWeComStore.m
//  直板也要玻璃 —— 企业微信（com.tencent.ww）液态玻璃（Solarium）开关
//
//  背景：企业微信 5.0.16 用 SDK 27（Xcode 2710 / iphoneos27.1）编译，系统默认渲染
//  Liquid Glass；但 WWKSolariumCompatibility 会在非折叠屏上 patch UIKitCore 私有标志
//  _UISolariumEnabled / _UISMCBarsEnabled 为 0，强行回退旧外观。该回退由
//  WeAppCoreSDK 的 MemoryMappedKV（Documents/MMappedKV/mmkv.default）中的两个 int32 键控制：
//    WWKLegacyUIKitAppearanceForceEnabled：-1 开启液态玻璃 / 1 强制回退 / 缺失跟随设备
//    WWKLegacyUIKitAppearanceCrashCount：崩溃计数（-1 时启动流程不再读写它）
//  开启 = 向 mmkv.default 末尾追加 ForceEnabled = -1（32 位 varint：FF FF FF FF 0F），
//  同步更新 .crc 的 m_crcDigest 与 m_actualSize；文件为 mmap 映射，大小保持 16384 B 不变。
//
//  真机实测格式（2026-12-17，企业微信 5.0.16 / iOS 27.3）：
//    主文件：[u32 0（保留）][u32 0x07ffffff（数据头）][条目…]，条目从 offset 8 开始，
//            blob = data[4 .. 4+actualSize)，CRC32(zlib) = crc32(blob) 存于 .crc 偏移 0x00。
//    条目：  [varint 键长][key UTF-8][varint 值长][值]；重复键后者覆盖前者（追加式日志）。
//    值：    int32 以 32 位 varint 存储（0/1 为 1 字节，-1 为 5 字节 FF FF FF FF 0F）。
//    .crc：  128 字节 MMKVMetaInfo：0x00 crcDigest、0x04 version=4、0x08 sequence、
//            0x20 actualSize(u64)、0x28 lastActualSize、0x30 lastCRCDigest、0x78 flags。
//            企业微信正常追加时只更新 crcDigest 与 actualSize（sequence 保持 1），本模块同样处理。
//
//  备份与还原（2026-12-18 修正）：
//    * 只在首次写入前保存一份基线快照 Documents/Backups/WeCom/state.plist，记录容器路径与原始字节；
//      同一容器后续开关不再新建/覆盖备份。容器变化（卸载重装）时归档旧基线并重建。
//    * 开启/关闭/还原都只在 append-only 日志末尾追加 ForceEnabled（-1 开 / 1 关），
//      不再用旧快照整文件覆盖，避免吞掉企业微信后来追加的其他配置条目。
//

#import "ZBStores.h"
#import "ZBBackend.h"
#import <zlib.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <signal.h>
#import <unistd.h>
#import <string.h>

static NSString *const kWeComBundle = @"com.tencent.ww";
static NSString *const kWCForceKey = @"WWKLegacyUIKitAppearanceForceEnabled";
static const NSUInteger kWCDataHeaderSize = 8;   // [u32 保留][u32 0x07ffffff]
static const uint32_t kWCBlobMagic = 0x07ffffff;

#pragma mark - 小工具

static NSString *WCDocs(void) {
    return NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
}

static uint32_t WCReadU32(const uint8_t *p) { uint32_t v = 0; memcpy(&v, p, 4); return v; }
static uint64_t WCReadU64(const uint8_t *p) { uint64_t v = 0; memcpy(&v, p, 8); return v; }
static void WCWriteU32(uint8_t *p, uint32_t v) { memcpy(p, &v, 4); }
static void WCWriteU64(uint8_t *p, uint64_t v) { memcpy(p, &v, 8); }

/// 是否有指定名字的进程在运行（企业微信主进程名 wework）。
static BOOL WCHasProcess(const char *name) {
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0 };
    size_t size = 0;
    if (sysctl(mib, 4, NULL, &size, NULL, 0) != 0 || size == 0) return NO;
    uint8_t *buf = malloc(size);
    if (!buf) return NO;
    BOOL found = NO;
    if (sysctl(mib, 4, buf, &size, NULL, 0) == 0) {
        struct kinfo_proc *procs = (struct kinfo_proc *)buf;
        size_t count = size / sizeof(struct kinfo_proc);
        for (size_t i = 0; i < count; i++) {
            const char *comm = procs[i].kp_proc.p_comm;
            if (comm && strstr(comm, name)) { found = YES; break; }
        }
    }
    free(buf);
    return found;
}

/// LEB128 varint 读取（兼容 32/64 位与负 int32 的 10 字节符号扩展写法）。
static BOOL WCReadVarint(const uint8_t *p, NSUInteger len, NSUInteger *off, uint64_t *out) {
    uint64_t v = 0; int shift = 0;
    while (*off < len && shift < 70) {
        uint8_t b = p[(*off)++];
        if (shift < 64) v |= (uint64_t)(b & 0x7f) << shift;
        if (!(b & 0x80)) { if (out) *out = v; return YES; }
        shift += 7;
    }
    return NO;
}

static void WCAppendVarint(NSMutableData *m, uint32_t v) {
    uint8_t buf[5]; NSUInteger n = 0;
    do {
        uint8_t b = (uint8_t)(v & 0x7f);
        v >>= 7;
        if (v) b |= 0x80;
        buf[n++] = b;
    } while (v);
    [m appendBytes:buf length:n];
}

/// 把存储的值字节解析成 int32（32 位 varint 截断）。
static BOOL WCInt32FromValue(const uint8_t *val, NSUInteger vlen, int32_t *out) {
    if (!val || vlen == 0 || vlen > 10) return NO;
    NSUInteger off = 0; uint64_t v = 0;
    if (!WCReadVarint(val, vlen, &off, &v)) return NO;
    if (off != vlen) return NO;
    *out = (int32_t)(uint32_t)v;
    return YES;
}

#pragma mark - KV 解析与读写

/// 解析条目区 [start, end)；visit 返回 NO 可中止解析。结构完整（恰好消费到 end）才返回 YES。
static BOOL WCVisitEntries(const uint8_t *p, NSUInteger start, NSUInteger end,
                           BOOL (^visit)(NSString *key, const uint8_t *val, NSUInteger vlen)) {
    NSUInteger off = start;
    while (off < end) {
        uint64_t klen = 0, vlen = 0;
        if (!WCReadVarint(p, end, &off, &klen)) return NO;
        if (klen == 0 || klen > 0x2000 || off + klen > end) return NO;
        NSString *key = [[NSString alloc] initWithBytes:p + off length:(NSUInteger)klen encoding:NSUTF8StringEncoding];
        if (!key.length) return NO;
        off += (NSUInteger)klen;
        if (!WCReadVarint(p, end, &off, &vlen)) return NO;
        if (vlen > 0x100000 || off + vlen > end) return NO;
        if (visit && !visit(key, p + off, (NSUInteger)vlen)) return NO;
        off += (NSUInteger)vlen;
    }
    return off == end;
}

/// 从主文件 + .crc 解析出的有效状态。
@interface WCKVSnapshot : NSObject
@property (nonatomic, strong) NSData *data;
@property (nonatomic, strong) NSData *meta;
@property (nonatomic, strong) NSString *dataPath;
@property (nonatomic, strong) NSString *metaPath;
@property (nonatomic, assign) uint64_t actualSize;
@property (nonatomic, assign) uint32_t crcDigest;
@property (nonatomic, assign) BOOL forcePresent;
@property (nonatomic, assign) int32_t forceValue;
@property (nonatomic, assign) BOOL crashPresent;
@property (nonatomic, assign) int32_t crashValue;
@property (nonatomic, assign) NSUInteger entryCount;
@end

@implementation WCKVSnapshot
@end

static NSString *WCMMapDir(NSString *container) {
    return [container stringByAppendingPathComponent:@"Documents/MMappedKV"];
}

/// 定位容器并授权（hotd0g 优先），失败时把原因写进 log 并返回 nil。
static NSString *WCOpenContainer(NSMutableString *log) {
    ZBBackend *be = [ZBBackend shared];
    NSString *container = [be containerForBundle:kWeComBundle log:log];
    if (!container.length) return nil;
    int64_t tok = [be grantAccess:container];
    [log appendFormat:@"企业微信容器：%@，grant=%lld（route=%@）\n", container, (long long)tok, [be lastRoute] ?: @"?"];
    if (tok < 0) return nil;
    [be grantAccess:WCMMapDir(container)];
    return container;
}

/// 读取并校验 MMappedKV；任何结构/CRC 异常都返回 nil，并把原因写进 error。
static WCKVSnapshot *WCLoadSnapshot(NSString *container, NSMutableString *log, NSString **error) {
    NSString *mmapDir = WCMMapDir(container);
    NSString *dataPath = [mmapDir stringByAppendingPathComponent:@"mmkv.default"];
    NSString *metaPath = [dataPath stringByAppendingString:@".crc"];
    NSData *data = ZBReadData(dataPath, nil);
    NSData *meta = ZBReadData(metaPath, nil);
    if (!data.length || !meta.length) {
        if (error) *error = [NSString stringWithFormat:@"未找到企业微信的 MMappedKV 配置（%@）\n请先安装并打开企业微信一次，再完全退出后重试。", mmapDir];
        return nil;
    }
    if (data.length < kWCDataHeaderSize || meta.length < 0x80) {
        if (error) *error = [NSString stringWithFormat:@"mmkv 文件长度异常（data=%lu meta=%lu）", (unsigned long)data.length, (unsigned long)meta.length];
        return nil;
    }
    const uint8_t *d = data.bytes, *m = meta.bytes;
    uint32_t crc = WCReadU32(m + 0x00);
    uint32_t ver = WCReadU32(m + 0x04);
    uint64_t actual = WCReadU64(m + 0x20);
    if (WCReadU32(d + 4) != kWCBlobMagic) {
        if (error) *error = [NSString stringWithFormat:@"mmkv.default 数据头不是已知格式（0x%08x），已停止以免破坏配置", WCReadU32(d + 4)];
        return nil;
    }
    if (actual < 4 || actual > data.length - 4) {
        if (error) *error = [NSString stringWithFormat:@"mmkv.default 的 actualSize 异常（%llu / 文件 %lu B）", (unsigned long long)actual, (unsigned long)data.length];
        return nil;
    }
    uint32_t calc = (uint32_t)crc32(0L, d + 4, (uInt)actual);
    if (calc != crc) {
        if (error) *error = [NSString stringWithFormat:@"mmkv.default 的 CRC 校验不一致（meta=0x%08x 计算=0x%08x），已停止以免破坏配置", crc, calc];
        return nil;
    }

    WCKVSnapshot *snap = [WCKVSnapshot new];
    snap.data = data; snap.meta = meta; snap.dataPath = dataPath; snap.metaPath = metaPath;
    snap.actualSize = actual; snap.crcDigest = crc;

    __block NSUInteger count = 0;
    __block BOOL forcePresent = NO, crashPresent = NO;
    __block int32_t forceValue = 0, crashValue = 0;
    BOOL parseOK = WCVisitEntries(d, kWCDataHeaderSize, 4 + (NSUInteger)actual,
                                  ^BOOL(NSString *key, const uint8_t *val, NSUInteger vlen) {
        count++;
        int32_t iv = 0;
        if ([key isEqualToString:kWCForceKey]) {
            if (WCInt32FromValue(val, vlen, &iv)) { forcePresent = YES; forceValue = iv; }
        } else if ([key isEqualToString:@"WWKLegacyUIKitAppearanceCrashCount"]) {
            if (WCInt32FromValue(val, vlen, &iv)) { crashPresent = YES; crashValue = iv; }
        }
        return YES;
    });
    if (!parseOK) {
        if (error) *error = @"mmkv.default 条目结构解析失败（文件可能正在写入或版本已变化），已停止以免破坏配置";
        return nil;
    }
    snap.entryCount = count;
    snap.forcePresent = forcePresent; snap.forceValue = forceValue;
    snap.crashPresent = crashPresent; snap.crashValue = crashValue;

    [log appendFormat:@"mmkv.default：%lu B，actualSize=%llu，version=%u，sequence=%u，CRC=0x%08x（校验一致），共 %lu 条条目\n",
                      (unsigned long)data.length, (unsigned long long)actual, ver, WCReadU32(m + 0x08), crc, (unsigned long)count];
    [log appendFormat:@"当前状态：%@；%@\n",
                      forcePresent ? [NSString stringWithFormat:@"ForceEnabled=%d", forceValue] : @"ForceEnabled 未设置（跟随设备）",
                      crashPresent ? [NSString stringWithFormat:@"CrashCount=%d", crashValue] : @"CrashCount 未设置"];
    return snap;
}

/// 最后一次 ForceEnabled 是否为 -1（即已开启液态玻璃）。
static BOOL WCSnapshotIsEnabled(WCKVSnapshot *snap) {
    return snap.forcePresent && snap.forceValue == -1;
}

#pragma mark - 备份（单份基线，归属当前容器）

static NSString *WCBackupRoot(void) {
    return ZBBackupDir(@"WeCom");
}

static NSString *WCStatePath(void) {
    return [WCBackupRoot() stringByAppendingPathComponent:@"state.plist"];
}

static NSDictionary *WCLoadState(void) {
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:WCStatePath()];
    if (![d isKindOfClass:NSDictionary.class]) return nil;
    if (![d[@"container"] isKindOfClass:NSString.class]) return nil;
    if (![d[@"data"] isKindOfClass:NSData.class] || ![d[@"meta"] isKindOfClass:NSData.class]) return nil;
    return d;
}

/// 旧备份属于另一次安装（企业微信被卸载重装、容器 UUID 变化）时改名归档，避免写进新容器。
static void WCArchiveStaleState(NSMutableString *log) {
    NSString *path = WCStatePath();
    if (!ZBFileExists(path)) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dst = [WCBackupRoot() stringByAppendingPathComponent:
                     [NSString stringWithFormat:@"state-stale-%@.plist", ZBTimestamp()]];
    if ([fm moveItemAtPath:path toPath:dst error:nil]) {
        [log appendFormat:@"旧备份属于另一次企业微信安装，已归档到 %@\n", dst.lastPathComponent];
    } else {
        [fm removeItemAtPath:path error:nil];
    }
}

/// 首次写入前保存原始数据；同一容器只保留这一份基线，后续开关不再新增/覆盖备份。
static BOOL WCEnsureBaseline(WCKVSnapshot *snap, NSString *container, NSMutableString *log) {
    NSDictionary *state = WCLoadState();
    if (state) {
        if ([state[@"container"] isEqualToString:container]) return YES;
        WCArchiveStaleState(log);
    } else if (ZBFileExists(WCStatePath())) {
        WCArchiveStaleState(log);
    }
    NSDictionary *fresh = @{
        @"container": container,
        @"created": ZBTimestamp(),
        @"data": snap.data,
        @"meta": snap.meta,
    };
    NSData *sd = [NSPropertyListSerialization dataWithPropertyList:fresh
                                                            format:NSPropertyListBinaryFormat_v1_0
                                                           options:0 error:nil];
    if (!sd || ![sd writeToFile:WCStatePath() atomically:YES]) return NO;
    [log appendFormat:@"已保存企业微信原始配置备份：%@\n", WCStatePath()];
    return YES;
}

#pragma mark - 写入核心

/// 向 mmkv.default 末尾追加一个 int32 键值（值按 32 位 varint 编码），同步更新 .crc。
/// snapshot 需已经过 WCLoadSnapshot 校验；写入后回读校验，失败回滚到 snapshot。
static ZBResult *WCApplyInt32(WCKVSnapshot *snap, NSString *key, uint32_t rawValue, NSMutableString *log) {
    NSData *keyData = [key dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *entry = [NSMutableData data];
    WCAppendVarint(entry, (uint32_t)keyData.length);
    [entry appendData:keyData];
    NSMutableData *val = [NSMutableData data];
    WCAppendVarint(val, rawValue);
    WCAppendVarint(entry, (uint32_t)val.length);
    [entry appendData:val];

    uint64_t actual = snap.actualSize;
    NSUInteger newActual = (NSUInteger)actual + entry.length;
    NSUInteger newEnd = 4 + newActual;
    if (newEnd > snap.data.length) {
        return ZBRes(NO, [NSString stringWithFormat:@"企业微信配置空间不足（已用 %llu B，还需 %lu B，文件仅 %lu B），本次未写入。", (unsigned long long)actual, (unsigned long)entry.length, (unsigned long)snap.data.length], log, nil);
    }

    // 组装新数据与元信息
    NSMutableData *newData = [snap.data mutableCopy];
    [newData replaceBytesInRange:NSMakeRange(4 + (NSUInteger)actual, entry.length) withBytes:entry.bytes length:entry.length];
    uint32_t newCrc = (uint32_t)crc32(0L, newData.bytes + 4, (uInt)newActual);
    NSMutableData *newMeta = [snap.meta mutableCopy];
    WCWriteU32((uint8_t *)newMeta.mutableBytes + 0x00, newCrc);
    WCWriteU64((uint8_t *)newMeta.mutableBytes + 0x20, newActual);

    // 写入（先 data 后 meta）并回读校验，失败回滚
    NSString *dataPath = snap.dataPath, *metaPath = snap.metaPath;
    if (!ZBWriteData(dataPath, newData, nil)) {
        return ZBRes(NO, @"写入 mmkv.default 失败，原文件未改动", log, nil);
    }
    if (!ZBWriteData(metaPath, newMeta, nil)) {
        ZBWriteData(dataPath, snap.data, nil);
        return ZBRes(NO, @"写入 mmkv.default.crc 失败（已回滚数据文件）", log, nil);
    }
    NSData *verifyData = ZBReadData(dataPath, nil), *verifyMeta = ZBReadData(metaPath, nil);
    BOOL ok = [verifyData isEqualToData:newData] && [verifyMeta isEqualToData:newMeta];
    [log appendFormat:@"写入：末尾追加 %@ = 0x%08x（%lu B），actualSize %llu → %lu，CRC 0x%08x → 0x%08x\n",
                      key, rawValue, (unsigned long)entry.length, (unsigned long long)actual, (unsigned long)newActual,
                      snap.crcDigest, newCrc];
    [log appendFormat:@"回读校验：data=%@ meta=%@\n", [verifyData isEqualToData:newData] ? @"一致" : @"不一致",
                      [verifyMeta isEqualToData:newMeta] ? @"一致" : @"不一致"];
    if (!ok) {
        ZBWriteData(dataPath, snap.data, nil);
        ZBWriteData(metaPath, snap.meta, nil);
        return ZBRes(NO, @"回读校验不一致，已恢复原文件", log, nil);
    }
    return ZBRes(YES, @"", log, @{@"backup": WCStatePath()});
}

#pragma mark - 模块实现

@implementation ZBWeComStore

+ (ZBResult *)inspectWithLog:(NSMutableString *)log {
    NSString *container = WCOpenContainer(log);
    if (!container.length) return ZBRes(NO, @"未找到企业微信数据容器（com.tencent.ww），请确认已安装企业微信", log, @{@"enabled": @NO});
    NSString *error = nil;
    WCKVSnapshot *snap = WCLoadSnapshot(container, log, &error);
    if (!snap) return ZBRes(NO, error ?: @"读取企业微信配置失败", log, @{@"enabled": @NO});

    BOOL enabled = WCSnapshotIsEnabled(snap);
    NSDictionary *state = WCLoadState();
    NSString *backupText = @"无";
    if (state) {
        backupText = [state[@"container"] isEqualToString:container] ? @"已保存（属于当前安装）" : @"旧安装遗留（下次写入时归档）";
    }
    [log appendFormat:@"备份：%@\n", backupText];

    NSString *stateText = nil;
    if (!snap.forcePresent) {
        stateText = @"跟随设备（默认，非折叠屏回退旧外观）";
    } else if (snap.forceValue == -1) {
        stateText = @"已开启液态玻璃（关闭旧外观回退）";
    } else if (snap.forceValue == 1) {
        stateText = @"已关闭液态玻璃（强制回退旧外观）";
    } else {
        stateText = [NSString stringWithFormat:@"ForceEnabled=%d（未知取值，按未开启处理）", snap.forceValue];
    }
    return ZBRes(YES, [NSString stringWithFormat:@"当前状态：%@", stateText], log, @{@"enabled": @(enabled)});
}

+ (ZBResult *)setEnabled:(BOOL)enabled log:(NSMutableString *)log {
    if (WCHasProcess("wework")) {
        return ZBRes(NO, @"企业微信正在运行，请先从多任务界面上滑完全退出后再试", log, nil);
    }
    NSString *container = WCOpenContainer(log);
    if (!container.length) return ZBRes(NO, @"未找到企业微信数据容器（com.tencent.ww），请确认已安装企业微信", log, nil);
    NSString *error = nil;
    WCKVSnapshot *snap = WCLoadSnapshot(container, log, &error);
    if (!snap) return ZBRes(NO, error ?: @"读取企业微信配置失败", log, nil);

    if (enabled) {
        if (WCSnapshotIsEnabled(snap)) {
            return ZBRes(YES, @"企业微信液态玻璃已处于开启状态，无需重复写入", log, @{@"enabled": @YES});
        }
        if (!WCEnsureBaseline(snap, container, log)) {
            return ZBRes(NO, @"无法保存企业微信原始配置备份，已停止修改", log, nil);
        }
        // -1：关闭旧外观回退，保留系统 Liquid Glass（uint32 全 1，32 位 varint = FF FF FF FF 0F）
        ZBResult *r = WCApplyInt32(snap, kWCForceKey, 0xFFFFFFFFu, log);
        if (!r.ok) return r;
        return ZBRes(YES, @"已开启企业微信液态玻璃，请重新打开企业微信查看效果", r.log, @{@"enabled": @YES, @"backup": WCStatePath()});
    }

    // 关闭：追加 ForceEnabled = 1（强制回退旧外观）。优先走还原（恢复原始文件），这里是兜底。
    if (snap.forcePresent && snap.forceValue == 1) {
        return ZBRes(YES, @"企业微信液态玻璃已处于关闭状态", log, @{@"enabled": @NO});
    }
    if (!WCEnsureBaseline(snap, container, log)) {
        return ZBRes(NO, @"无法保存企业微信原始配置备份，已停止修改", log, nil);
    }
    ZBResult *r = WCApplyInt32(snap, kWCForceKey, 1, log);
    if (!r.ok) return r;
    return ZBRes(YES, @"已关闭企业微信液态玻璃（强制回退旧外观），请重新打开企业微信", r.log, @{@"enabled": @NO, @"backup": WCStatePath()});
}

+ (ZBResult *)restoreLog:(NSMutableString *)log {
    if (WCHasProcess("wework")) {
        return ZBRes(NO, @"企业微信正在运行，请先从多任务界面上滑完全退出后再试", log, nil);
    }
    NSString *container = WCOpenContainer(log);
    if (!container.length) return ZBRes(NO, @"未找到企业微信数据容器（com.tencent.ww），请确认已安装企业微信", log, nil);

    NSDictionary *state = WCLoadState();
    if (!state) {
        if (ZBFileExists(WCStatePath())) {
            WCArchiveStaleState(log);
            return ZBRes(NO, @"企业微信原始备份格式无效，已归档；请重新关闭开关写入关闭值", log, nil);
        }
        return ZBRes(NO, @"没有找到企业微信的原始配置备份，无法还原", log, nil);
    }
    if (![state[@"container"] isEqualToString:container]) {
        // 备份属于另一次安装：不能把旧容器的快照写进新容器。归档旧备份，由上层回落 disable 写关闭值。
        WCArchiveStaleState(log);
        return ZBRes(NO, @"旧备份属于另一次企业微信安装，已归档；请重新关闭开关写入关闭值", log, nil);
    }

    NSString *error = nil;
    WCKVSnapshot *snap = WCLoadSnapshot(container, log, &error);
    if (!snap) return ZBRes(NO, error ?: @"读取企业微信配置失败", log, nil);
    if (snap.forcePresent && snap.forceValue == 1) {
        return ZBRes(YES, @"企业微信液态玻璃已处于关闭状态", log, @{@"enabled": @NO});
    }
    // 只追加 ForceEnabled = 1，保留企业微信在备份之后追加的其他配置条目，不整文件覆盖。
    ZBResult *r = WCApplyInt32(snap, kWCForceKey, 1, log);
    if (!r.ok) return r;
    return ZBRes(YES, @"已还原企业微信外观为关闭状态（保留后来追加的其他配置条目），请重新打开企业微信",
                 r.log, @{@"enabled": @NO, @"backup": WCStatePath()});
}

@end
