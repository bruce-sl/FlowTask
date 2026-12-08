import Foundation
import CoreLocation
import UserNotifications

/// 地理围栏提醒：与系统提醒事项一致，到达或离开指定位置时提醒。
enum LocationReminderService {
    private static let manager = CLLocationManager()
    private static let prefix = "flowtask.location."

    static func requestAuthorizationIfNeeded() {
        switch CLLocationManager.authorizationStatus() {
        case .notDetermined:
            // 地理围栏通知需要「始终」权限；系统不支持时会退回「使用 App 期间」。
            manager.requestAlwaysAuthorization()
        case .authorizedWhenInUse:
            manager.requestAlwaysAuthorization()
        default:
            break
        }
    }

    static func schedule(for task: TaskItem) {
        cancel(for: task)
        guard task.hasLocation,
              let latitude = task.locationLatitude,
              let longitude = task.locationLongitude,
              task.locationTrigger != .none else { return }

        let center = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        let region = CLCircularRegion(
            center: center,
            radius: max(100, task.locationRadius),
            identifier: task.uuid.uuidString
        )
        region.notifyOnEntry = task.locationTrigger == .arrive
        region.notifyOnExit = task.locationTrigger == .leave

        let content = UNMutableNotificationContent()
        // 和其他提醒统一：标题是任务本身，正文说明触发条件。
        content.title = task.title
        content.body = {
            let place = task.locationTitle ?? "指定位置"
            return task.locationTrigger == .arrive ? "到达 \(place) 时提醒" : "离开 \(place) 时提醒"
        }()
        content.sound = SoundLibrary.shared.selectedSound
        content.categoryIdentifier = NotificationService.categoryIdentifier
        content.userInfo = ["taskID": task.uuid.uuidString]

        let trigger = UNLocationNotificationTrigger(region: region, repeats: false)
        let request = UNNotificationRequest(
            identifier: identifier(for: task),
            content: content,
            trigger: trigger
        )
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                print("地理提醒调度失败: \(error.localizedDescription)")
            }
        }
    }

    static func cancel(for task: TaskItem) {
        cancel(id: task.uuid)
    }

    /// 按 uuid 撤定位通知：删除任务时对象已经作废，只能靠 id 来撤。
    static func cancel(id: UUID) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: [prefix + id.uuidString]
        )
    }

    /// 把用户输入的地址字符串解析为经纬度。
    static func geocode(_ query: String) async -> (title: String, latitude: Double, longitude: Double)? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard let placemarks = try? await CLGeocoder().geocodeAddressString(text),
              let first = placemarks.first,
              let location = first.location else { return nil }
        return (
            first.name ?? text,
            location.coordinate.latitude,
            location.coordinate.longitude
        )
    }

    private static func identifier(for task: TaskItem) -> String {
        prefix + task.uuid.uuidString
    }
}
