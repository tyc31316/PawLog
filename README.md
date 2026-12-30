# PawLog (狗狗日誌)

A standalone prototype for iOS 18+; it does not connect to Rover. Requires Xcode 16 or later. The app's interface is in Chinese.

1. Open `PawLog.xcodeproj` in Xcode.
2. Under Signing & Capabilities, choose your Team and change the Bundle Identifier to your own.
3. Connect your iPhone with a cable, select it at the top of Xcode, and press Run.
4. Follow the prompts to turn on Developer Mode on the iPhone. If it reports an untrusted developer, go to Settings → General → VPN & Device Management and tap Trust.

Vision can't compare photos in the simulator, so there you can only tag them by hand. Test automatic dog recognition on an iPhone.

## iCloud sync (currently off)

Free developer accounts can't use iCloud, so sync is off for now. Once you have a paid account, turn it on like this:

1. Change `isAvailable` to `true` in `PawLog/CloudSync.swift`.
2. In Xcode's Build Settings, search for Code Signing Entitlements and enter `PawLog.entitlements` for both Debug and Release.

This requires the paid Apple Developer Program. Data is stored in the inviter's private iCloud space, and the other person joins with an invitation link.

First-time setup:

1. In Xcode's Signing & Capabilities, choose the paid Team and confirm that the iCloud container `iCloud.<Bundle Identifier>` is checked and not shown in red.
2. Install the app on your own iPhone from Xcode, then tap the cloud at the top left to turn on sync.
3. Add a dog with a reference photo, log one event, prepare an update and answer 「傳了」 (Sent) when you return to the app, then tap 「邀請另一半」 (Invite your partner) to send an invitation. This creates every record type in the development environment.
4. In the [CloudKit Console](https://icloud.developer.apple.com), select this container and click Deploy Schema Changes to deploy to Production. **Without this step, TestFlight and App Store builds can't sync.** Repeat it whenever you add a record type or field.

Builds installed from Xcode use the development environment and TestFlight uses production; data is not shared between them. Both people must use the same kind of build, and after moving to TestFlight you need to turn on sync and send the invitation again.

- Dog details, reference photos, care events and the last update time are synced. Photos in the library and photo assignments stay on each phone.
- If both sides edited the same item, the later edit wins; deletion always takes priority.

Tap the calendar button to add dogs from Apple Calendar: choose events from the next 180 days, edit the names, and add photos later. The app only reads the calendar, and later changes to an event are not carried over. Dogs whose stay has not begun appear under 「即將到來」 (Upcoming).

Videos are checked too: the app samples 6 frames from each video, recognizes the dogs in every frame and merges the results. It checks the newest 20 videos, skips screen recordings, and preselects at most one video per update. The sound is not used.

On the update screen, one button copies the text, puts the selected photos and videos in the 「狗狗更新」 (Dog updates) album, and opens Rover. The album's previous contents are replaced; nothing is deleted from the library. If the album can't be filled, the app asks before opening Rover.

When you come back to the app, it asks whether the update was sent. 「傳了」 (Sent) records the update and restarts the reminder timer. 「還沒」 (Not yet) keeps the update screen open, and the app asks again the next time you return. Closing the update screen without confirming records nothing. If iOS closed the app while you were in Rover, it asks once at the next launch.

To record an update without the update screen, tap 「標記已更新」 (Mark as updated) on the dog's page, or swipe right on a dog under 「照顧中」 (Staying) on the home screen. It uses the current time, so earlier photos and events are left out of the next update. For 5 minutes, 「復原標記」 (Undo mark) takes its place and restores the previous update time; closing the app ends this early.

`Checks/` contains check programs that don't need Xcode and are not bundled into the app.
How lenient matching is can be adjusted with `clearRatio` in `PawLog/PhotoMatcher.swift`.

To recognize a dog, the app first uses Vision to find the dog and remove the background, then compares it using `PawLog/PetRecognition.mlpackage`.
The model is [pet-recognition-small](https://huggingface.co/open-noodle/pet-recognition-small) (open-noodle, Apache 2.0) converted to Core ML.
