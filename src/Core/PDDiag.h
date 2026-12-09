//
//  PDDiag.h — 落盘诊断日志
//
//  为什么：设置页的「素材已就绪」是 PreferenceBundle 按基包里的
//  asset-manifest.json / .asset-state 算出来的，不代表 ZIP 真的导入成功。
//  要判断 dylib 是否注入、资源根选到哪、渲染器是否初始化成功，
//  必须看 SpringBoard 里本插件的日志。
//
//  这里同时 NSLog + 追加写文件，用户可以直接把
//  <数据目录>/petdfy-diag.log 发出来，不依赖终端过滤。
//

#pragma once

#import <Foundation/Foundation.h>
#import <stdarg.h>
#import <stdio.h>
#import <unistd.h>
#import "PDJailbreak.h"

static inline NSString *PDDiagLogPath(void) {
    static NSString *path;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        /* 与 PDOverlayController 的 PDDiag 共用同一个文件。
         * 之前两个出口（overlay 写 petdfy-diag.txt，聊天侧写 petdfy-diag.log），
         * 排障时必须同时拿两个文件才能拼出完整链路，经常缺一半。 */
        path = @"/var/mobile/Media/petdfy-diag.txt";
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:path]) {
            [fm createFileAtPath:path contents:nil attributes:nil];
        }
        // 简单截断：超过 512KB 就清空，避免无限增长
        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:NULL];
        if ([attrs[NSFileSize] unsignedLongLongValue] > 512 * 1024) {
            [fm removeItemAtPath:path error:NULL];
            [fm createFileAtPath:path contents:nil attributes:nil];
        }
    });
    return path;
}

static inline void PDDiagLog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (!msg) return;

    /* 同前缀限流：`show step1..13` 这类每秒循环的刷屏会把有用行挤掉。
     * 同一前缀（前 14 字符）2 秒内只写一条。 */
    static NSMutableDictionary<NSString *, NSNumber *> *sPrefixAt;
    static dispatch_once_t onceTok;
    dispatch_once(&onceTok, ^{ sPrefixAt = [NSMutableDictionary dictionary]; });
    NSString *prefix = msg.length > 14 ? [msg substringToIndex:14] : msg;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    /* 主线程每秒都在写，voice 队列也会写；NSMutableDictionary 不是线程安全的，
     * 并发读改写会偶发 SIGSEGV。这里必须加锁（曾与语音 ready 后的崩溃同时段）。 */
    @synchronized (sPrefixAt) {
        NSNumber *last = sPrefixAt[prefix];
        if (last && now - last.doubleValue < 2.0) return;
        sPrefixAt[prefix] = @(now);
    }

    NSString *line = [NSString stringWithFormat:@"%.0f pid=%d %@\n",
                      now, (int)getpid(), msg];
    FILE *f = fopen([PDDiagLogPath() fileSystemRepresentation], "a");
    if (!f) return;
    fputs(line.UTF8String, f);
    fclose(f);
}
