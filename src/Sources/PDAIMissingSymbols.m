//
//  PDAIMissingSymbols.m
//  补齐 PDChatService.m 里以带下划线名字 extern 的三个符号：
//
//      _PDAIToolDeclarations(void)
//      _PDAIRequestBody(prompt, history, tools, options, dataDirectory, error)
//      _PDAIImageRetryAllowed(endpoint, request, settings)
//
//  这三个符号在 build.046 里只有引用、没有实现，chained fixups 里登记为
//  flat-lookup 导入。dyld 加载 PetDFY.dylib 时：
//
//      symbol not found in flat namespace '__PDAIImageRetryAllowed'
//
//  绑定失败 → dlopen 返回 NULL → ellekit 静默跳过 → PDBootstrap 的 constructor
//  不执行 → petdfy-main-loaded.txt 不出现。这是 build.045/046 仍不出角色的根因。
//
//  实现约定（Assumed，依据调用点与偏好键）：
//    - 工具声明直接复用 PDDeviceToolDeclarations()（25 条 MCP 工具）。
//    - 请求体按 OpenAI Chat Completions 形状组装，服务地址/模型/密钥取
//      AIBaseURL / AIModel / AIAPIKey，服务端若给了完整 /chat/completions 地址则不重复拼接。
//    - 图片被拒重试由调用点先行限定（非 recovering、retryBytes 非空、sentImages 非空），
//      这里只做最后一道开关，默认放行。
//

#import <Foundation/Foundation.h>
#import <math.h>
#import "PetDFY.h"
#import "PDDeviceToolsDeclarations.h"
#import "PDDiag.h"
#import "PDJailbreak.h"

#pragma mark - _PDAIToolDeclarations

id _PDAIToolDeclarations(void) {
    NSArray *deviceTools = PDDeviceToolDeclarations();
    NSMutableArray *tools = [NSMutableArray array];
    if ([deviceTools isKindOfClass:[NSArray class]]) {
        [tools addObjectsFromArray:deviceTools];
    }

    NSMutableSet *names = [NSMutableSet set];
    for (NSDictionary *tool in tools) {
        NSString *name = tool[@"function"][@"name"];
        if ([name isKindOfClass:[NSString class]]) [names addObject:name];
    }

    NSArray *petTools = @[
        @{
            @"type": @"function",
            @"function": @{
                @"name": @"pet_say",
                @"description": @"让桌宠通过气泡向用户说话。",
                @"parameters": @{
                    @"type": @"object",
                    @"properties": @{
                        @"script": @{
                            @"type": @"array",
                            @"items": @{
                                @"type": @"object",
                                @"properties": @{
                                    @"text": @{@"type": @"string"},
                                    @"hold": @{@"type": @"number"}
                                },
                                @"required": @[@"text"]
                            }
                        },
                        @"index": @{@"type": @"integer"},
                        @"dropped": @{@"type": @"array", @"items": @{@"type": @"string"}}
                    },
                    @"required": @[@"script"]
                }
            }
        },
        @{
            @"type": @"function",
            @"function": @{
                @"name": @"pet_ask",
                @"description": @"让桌宠通过气泡向用户提问并显示选项。",
                @"parameters": @{
                    @"type": @"object",
                    @"properties": @{
                        @"question": @{@"type": @"string"},
                        @"options": @{@"type": @"array", @"items": @{@"type": @"string"}},
                        @"allowOwnAnswer": @{@"type": @"boolean"}
                    },
                    @"required": @[@"question"]
                }
            }
        },
        @{
            @"type": @"function",
            @"function": @{
                @"name": @"end_turn",
                @"description": @"结束当前回合。",
                @"parameters": @{@"type": @"object", @"properties": @{}}
            }
        }
    ];

    for (NSDictionary *tool in petTools) {
        NSString *name = tool[@"function"][@"name"];
        if (![names containsObject:name]) {
            [tools addObject:tool];
            [names addObject:name];
        }
    }
    return [tools copy];
}

#pragma mark - _PDAIImageRetryAllowed

BOOL _PDAIImageRetryAllowed(id endpoint, id request, id settings) {
    // 用户关了图片重试就拒绝；其余情况放行（调用点已做三重前置判断）。
    id flag = PDAIPreference(@"AIImageRetry", nil);
    if ([flag isKindOfClass:[NSNumber class]]) return [flag boolValue];
    if ([flag isKindOfClass:[NSString class]]) return [(NSString *)flag boolValue];
    return YES;
}

