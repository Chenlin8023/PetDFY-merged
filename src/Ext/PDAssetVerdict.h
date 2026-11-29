//
//  PDAssetVerdict.h — 「素材包是否配套」判定
//
//  背景：deb 内 PetDFY.bundle/asset-spec.json 登记的是
//        PetDFY-assets-2fe80e3eb2385c84.zip（16,044,995 B，
//        sha256 204fdc04…2c85d9）。实机若换成别的资产包
//        （例如 Pal-AI-Lab 上游的 models/tables schema），
//        身体能画、五官与部分装扮会缺失，且表面上没有任何报错。
//
#import <Foundation/Foundation.h>

/// 判定结果：
///   ok       BOOL     是否与 1.2.1 的绘制路径配套
///   root     NSString 实际使用的素材根
///   schema   NSString "feat" / "models-tables" / "unknown"
///   detail   NSString 可直接给人看的一句话
///   missing  NSArray  缺失的关键文件（相对素材根）
NSDictionary *PDAssetVerdict(void);
