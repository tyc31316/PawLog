# PawLog (歐拉要上班)

A standalone prototype for iOS 18+; it does not connect to Rover. Requires Xcode 16 or later. The app's interface is in Chinese.

1. Open `PawLog.xcodeproj` in Xcode.
2. Under Signing & Capabilities, choose your Team and change the Bundle Identifier to your own.
3. Connect your iPhone with a cable, select it at the top of Xcode, and press Run.
4. Follow the prompts to turn on Developer Mode on the iPhone. If it reports an untrusted developer, go to Settings → General → VPN & Device Management and tap Trust.

Vision can't compare photos in the simulator, so there you can only tag them by hand. Test automatic dog recognition on an iPhone.

## Sync with Firebase

Two phones can share the same data through a free Firebase project; no paid Apple developer account is needed. 「同步」 (Sync) in the 「設定」 (Settings) tab appears once `GoogleService-Info.plist` is part of the build.

1. In the [Firebase console](https://console.firebase.google.com), create a project on the free Spark plan. Google Analytics is not needed.
2. Under Authentication → Sign-in method, turn on Google.
3. Add an iOS app with your Bundle Identifier, download `GoogleService-Info.plist` and put it in the `PawLog/` folder. If you downloaded it before turning on Google, download it again. Skip the other steps, because the app talks to Firebase directly and needs no packages. Git ignores the file.
4. Under Firestore Database, create the default database in production mode, Standard edition, in a location near you. It can't be moved later.
5. Paste `firestore.rules` into the Rules tab, replace the two addresses with your Google accounts in lower case, and publish. Anyone can sign in with Google, but only these two accounts get access. Nobody else can read or change the data.
6. Install the app on both phones from Xcode, tap 「同步」 in the 「設定」 tab, and sign in with each person's own Google account.

What both phones had before is merged. If you had both added the same dog, delete one of the two.

- Dog details, reference photos, care events and the last update time are synced. Photos in the library and photo assignments stay on each phone. The synced data is stored on Google's servers.
- Each phone also keeps the time of its own last update, which is not synced. Reminders and logged events go by the last update from either phone; picking photos and cleaning up go by this phone's own, so photos you haven't sent are still offered after the other person sends an update. The dog's page shows both times.
- Changes are sent right away and fetched when the app opens and every 15 seconds while it is open. There are no push notifications, so a phone learns about an update sent by the other one only after opening the app; until then it may still show a reminder.
- Without a connection the app works as usual and catches up later.
- If both sides edited the same item, the later edit wins; deletion always takes priority.

The two buttons at the top right of the home screen add a dog and add days on which you take no dogs. Both screens have 「從行事曆加入」 (Add from calendar), which lists the next 180 days of Apple Calendar. Choosing an event fills in its name and dates on the screen you came from (days off have no name, so only the dates are kept); nothing is added until you check them and tap 「儲存」 (Save). The app only reads the calendar, and later changes to an event are not carried over. Dogs whose stay has not begun appear under 「即將到來」 (Upcoming).

Add your own dog in the 「設定」 (Settings) tab, under 「我的狗」 (My dogs). It only needs a name and reference photos; tap it there to edit or delete it. It has no stay dates, updates or reminders, and is not on the home screen or the calendar. It is compared with every photo regardless of the date, so it is recognized instead of being taken for a guest.

「狗狗檔案庫」 (Dog archive) in the 「設定」 tab lists every guest that was ever set up, with its photos, update interval, care notes and the dates of its visits. When adding a dog, tap one under 「狗狗檔案庫」 to fill in everything but the dates; tapping it again takes that back. Each stay stays a dog of its own in the app, and the archive shows all stays of the same dog as one. Name, photos, update interval and care notes belong to the dog: changing them in the archive or on one stay changes all its stays. 「編輯」 (Edit) in the archive changes only these and can delete the dog with all its visits; tap a visit to correct its dates. Coming days of a weekly dog are changed on the dog's own page.

- Dogs added several times before the archive existed are listed separately, and never merged by themselves, because different dogs can share a name. Open one and tap 「和另一隻合併」 (Merge with another). To undo it, swipe left on a visit and tap 「分開」 (Separate).
- If you give a dog whose stay is over later dates instead of adding it again, the earlier visit is kept in the archive. Changing the days of a weekly dog keeps the visits so far.
- Deleting a dog also deletes that stay from the archive. Dogs that went home don't need to be deleted.
- The archive is synced and the Firestore rules don't change, but update the app on both phones, because an older version drops which stays belong together and the kept visits when it edits a dog.

For a dog that comes every week, turn on 「每週固定會來」 (Comes every week) when adding or editing it, and choose the days and the first day. It comes and goes home on the same day, and is marked on the calendar on all those days. Its update timer starts over at 9:00 on each of them, and reminders are set for its next 7 visits; opening the app sets further ones. Between visits it is listed under 「即將到來」 with the dates it comes within the next 7 days; if there are none, find it on the calendar. To cancel single days, open 「調整來訪日期」 (Adjust visit dates) on its edit screen and turn them off. Ending its stay by swiping left only ends that day. When it stops coming, set a last day. If you sync two phones, update the app on both, because an older version ignores canceled days, and drops settings it doesn't know when it edits the dog.

The 「行事曆」 (Calendar) tab shows a month with a bar for each dog's stay. Tap a day to list its dogs and see who arrives or leaves; swipe or use the arrows to change months. A stay ended early stops on the day you ended it. Every dog is shown, so busy weeks get taller. The calendar goes from this month to the same month next year. It shows the dogs in this app, not other Apple Calendar events.

For days on which you take no dogs, use the button with a calendar and a minus sign on the home screen, and choose the first and last day. These days are red with a 🚫 on the calendar. If a dog with a single stay is there on any of them, the app lists the overlap and asks before setting them; its dates stay as they are. Adding a dog or changing its dates also asks first if the stay covers a day off. Visits of weekly dogs on these days are canceled without asking, in either order, and can't be turned on while the day is off. To take dogs again, tap the day in the 「行事曆」 tab and then 「恢復接狗狗…」; you can choose whether the weekly visits come back. Days off are synced; the Firestore rules don't change, but update the app on both phones, because an older version doesn't show them or warn about them.

Videos are checked too: the app samples 6 frames from each video, recognizes the dogs in every frame and merges the results. It checks the newest 20 videos, skips screen recordings, and preselects at most one video per update. The sound is not used. On the update screen, tap the play button on a video to watch it in the app and correct its dog tags there.

The update text is written in English by Apple's on-device model from the selected photos and videos (at most 5, with 3 frames per video); nothing is sent to a server. Logged events are not given to the AI but listed below its text exactly as recorded. This needs iOS 27 and an iPhone with Apple Intelligence turned on; otherwise the update starts from a fixed template. After changing the selection, tap 「用 AI 重寫」 (Rewrite with AI), which replaces the current text. The simulator uses the Mac's model, so writing from photos fails there if the Mac's macOS is older than 27.

On the update screen, one button copies the text, puts the selected photos and videos in the 「狗狗更新」 (Dog updates) album, and opens Rover. The album's previous contents are replaced; nothing is deleted from the library. If the album can't be filled, the app asks before opening Rover.

When you come back to the app, it asks whether the update was sent. 「傳了」 (Sent) records the update, restarts the reminder timer and goes back to the list of dogs. 「還沒」 (Not yet) keeps the update screen open, and the app asks again the next time you return. Closing the update screen without confirming records nothing. If iOS closed the app while you were in Rover, it asks once at the next launch.

To record an update without the update screen, tap 「標記已更新」 (Mark as updated) on the dog's page, or swipe right on a dog under 「照顧中」 (Staying) on the home screen; swiping all the way does it at once. It uses the current time, so earlier photos and events are left out of the next update. For 5 minutes, 「復原標記」 (Undo mark) takes its place and restores the previous update time; closing the app ends this early.

Each photo and video is examined only once. What was found is saved on this phone, one small file per photo, and reused for every dog and on the cleanup screen. The dogs' features are saved rather than their names, so adding a dog or changing reference photos only repeats the quick comparison. Edited photos are examined again, and files of deleted photos are removed. After changing the model or how photos are examined, increase `RecognitionCache.version`.

To clean up, tap 「整理照片」 (Clean up photos) at the top left of the home screen. It looks at photos and videos from the last 60 days that were taken during a stay, and sorts them into three groups:

- 「可以整理」 (Ready): the dogs are recognized clearly or were confirmed before, and you sent an update from this phone for every one of them after the photo was taken or has ended its stay. These are preselected, except favorites and photos you left out last time.
- 「需要確認」 (Needs a look): it is unclear which dog it is, or there are more dogs than tags.
- 「還在等」 (Waiting): a dog in the photo still needs an update from this phone. These can't be selected.

Photos with your own dog, alone or with guests, are kept and not shown, even if the match is unclear. If your own dog was taken for a guest, tag it on the photo, which then leaves the screen. Tap the play button on a video to watch it and correct its tags, as on the update screen.

The selected ones are added to the 「待刪除」 (To delete) album. The app never deletes photos; do that yourself in Photos.

To end a stay early, swipe left on a dog under 「照顧中」; swiping all the way does it at once. The dog leaves the home screen (a weekly dog moves to 「即將到來」 for the rest of the day, and stays there if it comes again within 7 days), its reminders stop, and its photos no longer wait for an update on the cleanup screen. 「已結束的狗狗」 (Ended dogs) at the bottom of the home screen opens the list of all dogs whose stay is over. Until the planned end date has passed, swipe left on a dog there and tap 「恢復照顧」 (Resume) to take this back. Changing the stay's dates also does.

`Checks/` contains check programs that don't need Xcode and are not bundled into the app.
How lenient matching is can be adjusted with `clearRatio` in `PawLog/PhotoMatcher.swift`.

To recognize a dog, the app first uses Vision to find the dog and remove the background, then compares it using `PawLog/PetRecognition.mlpackage`.
The model is [pet-recognition-small](https://huggingface.co/open-noodle/pet-recognition-small) (open-noodle, Apache 2.0) converted to Core ML.