static NSString *PDAIJSONValueType(id value) {
    if (!value) return @"nil";
    if (value == [NSNull null]) return @"NSNull";
    return NSStringFromClass([value class]) ?: @"unknown";
}

static NSHashTable *PDAIJSONActiveContainers(void) {
    NSPointerFunctionsOptions options = NSPointerFunctionsStrongMemory |
                                       NSPointerFunctionsObjectPointerPersonality;
    return [NSHashTable hashTableWithOptions:options];
}

static NSString *PDAIFirstInvalidJSONTypeImpl(id value, NSHashTable *active,
                                                NSUInteger depth) {
    if (!value || value == [NSNull null] || [value isKindOfClass:[NSString class]]) {
        return nil;
    }
    if ([value isKindOfClass:[NSNumber class]]) {
        return isfinite([(NSNumber *)value doubleValue]) ? nil : PDAIJSONValueType(value);
    }
    if (depth >= 64) return @"nesting depth exceeded";

    if ([value isKindOfClass:[NSArray class]]) {
        if ([active containsObject:value]) return @"cyclic container";
        [active addObject:value];
        for (id item in (NSArray *)value) {
            NSString *invalid = PDAIFirstInvalidJSONTypeImpl(item, active, depth + 1);
            if (invalid) {
                [active removeObject:value];
                return invalid;
            }
        }
        [active removeObject:value];
        return nil;
    }

    if ([value isKindOfClass:[NSDictionary class]]) {
        if ([active containsObject:value]) return @"cyclic container";
        [active addObject:value];
        for (id key in (NSDictionary *)value) {
            if (![key isKindOfClass:[NSString class]]) {
                [active removeObject:value];
                return PDAIJSONValueType(key);
            }
            NSString *invalid = PDAIFirstInvalidJSONTypeImpl(((NSDictionary *)value)[key],
                                                              active, depth + 1);
            if (invalid) {
                [active removeObject:value];
                return invalid;
            }
        }
        [active removeObject:value];
        return nil;
    }

    return PDAIJSONValueType(value);
}

static NSString *PDAIFirstInvalidJSONType(id value, NSHashTable *active,
                                           NSUInteger depth) {
    @try {
        return PDAIFirstInvalidJSONTypeImpl(value, active, depth);
    } @catch (__unused NSException *exception) {
        return @"diagnostic exception";
    }
}

