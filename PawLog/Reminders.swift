import Foundation
import UserNotifications

/// The system features needed to schedule reminders; checks can substitute a fake.
protocol ReminderCenter {
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
    func removeAllPendingNotificationRequests()
    func add(_ request: UNNotificationRequest) async throws
}

extension UNUserNotificationCenter: ReminderCenter {}

enum Reminders {
    /// Reschedules all reminders from the current data; dogs that have left or are past their stay get none.
    static func reschedule(_ dogs: [Dog], center: ReminderCenter = UNUserNotificationCenter.current()) async {
        // Clear old reminders first, so none remain after the last dog is deleted.
        center.removeAllPendingNotificationRequests()
        // Without dogs to update, there is no need to ask for notification permission.
        guard dogs.contains(where: { !$0.isMine }) else { return }
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        for dog in dogs {
            let now = Date.now
            let content = UNMutableNotificationContent()
            content.title = "該更新 \(dog.name) 了"
            content.body = "距離上次更新已經 \(dog.updateIntervalHours) 小時，挑幾張照片傳給主人吧。"
            content.sound = .default
            for (i, due) in dog.reminderTimes(now: now).enumerated() {
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: due.timeIntervalSince(now), repeats: false)
                let id = i == 0 ? dog.id.uuidString : "\(dog.id.uuidString)-\(i)"
                try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
            }
        }
    }
}
