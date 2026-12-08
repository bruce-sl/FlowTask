#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 执行一段可能抛 Objective-C 异常的代码，把异常吞掉并交回错误文案。
///
/// 存在的理由：HealthKit / EventKit 的数据校验失败抛的是 **Objective-C 异常**
/// （例如 `_HKObjectValidationFailureException`）。Swift 的 `do/catch` 只能接
/// `Error`，接不住 ObjC 异常，运行时会直接把进程杀掉 —— 用户看到的就是「闪退」，
/// 而且一次坏数据会被反复重试，变成「每次打开都闪退」。
///
/// - Parameters:
///   - block: 要执行的代码。
///   - errorMessage: 抛异常时写入异常名与原因，未抛异常时写入 nil。
/// - Returns: YES 表示正常跑完；NO 表示被异常中断（此时进程还活着）。
BOOL FTGuardRun(void (NS_NOESCAPE ^ block)(void), NSString * _Nullable * _Nullable errorMessage);

NS_ASSUME_NONNULL_END
