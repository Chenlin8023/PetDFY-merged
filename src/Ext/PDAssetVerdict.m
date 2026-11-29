//
//  PDAssetVerdict.m — 素材包配套性判定
//
//  判据（全部来自二进制与资产包的实测结构，不猜）：
//    1) 1.2.1 的绘制路径读 model.json 的 feat 段：
//         feat.eyes[eyeL|eyeR] = { ball[4], iris[], lash[], lidFit[], rimFit[] }
//       以及 sprite 名 `up_eyeL` / `happy_eyeL` / `love_eyeL` / `surprised_eyeL`
//       / `neutral_mouth`（WNPainter 里按前缀拼出来）。
//    2) Pal-AI-Lab 上游那份只有 models{maid,cape,...} + tables{faces,MOOD,MOUTH,...}，
//       没有 feat，也没有任何 *_eyeL / *_mouth 贴图 —— 用它就"身体正常、五官缺失"。
//
//  实测样本：
//    配套包  live/model.json 顶层含 feat；originals/tex 下有 *_eyeL.png 等
//    不配套  live/model.json 顶层只有 version/tables/models/upstreamCommit
//
#import "PDAssetVerdict.h"
#import "PDJailbreak.h"
#import "PDBoot.h"

static BOOL PDPathIsDir(NSString *p) {
    BOOL isDir = NO;
    return [[NSFileManager defaultManager] fileExistsAtPath:p isDirectory:&isDir] && isDir;
}

static NSDictionary *PDLoadJSONDict(NSString *path) {
    NSData *d = [NSData dataWithContentsOfFile:path];
    if (d.length == 0) return nil;
    id json = [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL];
    return [json isKindOfClass:[NSDictionary class]] ? json : nil;
}

NSDictionary *PDAssetVerdict(void) {
    NSString *root = [PDAssetBundleRoots() firstObject] ?: @"/var/mobile/Xfy";

    NSDictionary *model = PDLoadJSONDict([root stringByAppendingPathComponent:@"live/model.json"])
                       ?: PDLoadJSONDict([root stringByAppendingPathComponent:@"originals/model.json"]);

    NSString *schema = @"unknown";
    BOOL hasFeat = NO, hasTables = NO, hasModels = NO;
    if (model) {
        hasFeat   = [model[@"feat"]   isKindOfClass:[NSDictionary class]];
        hasTables = [model[@"tables"] isKindOfClass:[NSDictionary class]];
        hasModels = [model[@"models"] isKindOfClass:[NSDictionary class]];
        schema = hasFeat ? @"feat" : (hasModels || hasTables ? @"models-tables" : @"unknown");
    }

    // 关键贴图探针（只看存在性，代价极小）
    NSMutableArray *missing = [NSMutableArray array];
    NSString *tex = [root stringByAppendingPathComponent:@"originals/tex"];
    NSArray *probe = @[ @"happy_eyeL.png", @"up_eyeL.png", @"neutral_mouth.png" ];
    BOOL anyEye = NO, anyMouth = NO;
    for (NSString *name in probe) {
        BOOL exists = [[NSFileManager defaultManager]
                       fileExistsAtPath:[tex stringByAppendingPathComponent:name]];
        if (!exists) [missing addObject:[@"originals/tex/" stringByAppendingString:name]];
        if ([name hasSuffix:@"eyeL.png"] && exists) anyEye = YES;
        if ([name hasSuffix:@"mouth.png"] && exists) anyMouth = YES;
    }

    BOOL ok = (model != nil) && hasFeat && (anyEye || anyMouth);

    NSMutableString *detail = [NSMutableString string];
    if (!model) {
        [detail appendString:@"素材根里没有 model.json（素材没导入或路径不对）"];
    } else if (!hasFeat) {
        [detail appendFormat:@"素材版面不配套：model.json 是 %@ schema（缺 feat 段）→ 五官/表情不会出现，部分服装也会缺贴图", schema];
    } else if (!ok) {
        [detail appendString:@"model.json 有 feat，但缺眼睛/嘴的贴图（贴图目录不完整）"];
    } else {
        [detail appendString:@"素材包与 1.2.1 配套"];
    }

    PDInitLog(@"[assets] root=%@ schema=%@ feat=%d tables=%d models=%d missing=%lu → %@",
              root, schema, (int)hasFeat, (int)hasTables, (int)hasModels,
              (unsigned long)missing.count, detail);

    return @{ @"ok": @(ok),
              @"root": root ?: @"",
              @"schema": schema,
              @"detail": [detail copy],
              @"missing": [missing copy] };
}
