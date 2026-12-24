//
//  QCDemoSettingsModels.m
//  QcoreScanKitDemo
//
//  设置页数据模型实现。
//

#import "QCDemoSettingsModels.h"

@implementation QCDemoSettingItem

/// 初始化入口描述。
/// @param identifier 入口唯一标识。
/// @param title 入口展示名称。
- (instancetype)initWithIdentifier:(NSString *)identifier title:(NSString *)title {
    self = [super init];
    if (self) {
        _identifier = [identifier copy];
        _title = [title copy];
    }
    return self;
}

@end

@implementation QCDemoSettingSection

/// 初始化分组描述。
/// @param title 分组标题。
/// @param items 分组内的入口列表。
- (instancetype)initWithTitle:(NSString *)title items:(NSArray<QCDemoSettingItem *> *)items {
    self = [super init];
    if (self) {
        _title = [title copy];
        _items = [items copy];
    }
    return self;
}

@end