static NSString *PDAISafeDiagnosticText(NSString *text) {
    if (!text.length) return @"unknown";
    text = [text stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    text = [text stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    return text.length > 160 ? [text substringToIndex:160] : text;
}

static NSError *PDAIJSONEncodingError(NSString *invalidType) {
    NSMutableDictionary *info = [@{
        NSLocalizedDescriptionKey: @"请求内容无法编码为 JSON。"
    } mutableCopy];
    if (invalidType.length) {
        info[NSLocalizedFailureReasonErrorKey] =
            [NSString stringWithFormat:@"JSON 值类型：%@", invalidType];
    }
    return [NSError errorWithDomain:@"com.susudear.petdfy.chat"
                                code:16
                            userInfo:info];
}

#pragma mark - _PDAIRequestBody

static NSString *PDAIResolveEndpoint(void) {
    NSString *base = PDAIString(PDAIPreference(@"AIBaseURL", @""));
    if (![base isKindOfClass:[NSString class]]) return nil;
    base = [base stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!base.length) return nil;

    NSString *lower = [base lowercaseString];
    if ([lower containsString:@"/chat/completions"]) return base;

    NSString *prefix = [lower hasPrefix:@"http://"] || [lower hasPrefix:@"https://"] ? @"" : @"https://";
    NSString *url = [prefix stringByAppendingString:base];
    while ([url hasSuffix:@"/"]) url = [url substringToIndex:url.length - 1];
    return [url stringByAppendingString:@"/chat/completions"];
}

// [Chenlin8023] 历史 user 事件里的 images（JPEG NSData 数组）转成
// Chat Completions 的图文混排 content parts（data URI）。
// 原版请求组装在此处携带图片；还原版忽略 images 导致图片永远到不了模型。
static NSArray *PDAIImageContentParts(NSString *text, NSArray *images) {
    NSMutableArray *parts = [NSMutableArray array];
    if ([text isKindOfClass:[NSString class]] && text.length) {
        [parts addObject:@{ @"type": @"text", @"text": text }];
    }
    /* 条目两态：NSData（内存内新图）或 NSString（历史落盘后的 base64，
     * 见 PDChatService.persistHistory 的 PDJSONSafeValue）。 */
    for (id item in images) {
        NSString *b64 = nil;
        if ([item isKindOfClass:[NSData class]]) {
            if ([(NSData *)item length] == 0) continue;
            b64 = [(NSData *)item base64EncodedStringWithOptions:0];
        } else if ([item isKindOfClass:[NSString class]]) {
            if ([(NSString *)item length] == 0) continue;
            b64 = item;
        } else {
            continue;
        }
        NSString *uri = [NSString stringWithFormat:@"data:image/jpeg;base64,%@", b64];
        [parts addObject:@{ @"type": @"image_url",
                            @"image_url": @{ @"url": uri } }];
    }
    return parts.count ? [parts copy] : nil;
}

/* 请求前修复 tool_calls 配对：build-77 实机崩溃在 recordTool 落盘前中断，
 * conversation.json 里留下「assistant 带 tool_calls、没有对应 tool 回执」的
 * 孤儿消息；此后每个请求都被供应商以 400 "insufficient tool messages" 拒绝。
 * 这里只修复请求副本：为缺失的 tool_call_id 合成「调用被中断」回执，配对回执
 * 紧跟其 assistant 消息，丢弃无主 tool 回执；不改写磁盘历史，也不丢调用声明。 */
static NSDictionary *PDAIAssistantWithoutToolCalls(NSDictionary *message) {
    NSMutableDictionary *copy = [message mutableCopy];
    [copy removeObjectForKey:@"tool_calls"];
    return [copy copy];
}

static NSArray *PDAIRepairToolCallMessages(NSArray *messages) {
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:[messages count]];
    NSUInteger synthesized = 0;
    NSUInteger dropped = 0;
    NSUInteger stripped = 0;

    for (NSUInteger i = 0; i < messages.count; i++) {
        id item = messages[i];
        if (![item isKindOfClass:[NSDictionary class]]) {
            dropped++;
            continue;
        }
        NSDictionary *message = item;
        NSString *role = message[@"role"];

        if ([role isEqualToString:@"tool"]) {
            dropped++;   // 没有前置 assistant tool_calls 认领
            continue;
        }

        id calls = message[@"tool_calls"];
        if (![role isEqualToString:@"assistant"] ||
            ![calls isKindOfClass:[NSArray class]] ||
            [(NSArray *)calls count] == 0) {
            [out addObject:message];
            continue;
        }

        NSMutableOrderedSet *expected = [NSMutableOrderedSet orderedSet];
        for (id call in (NSArray *)calls) {
            if (![call isKindOfClass:[NSDictionary class]]) continue;
            id callID = ((NSDictionary *)call)[@"id"];
            if ([callID isKindOfClass:[NSString class]] && [(NSString *)callID length]) {
                [expected addObject:callID];
            }
        }
        if (expected.count == 0) {
            id content = message[@"content"];
            BOOL hasContent = content && content != [NSNull null] &&
                !([content isKindOfClass:[NSString class]] && [(NSString *)content length] == 0);
            if (hasContent) [out addObject:PDAIAssistantWithoutToolCalls(message)];
            stripped++;
            continue;
        }

        [out addObject:message];

        NSMutableDictionary *found = [NSMutableDictionary dictionary];
        NSUInteger j = i + 1;
        while (j < messages.count) {
            id next = messages[j];
            if (![next isKindOfClass:[NSDictionary class]]) { j++; continue; }
            if (![((NSDictionary *)next)[@"role"] isEqualToString:@"tool"]) break;
            id callID = ((NSDictionary *)next)[@"tool_call_id"];
            if ([callID isKindOfClass:[NSString class]] &&
                [expected containsObject:callID] && !found[callID]) {
                found[callID] = next;
            } else {
                dropped++;
            }
            j++;
        }
        for (NSString *callID in expected) {
            NSDictionary *toolMessage = found[callID];
            if (!toolMessage) {
                synthesized++;
                toolMessage = @{
                    @"role": @"tool",
                    @"tool_call_id": callID,
                    @"content": @"{\"error\":\"tool call interrupted\"}",
                };
            }
            [out addObject:toolMessage];
        }
        i = j - 1;
    }

    if (synthesized || dropped || stripped) {
        PDDiagLog(@"[history-repair] synthesized=%lu dropped=%lu stripped=%lu",
                  (unsigned long)synthesized, (unsigned long)dropped,
                  (unsigned long)stripped);
    }
    return [out copy];
}

static NSArray *PDAIMessagesFromHistory(id history, NSString *prompt) {
    NSMutableArray *messages = [NSMutableArray array];
    NSMutableArray *toolImages = [NSMutableArray array];
    if ([history isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)history) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSString *role = PDAIString(((NSDictionary *)item)[@"role"]);
            if (!role.length) role = @"user";
            id content = ((NSDictionary *)item)[@"content"];
            if (!content) content = ((NSDictionary *)item)[@"text"];

            NSMutableDictionary *message = [NSMutableDictionary dictionaryWithObject:role forKey:@"role"];
            id toolCalls = ((NSDictionary *)item)[@"tool_calls"];
            if ([toolCalls isKindOfClass:[NSArray class]] && [(NSArray *)toolCalls count]) {
                message[@"tool_calls"] = toolCalls;
            }
            id toolCallID = ((NSDictionary *)item)[@"tool_call_id"];
            if ([toolCallID isKindOfClass:[NSString class]]) message[@"tool_call_id"] = toolCallID;
            id toolName = ((NSDictionary *)item)[@"name"];
            if ([toolName isKindOfClass:[NSString class]]) message[@"name"] = toolName;
            id reasoning = ((NSDictionary *)item)[@"reasoning_content"];
            if ([reasoning isKindOfClass:[NSString class]] && [reasoning length]) {
                message[@"reasoning_content"] = reasoning;
            }

            id images = ((NSDictionary *)item)[@"images"];
            BOOL hasImages = [images isKindOfClass:[NSArray class]] && [(NSArray *)images count] > 0;
            if (hasImages && [role isEqualToString:@"tool"]) {
                /* 截图等工具结果：tool 消息只能放文本，图片统一收集，稍后作为
                 * 一条用户图片消息附加，模型才真正“看得到”截图。 */
                [toolImages addObjectsFromArray:images];
                message[@"content"] = [content isKindOfClass:[NSString class]] ? content : @"";
            } else if (hasImages && [role isEqualToString:@"user"]) {
                NSString *body = [content isKindOfClass:[NSString class]] ? content : @"";
                NSArray *parts = PDAIImageContentParts(body, images);
                if (parts) message[@"content"] = parts;
            } else if (content && content != [NSNull null]) {
                message[@"content"] = content;
            } else if (content == [NSNull null]) {
                message[@"content"] = [NSNull null];
            }

            /* assistant tool_calls 消息即使 content 为 nil 也必须保留，
             * 否则下一轮请求会丢掉调用声明，只剩孤立的 tool 回执。 */
            if (message[@"content"] || message[@"tool_calls"] || message[@"tool_call_id"]) {
                [messages addObject:message];
            }
        }
    }
    if (toolImages.count) {
        NSArray *parts = PDAIImageContentParts(@"[以下是工具返回的截图]", toolImages);
        if (parts) {
            [messages addObject:@{ @"role": @"user", @"content": parts }];
        }
    }
    if ([prompt isKindOfClass:[NSString class]] && [(NSString *)prompt length]) {
        [messages addObject:@{ @"role": @"user", @"content": prompt }];
    }
    NSArray *repaired = PDAIRepairToolCallMessages(messages);
    if (!repaired.count) {
        repaired = @[ @{ @"role": @"user", @"content": @"" } ];
    }
    return repaired;
}

