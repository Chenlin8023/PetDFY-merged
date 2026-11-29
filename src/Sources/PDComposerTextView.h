//
//  PDComposerTextView : UITextView
//  逆向还原：ivar/方法/属性来自二进制元数据
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "PetDFY.h"

@interface PDComposerTextView : UITextView {
    BOOL _multiline;
    UILabel * _placeholder;
    double _unit;
    void (^_imagePasteHandler)(NSArray *);
}

@property (nonatomic, strong) UILabel * placeholder;
@property (nonatomic) double unit;
@property (nonatomic) BOOL multiline;
@property (nonatomic, copy) void (^imagePasteHandler)(NSArray *);

/* [Chenlin8023 补齐] 待发送图片容器（JPEG NSData 数组，单条消息上限 4 张）。
   原版 send 从 composer.images 取图随消息发出，还原版缺此属性，此处补齐。 */
- (NSArray *)images;
- (void)appendImageData:(NSData *)data;
- (void)removeImageDataAtIndex:(NSUInteger)index;
- (void)clearImages;

- (id)init;
- (BOOL)canPerformAction:(SEL)arg1 withSender:(id)arg2;
- (void)paste:(id)arg1;
- (void)layoutSubviews;
@end
