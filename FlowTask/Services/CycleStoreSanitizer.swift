import Foundation
import SwiftData

/// 启动时给经期数据做一次体检。
///
/// 闪退过一次之后，库里可能留下些「视图一读就出事」的记录：天数越界、
/// 同一天两条、逐日经量串里的脏值、取消名单跨到几年前的日期……
/// 这些都能量化修好，不必让用户清库重来。
///
/// 用自己新建的 `ModelContext` 跑（不碰 `mainContext`）：这一步发生在
/// SwiftUI 的那套上下文建起来之前，独立上下文跑完 `save` 就直接落盘。
enum CycleStoreSanitizer {
    static func run(container: ModelContainer) {
        let context = ModelContext(container)
        let records = (try? context.fetch(FetchDescriptor<CycleRecord>())) ?? []

        var removed = 0
        var seen: [Int: CycleRecord] = [:]

        // 第一遍：清掉明显不该存在的记录，同一天开头的只留一条。
        for record in records {
            guard isSane(record.startDate) else {
                context.delete(record)
                removed += 1
                continue
            }

            // 同一天开头的两条记录：视图会画出两套重叠的圆，还容易在删除时
            // 互相踩到。留「还记着天数多」的那条，另一条收掉。
            let key = CycleMath.dayKey(record.startDate)
            if let kept = seen[key] {
                let winner = record.activeDayCount > kept.activeDayCount ? record : kept
                let loser = winner === record ? kept : record
                context.delete(loser)
                removed += 1
                seen[key] = winner
                continue
            }
            seen[key] = record
        }

        // 第二遍：把留下来的每一条都修到「怎么读都不会出事」。
        var repaired = 0
        for record in seen.values {
            if repair(record) { repaired += 1 }
        }

        if repaired > 0 || removed > 0 {
            try? context.save()
        }

        // 两份 UserDefaults 名单也顺手清一遍：越攒越长的名单会让月历每格都变慢。
        CycleCancelMarks.prune()
        CycleDeletedPeriods.prune()
    }

    /// 日期落在合理区间（1990 ～ 今年 + 2 年）之外，基本可以判定是脏数据。
    private static func isSane(_ date: Date) -> Bool {
        guard date.timeIntervalSince1970.isFinite else { return false }
        let calendar = Calendar.current
        let year = calendar.component(.year, from: date)
        let thisYear = calendar.component(.year, from: Date())
        return year >= 1990 && year <= thisYear + 2
    }

    /// 把一条记录修到「怎么读都不会出事」。返回是否改动过。
    private static func repair(_ record: CycleRecord) -> Bool {
        var changed = false

        if !(1...15).contains(record.dayCount) {
            record.dayCount = min(15, max(1, record.dayCount))
            changed = true
        }

        let raws = record.dayFlowRaws
        if raws.count > 15 || raws.contains(where: { !(0...4).contains($0) }) {
            record.dayFlowRaws = Array(raws.prefix(15)).map { (1...4).contains($0) ? $0 : 0 }
            changed = true
        }

        if !(1...4).contains(record.flowRaw) {
            record.flowRaw = CycleFlowLevel.medium.rawValue
            changed = true
        }

        let keys = record.canceledDayKeys
        let bounds = Set(record.dayRange.map { CycleMath.dayKey($0) })
        let kept = keys.filter { bounds.contains($0) }
        if kept.count != keys.count {
            record.canceledDayKeys = kept
            changed = true
        }

        if record.healthSampleIDs.count > 60 {
            record.healthSampleIDs = Array(record.healthSampleIDs.prefix(60))
            changed = true
        }

        return changed
    }
}
