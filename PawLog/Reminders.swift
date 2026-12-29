import Foundation
import UserNotifications

/// 排提醒需要的系統功能；檢查時可以換成假的。
protocol ReminderCenter {
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
    func removeAllPendingNotificationRequests()
    func add(_ request: UNNotificationRequest) async throws
}

extension UNUserNotificationCenter: ReminderCenter {}

enum Reminders {
    /// 依目前資料重排所有提醒；已離開或超過寄養期間的不提醒。
    static func reschedule(_ dogs: [Dog], center: ReminderCenter = UNUserNotificationCenter.current()) async {
        // 先清掉舊的，最後一隻狗被刪除時才不會留下提醒。
        center.removeAllPendingNotificationRequests()
        // 沒有狗就不用詢問通知權限。
        guard !dogs.isEmpty else { return }
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        for dog in dogs {
            let wait = dog.nextUpdateDue.timeIntervalSinceNow
            guard wait > 0, dog.isStaying(at: dog.nextUpdateDue) else { continue }
            let content = UNMutableNotificationContent()
            content.title = "該更新 \(dog.name) 了"
            content.body = "距離上次更新已經 \(dog.updateIntervalHours) 小時，挑幾張照片傳給主人吧。"
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: dog.id.uuidString, content: content, trigger: trigger))
        }
    }
}