id _PDAIRequestBody(id prompt, id history, id tools, id options,
                    id dataDirectory, NSError **error) {
    if (error) *error = nil;
    NSString *endpoint = PDAIResolveEndpoint();
    if (!endpoint.length) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.susudear.petdfy.chat"
                                         code:13
                                     userInfo:@{NSLocalizedDescriptionKey:
                                                    @"AI 服务地址未配置（AIBaseURL 为空）。"}];
        }
        return nil;
    }

    NSString *model = PDAIString(PDAIPreference(@"AIModel", @""));
    if (!model.length) model = @"doubao-seed-1.6";

    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    body[@"model"] = model;
    body[@"messages"] = PDAIMessagesFromHistory(history, prompt);
    body[@"stream"] = @NO;

    if ([options isKindOfClass:[NSDictionary class]]) {
        id maxTokens = ((NSDictionary *)options)[@"maxTokens"];
        if ([maxTokens isKindOfClass:[NSNumber class]]) body[@"max_tokens"] = maxTokens;
    }
    if (!body[@"max_tokens"]) body[@"max_tokens"] = @(128000);

    if ([tools isKindOfClass:[NSArray class]] && [(NSArray *)tools count]) {
        body[@"tools"] = tools;
        body[@"tool_choice"] = @"auto";
    }

    NSError *jsonError = nil;
    NSData *payload = nil;
    NSString *invalidType = nil;
    BOOL validJSON = NO;
    @try {
        validJSON = [NSJSONSerialization isValidJSONObject:body];
        if (!validJSON) {
            invalidType = PDAIFirstInvalidJSONType(body, PDAIJSONActiveContainers(), 0);
        } else {
            payload = [NSJSONSerialization dataWithJSONObject:body
                                                      options:0
                                                        error:&jsonError];
        }
    } @catch (NSException *exception) {
        if (!invalidType) {
            invalidType = PDAIFirstInvalidJSONType(body, PDAIJSONActiveContainers(), 0);
        }
        NSString *exceptionName = PDAISafeDiagnosticText(exception.name);
        PDDiagLog(@"[request-json] exception=%@ invalidType=%@",
                  exceptionName, invalidType ?: @"unknown");
        if (error) *error = PDAIJSONEncodingError(invalidType ?: @"exception");
        return nil;
    }

    if (!validJSON || !payload) {
        if (!invalidType) {
            invalidType = PDAIFirstInvalidJSONType(body, PDAIJSONActiveContainers(), 0);
        }
        if (!invalidType) {
            invalidType = jsonError ? PDAISafeDiagnosticText(jsonError.domain) : @"unknown";
        }
        PDDiagLog(@"[request-json] failed valid=%@ type=%@ error=%@/%ld",
                  validJSON ? @"yes" : @"no",
                  invalidType ?: @"unknown",
                  jsonError.domain ?: @"none",
                  (long)jsonError.code);
        if (error) *error = PDAIJSONEncodingError(invalidType);
        return nil;
    }

    NSURL *url = [NSURL URLWithString:endpoint];
    if (!url) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.susudear.petdfy.chat"
                                         code:13
                                     userInfo:@{NSLocalizedDescriptionKey:
                                                    [NSString stringWithFormat:@"AI 服务地址无效：%@", endpoint]}];
        }
        return nil;
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"POST";
    request.HTTPBody = payload;
    request.timeoutInterval = 120.0;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];

    /* 原版认证（_PDLoadAIAPIKey @0x426b8 + _PDDataPath @0x42ca4 反编译）：
     * API key 存数据根下 `ai_provider_key` 文件（UTF-8，原版面板写入）。
     * 原版 dylib 里硬编码 /var/mobile/Library/Application Support/PetDFY，
     * roothide 转换器改写后变成 <jbroot>/var/mobile/...——源码版不经转换器，
     * 必须自己扫全部 jbroot 变体才能找到 full 包写入的 key 文件。
     * PDJailbreakExisting() 正好做这件事（PDJailbreak.h，已实测资产根生效）。
     *
     * build-59 diag16 定案：plain 路径 + dataDirectory 两条都找不到文件，
     * 请求已达中转站但无 Bearer → 401 API_KEY_REQUIRED。 */
    NSString *key = @"";
    NSString *keyPath = nil;

    /* ① 偏好面板写入位置（build-61 修复 diag18 定谳的结构性错配）：
     * 面板 PDStoreAIAPIKey → PDSecretFileURL(@"ai-provider-key") → 裸
     * PDDataPath()/ai-provider-key（连字符）。宠物侧原先只扫 ai_provider_key
     * （下划线，原版 full 包形态），与面板永不相交 → 用户面板填 key 仍 401。
     * 这里用全 jbroot 候选扫描面板那条「连字符」路径，使面板写什么宠物读什么。 */
    NSString *panelResolved = PDJailbreakExisting(
        @"/var/mobile/Library/Application Support/PetDFY/ai-provider-key");
    if (panelResolved) {
        keyPath = panelResolved;
        key = [NSString stringWithContentsOfFile:keyPath
                                        encoding:NSUTF8StringEncoding
                                           error:NULL] ?: @"";
    }

    /* ② 越狱根展开——原版数据目录的全 jbroot 候选（ai_provider_key 下划线） */
    if (![key length]) {
        NSString *jbResolved = PDJailbreakExisting(
            @"/var/mobile/Library/Application Support/PetDFY/ai_provider_key");
        if (jbResolved) {
            keyPath = jbResolved;
            key = [NSString stringWithContentsOfFile:keyPath
                                            encoding:NSUTF8StringEncoding
                                               error:NULL] ?: @"";
        }
    }

    /* ③ dataDirectory 参数（调用点传入，可能已含 jbroot）：先连字符后下划线 */
    if (![key length] &&
        [dataDirectory isKindOfClass:[NSString class]] && [(NSString *)dataDirectory length]) {
        for (NSString *fname in @[ @"ai-provider-key", @"ai_provider_key" ]) {
            NSString *cand = [(NSString *)dataDirectory stringByAppendingPathComponent:fname];
            NSString *v = [NSString stringWithContentsOfFile:cand
                                                    encoding:NSUTF8StringEncoding
                                                       error:NULL];
            if (v.length) { keyPath = cand; key = v; break; }
            if (!keyPath) keyPath = cand;  // 记录最后尝试路径供探针显示
        }
    }

    /* ④ dylib 自身反推 jbroot + 数据路径（PDTweakJBRoot 从 dyld image list 取）：先连字符后下划线 */
    if (![key length]) {
        NSString *tweakRoot = PDTweakJBRoot();
        if (tweakRoot.length) {
            for (NSString *fname in @[ @"ai-provider-key", @"ai_provider_key" ]) {
                NSString *candidate = [tweakRoot stringByAppendingString:
                    [@"/var/mobile/Library/Application Support/PetDFY/" stringByAppendingString:fname]];
                if ([[NSFileManager defaultManager] fileExistsAtPath:candidate]) {
                    keyPath = candidate;
                    key = [NSString stringWithContentsOfFile:keyPath
                                                    encoding:NSUTF8StringEncoding
                                                       error:NULL] ?: @"";
                    if (key.length) break;
                }
            }
        }
    }

    key = [key stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];

    /* ⑤ 偏好域兜底（旧还原线自造键，原版不用） */
    if (![key length]) {
        key = PDAIString(PDAIPreference(@"AIAPIKey", @""));
    }

    PDDiagLog(@"[keyfile] resolved=%@ exists=%@ len=%lu",
              keyPath ?: @"(none)",
              keyPath ? ([[NSFileManager defaultManager] fileExistsAtPath:keyPath] ? @"yes" : @"no") : @"n/a",
              (unsigned long)key.length);
    if (key.length) {
        [request setValue:[@"Bearer " stringByAppendingString:key]
       forHTTPHeaderField:@"Authorization"];
    }

    /* AIExtraHeaders：原版存一段 JSON **字符串**（PDChatService 0x27d00 段解析），
     * 这里旧实现要求 NSDictionary → 类型恒不符 → 用户配在里面的
     * Authorization 从未发出 → 中转站 401（build-58 实机残留）。
     * 兼容两态：JSON 字符串（原版形态）/ NSDictionary（防御）。 */
    id extra = PDAIPreference(@"AIExtraHeaders", nil);
    if ([extra isKindOfClass:[NSString class]] && [(NSString *)extra length]) {
        NSData *blob = [(NSString *)extra dataUsingEncoding:NSUTF8StringEncoding];
        id parsed = blob ? [NSJSONSerialization JSONObjectWithData:blob options:0 error:NULL] : nil;
        if (parsed) extra = parsed;
    }
    if ([extra isKindOfClass:[NSDictionary class]]) {
        NSCharacterSet *newlines = [NSCharacterSet newlineCharacterSet];
        for (id hk in (NSDictionary *)extra) {
            if (![hk isKindOfClass:[NSString class]]) continue;
            id hv = ((NSDictionary *)extra)[hk];
            if (![hv isKindOfClass:[NSString class]]) continue;
            if ([hk rangeOfCharacterFromSet:newlines].location != NSNotFound) continue;
            if ([hv rangeOfCharacterFromSet:newlines].location != NSNotFound) continue;
            [request setValue:hv forHTTPHeaderField:hk];
        }
        PDDiagLog(@"[auth] extraHeaders applied: %@ (bearer=%@ keyFile=%@)",
                  [(NSDictionary *)extra allKeys] ?: @"[]",
                  key.length ? @"yes" : @"no",
                  keyPath ?: @"none");
    } else {
        PDDiagLog(@"[auth] extraHeaders missing/invalid type=%@ bearer=%@ keyFile=%@",
                  NSStringFromClass([extra class]) ?: @"nil",
                  key.length ? @"yes" : @"no",
                  keyPath ?: @"none");
    }

    (void)dataDirectory;
    return request;
}
