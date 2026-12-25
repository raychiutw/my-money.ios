---
status: accepted
---

# 五個 tab 的首頁恢復大標題,頂端邊緣效果交給系統

推翻 [ADR-0006](0006-no-title-on-tab-roots.md)(tab 首頁不顯示標題)。ADR-0006 之後為了處理隱藏標題留下的工具列,又加了 #205 的 `StatusBarMask` 與 `scrollEdgeEffectHidden`;結果工具列的浮動玻璃按鈕在總覽直接壓在「可支配現金」卡片上,內容從按鈕後面穿過,畫面看起來像壞掉。iOS 26 的導覽列、大標題與捲動邊緣效果本來就是配套設計,自己拆掉其中一塊要再補另一塊。

## Considered Options

- **維持無標題,改善遮罩**:延續 ADR-0006 與 #205,但工具列仍浮在內容上,每個新畫面都要重新驗證有沒有被蓋住。
- **inline 小標題置中**:不佔高度,但三顆工具列按鈕加標題在大字級會擠。
- **大標題,往上捲收成小標題,捲動邊緣效果用系統預設**(採用):使用者一進畫面就知道在哪;系統自己處理工具列底下的內容,不需要任何自製遮罩。

## Consequences

- `tabRootNavigation` 改回 `toolbarTitleDisplayMode(.large)`,移除 `StatusBarMask`、`scrollEdgeEffectHidden`(DESIGN.md「頂端遮罩」整節作廢)。
- **仍然不顯示副標題**:目前的篩選範圍還是只由篩選按鈕的圖示狀態與 VoiceOver 值表達(ADR-0006 這一半的決定保留)。
- 工具列規則不變(ADR-0004):篩選與「＋」是同一組玻璃,頭像獨立一顆;tab 首頁沒有「…」。
- 記帳頁的搜尋欄回到標題下方、隨內容捲走(SwiftUI `.navigationBarDrawer(displayMode: .automatic)`:預設收起,往下拉出現,往上捲收回)。
- 總覽的問候仍不恢復(標題就是「總覽」)。
- 要驗證的是真機:大標題與玻璃工具列疊在一起的觀感,模擬器看不準。
