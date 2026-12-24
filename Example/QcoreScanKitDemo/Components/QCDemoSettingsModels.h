//
//  QCDemoSettingsModels.h
//  QcoreScanKitDemo
//
//  设置页数据模型：首页功能入口描述与分组描述。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 一个可开关的首页功能入口描述。
@interface QCDemoSettingItem : NSObject

/// 入口唯一标识，用于持久化隐藏状态。
@property (nonatomic, copy, readonly) NSString *identifier;
/// 入口展示名称。
@property (nonatomic, copy, readonly) NSString *title;

/// 初始化入口描述。
/// @param identifier 入口唯一标识。
/// @param title 入口展示名称。
- (instancetype)initWithIdentifier:(NSString *)identifier title:(NSString *)title;

@end

/// 设置页的一个分组，对应首页的一组入口。
@interface QCDemoSettingSection : NSObject

/// 分组标题。
@property (nonatomic, copy, readonly) NSString *title;
/// 分组内的入口列表。
@property (nonatomic, copy, readonly) NSArray<QCDemoSettingItem *> *items;

/// 初始化分组描述。
/// @param title 分组标题。
/// @param items 分组内的入口列表。
- (instancetype)initWithTitle:(NSString *)title items:(NSArray<QCDemoSettingItem *> *)items;

@end

NS_ASSUME_NONNULL_END
