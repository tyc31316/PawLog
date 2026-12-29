# 狗狗日誌（PawLog）

獨立的 iOS 18+ 原型，不連接 Rover。需要 Xcode 16 以上。

1. 用 Xcode 打開 `PawLog.xcodeproj`。
2. 在 Signing & Capabilities 選你的 Team，並把 Bundle Identifier 改成自己的。
3. 用傳輸線接上 iPhone，在 Xcode 上方選它，按 Run。
4. 依提示開啟 iPhone 的「開發者模式」；若顯示不受信任的開發者，到「設定 → 一般 → VPN 與裝置管理」按信任。

模擬器的 Vision 無法比對照片，只能手動標記；自動認狗請在 iPhone 上測試。

## iCloud 同步（目前關閉）

免費的開發者帳號不能使用 iCloud，所以先關閉。有付費帳號後這樣打開：

1. 把 `PawLog/CloudSync.swift` 的 `isAvailable` 改成 `true`。
2. 在 Xcode 的 Build Settings 搜尋 Code Signing Entitlements，Debug 和 Release 都填 `PawLog.entitlements`。

需要付費的 Apple Developer Program。資料存在邀請人的 iCloud 私人空間，另一人用邀請連結加入。

第一次設定：

1. 在 Xcode 的 Signing & Capabilities 選付費的 Team，確認 iCloud 容器 `iCloud.<Bundle Identifier>` 有打勾、沒有紅字。
2. 用 Xcode 裝到自己的 iPhone，按左上角的雲朵開啟同步。
3. 新增一隻有參考照片的狗、記一筆紀錄、按一次「已經傳給主人了」，再按「邀請另一半」送出邀請。這樣所有資料類型都會在開發環境建立。
4. 到 [CloudKit Console](https://icloud.developer.apple.com) 選這個容器，按 Deploy Schema Changes 部署到 Production。**沒做這步，TestFlight 和 App Store 版本無法同步。** 之後新增資料類型或欄位時也要再做一次。

Xcode 安裝的版本用開發環境，TestFlight 用正式環境，兩邊資料不相通。兩人都要用同一種版本，換到 TestFlight 後要重新開啟同步和邀請。

- 同步狗狗資料、參考照片、照顧紀錄和上次更新時間。相簿裡的照片和照片歸屬只留在各自的手機。
- 同一筆資料兩邊都改過時，較晚修改的為準；刪除永遠優先。

`Checks/` 是不需要 Xcode 的檢查程式，不會包進 app。
比對的寬鬆程度在 `PawLog/PhotoMatcher.swift` 的 `clearRatio`。

認狗時會先用 Vision 找出狗並去背，再用 `PawLog/PetRecognition.mlpackage` 比對。
模型由 [pet-recognition-small](https://huggingface.co/open-noodle/pet-recognition-small)（open-noodle，Apache 2.0）轉成 Core ML。
