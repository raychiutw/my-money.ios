# MyMoneyAPITests fixtures

翻譯層(Seam 2)的測試只吃這裡的 fixture。每一份都是用專用測試帳號從 **prod** 錄下的**真實回應**,不照程式碼手寫。測試用 `URLProtocol` stub 把 fixture 當成 HTTP body 回給 `APIClient`,HTTP 狀態碼寫在測試裡，對照下表。

## 測試帳號

- Email:`mymoney-ios-test@example.com`,名稱「iOS 測試帳號」。**不加入任何家庭**,所以錄到的資料只有這個帳號自己的。
- 密碼不進 repo。錄製腳本依序讀:
  1. 環境變數 `MYMONEY_TEST_PASSWORD`
  2. 本機 macOS Keychain:service `my-money-ios-test`、account `mymoney-ios-test@example.com`

  ```bash
  # 在新的 Mac 上設定(密碼向維護者索取):
  security add-generic-password -s my-money-ios-test -a mymoney-ios-test@example.com -w '<密碼>'
  ```

## 錄製流程

```bash
scripts/record-fixture.sh <fixture 檔名> <METHOD> <path> [JSON body] [--no-auth | --bad-token]
```

1. 先讀後端 [`onion523/my-money@97f4789`](https://github.com/onion523/my-money/tree/97f4789/backend/src/handlers) 對應的 handler,確認這個請求會寫入什麼。只寫測試帳號自己的資料，不碰別人的資料，也不建立或加入家庭。
2. 執行腳本。預設會先登入測試帳號，再帶 `Authorization: Bearer` 呼叫;`/auth/*` 用 `--no-auth`,錄 401 用 `--bad-token`。
   - body 裡寫 `__EMAIL__`、`__PASSWORD__`,腳本會換成測試帳號的 email 與密碼，所以密碼不會出現在指令列或 shell history。
   - 腳本會把回應裡所有 JWT 換成假值 `eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.ZmFrZS1maXh0dXJlLXRva2Vu.ZmFrZS1zaWduYXR1cmU`,並在回應含有密碼時拒絕存檔。
   - 腳本會印出 HTTP 狀態碼與 Content-Type,把它填進下表。
   - 回應有 `WWW-Authenticate` 時，腳本另存成 `<fixture>.headers`,`HTTPStub.reply(status:fixture:)` 會一起回應(401 的判斷靠它，#333)。
3. 用 `git diff` 看一次存下來的內容：不能有真的 token、密碼或其他人的資料。
4. 在下表補一列，再寫測試。

**只能成功一次的請求**(例如註冊)要特別小心：腳本會先確認寫得進 fixture 檔再打 API,但錄之前還是先確認指令沒打錯。

## 清單

這張表的錄製日期都是 2026-09-28,後端版本 `43a205d`;之後重錄或新增的，在後面各個「對齊上游」小節註明日期與後端版本。

| fixture | 請求 | HTTP | 用來驗證 |
|---|---|---|---|
| `auth-login-success.json` | `POST /auth/login`,正確的密碼 | 200 | `{success, data}` 解碼成 session |
| `auth-login-wrong-password.json` | `POST /auth/login`,錯誤的密碼 | 401 | 沒有 `WWW-Authenticate` 的 401 原樣傳遞「Email 或密碼錯誤」,不算 session 過期(2026-11-15 重錄，後端 `c899f01`,確認沒有這個標頭) |
| `auth-login-malformed-body.txt` | `POST /auth/login`,body 是 `not-json` | 500,`text/plain` | 回應不是 JSON 時顯示「伺服器無回應」 |
| `accounts-invalid-token.json` | `GET /accounts`,帶無效的 token | 401 | 401 帶 `WWW-Authenticate: Bearer error="invalid_token"`(另存在 `accounts-invalid-token.json.headers`)是 session 過期,不看路徑(2026-11-15 重錄，後端 `c899f01`) |
| `bot-bindings-delete.json` | `DELETE /bot/bindings/fixture-nonexistent-binding` | 200 | 只有 `{success, message}` 的 envelope 視為成功(這個 id 不存在，不會刪到任何資料) |
| `auth-register-email-taken.json` | `POST /auth/register`,用測試帳號已經註冊過的 email | 409 | 「此 Email 已被使用」原樣傳遞(不會建立任何資料) |
| `accounts-list-empty.json` | `GET /accounts`,測試帳號還沒有任何資產帳戶時 | 200 | 空清單 |
| `accounts-create-bank.json` | `POST /accounts`,建立活存帳戶「iOS 測試存款」(餘額 50000) | 201 | 建立後的回應(#7 使用) |
| `accounts-create-credit-card.json` | `POST /accounts`,建立信用卡帳戶「iOS 測試信用卡」(已出帳 12000、未出帳 3500、額度 100000) | 201 | 建立後的回應(#7 使用) |
| `accounts-create-credit-card-low-limit.json` | `POST /accounts`,建立信用卡帳戶「iOS 測試小額卡」(已出帳 8000、未出帳 5000、額度 20000) | 201 | 建立後的回應(#7 使用) |
| `accounts-list-permission.json` | `GET /accounts`(2026-10-02,上游 `af5444c`) | 200 | 每個帳戶都有 `user_id`(擁有者)與 `is_joint`:編輯權限防呆(上游 ADR 0013、#133)用 |
| `accounts-list.json` | `GET /accounts`,上面三個資產帳戶建立之後 | 200 | snake_case;`balance` 依類型拆成餘額或已出帳待繳款;含 `is_joint`、`shared_debt`、`personal_debt` |
| `accounts-balance.json` | `GET /accounts/balance`,同上 | 200 | camelCase 的資金指標(淨可用餘額 21500) |
| `accounts-update.json` | `PUT /accounts/:id`,用暫時建立的資產帳戶(改名、改餘額、`is_joint: 1`),錄完就刪掉 | 200 | 編輯成功(回傳更新後的資料列) |
| `accounts-delete.json` | `DELETE /accounts/:id`,刪除上面那個暫時帳戶 | 200 | `{success, data: null}` 視為成功 |
| `accounts-delete-not-found.json` | 再刪一次同一個 id | 404 | 「帳戶不存在」原樣傳遞 |
| `transactions-create-shared-expense.json` | `POST /transactions`,「iOS 測試存款」家庭公帳支出 餐飲 120「午餐」 | 201 | 記一筆成功 |
| `transactions-create-private-expense.json` | `POST /transactions`,「iOS 測試信用卡」個人私帳支出 購物 880「耳機」 | 201 | 記一筆成功 |
| `transactions-create-income.json` | `POST /transactions`,「iOS 測試存款」收入 薪資 45000 | 201 | 記一筆成功 |
| `accounts-create-joint-fund.json` | `POST /accounts`,建立活存帳戶「iOS 家庭共同基金」(餘額 10000,`is_joint: 1`) | 201 | 家庭共同基金的標記 |
| `transactions-create-card-shared.json` | `POST /transactions`,「iOS 測試信用卡」家庭公帳支出 購物 3000「全家的日用品」 | 201 | 讓欠款公私拆解有家庭公帳的部分 |
| `accounts-list-with-debt-split.json` | `GET /accounts`,上面兩筆之後 | 200 | 信用卡帳戶的 `shared_debt` 3000、`personal_debt` 16380;家庭共同基金的 `is_joint: 1` |
| `accounts-pay-credit-card.json` | `POST /accounts/pay-credit-card`,從家庭共同基金繳「iOS 測試信用卡」的家庭公帳部分 3000 | 200 | 先沖已出帳待繳款(12000 → 9000),未出帳款不變;產生一筆「信用卡還款」收支明細 |
| `accounts-pay-credit-card-over.json` | 同上，金額 9999999 | 400 | 「繳款金額不可超過當前待繳總額 NT$ 16,380」原樣傳遞 |
| `accounts-pay-credit-card-missing.json` | 同上，沒有 `bank_account_id` | 400 | 「請填寫扣款帳戶、信用卡及正確繳費金額」原樣傳遞 |
| `accounts-rollover-statement.json` | `POST /accounts/:id/rollover-statement`,暫存卡「iOS 暫存卡」,body `{"deferredTxIds":[<延期的那筆 800>]}`。2026-10-16 重錄，後端 `10b7b03`(見下面「對齊上游 `10b7b03`」) | 200 | 回應多了 `rolledAmount`、`deferredCount` 等;訊息在 `data.message`,是「帳單出帳作業完成！本期結算 2 筆消費 …」,原樣傳遞 |
| `accounts-rollover-statement-none.json` | 對本期沒有任何刷卡記錄的「iOS 測試信用卡」做出帳作業。2026-10-16 重錄，後端 `10b7b03` | 400 | 「目前結帳週期內無任何刷卡記錄」原樣傳遞 |
| `transactions-recent.json` | `GET /transactions?scope=all&limit=6&offset=0`,不帶 `from` / `to`(總覽的最近 6 筆) | 200 | 不限日期，由新到舊 |
| `transactions-list.json` | `GET /transactions?from=2026-09-01&to=2026-09-30&scope=all&limit=200&offset=0` | 200 | `is_shared` 0/1、`account_name`、`user_name`;日期由新到舊 |
| `transactions-running-balance.json` | `GET /transactions?scope=all&limit=20&offset=0`(2026-12-06,上游 `31fb37f`,#386) | 200 | 每一列多了 `account_balance_after`:銀行存款、現金錢包、家庭共同基金有值(例如共同基金 6900、存款 94300、皮夾 1750);信用卡的列是 `null`。信用卡那列(「iOS 暫存餘額」,小額卡)是暫時記的一筆 50 元消費,錄完刪除,兩張卡的已出帳待繳款與未出帳款回到 16380／13000 與 0 |
| `transactions-running-balance-filtered.json` | `GET /transactions?scope=all&account_id=<iOS 測試存款>&limit=3&offset=0`(2026-12-06,上游 `31fb37f`,#386) | 200 | 依帳戶篩選又只取 3 筆:這 3 筆的 `account_balance_after`(94300、93700、93200)和沒篩選的 `transactions-running-balance.json` 同一筆完全一致,證明後端沿完整時間軸反推、不受篩選與分頁影響 |
| `transactions-create-personal-on-joint-fund.json` | `POST /transactions`,在常駐的「iOS 家庭共同基金」(`is_joint = 1`)記私帳(`is_shared: 0`,2026-12-06,上游 `308ad99`,#387) | 400 | `{success:false, error}`:「家庭公用帳戶禁止記錄為私帳，請改選個人私帳帳戶或切換為公帳」;後端攔下、沒有建立任何資料。`PUT /transactions/:id` 的訊息一樣(沒有另外錄:一般收支的 PUT 要有可改的公用帳戶收支,測試帳號上那幾筆都是成對的報銷,走另一條分支) |
| `recurring-create-personal-on-joint-fund.json` | `POST /recurring`,關聯帳戶是「iOS 家庭共同基金」(`is_joint = 1`)、`is_shared: 0`(2026-12-06,上游 `308ad99`,#388) | 400 | 「家庭公用帳戶禁止設定為私帳週期項目，請改選個人私帳帳戶或切換為公帳」;後端攔下、沒有建立任何項目。`PUT /recurring/:id` 的訊息一樣(沒有另外錄) |
| `transactions-account-filter.json` | `GET /transactions?scope=all&limit=200&offset=0&from=2026-01-01&to=2026-12-31&account_id=<iOS 測試存款>`(上游 ADR 0019) | 200 | 只回這個帳戶的 2 筆(`account_id` 都是存款帳戶) |
| `transactions-create-deferred.json` | `POST /transactions` 在「iOS 測試小額卡」記一筆 `defer_to_next_statement: 1`(上游 ADR 0020,錄完刪除) | 201 | 回應帶 `is_billed: 0`、`defer_to_next_statement: 1` |
| `transactions-card-billing-state.json` | `GET /transactions?…&account_id=<小額卡>`,卡上有兩筆:一筆延至下期、一筆日期在上期結帳日之前(後端建立時自動標成已出帳)(錄完都已刪除，卡的餘額還原) | 200 | 延至下期的 `is_billed: 0, defer_to_next_statement: 1`;已出帳的 `is_billed: 1` |
| `transactions-create-missing-fields.json` | `POST /transactions`,沒有 `account_id` | 400 | 「請填寫必填欄位」原樣傳遞 |
| `transactions-update.json` | `PUT /transactions/:id`,用暫時記的一筆(改成 75 元、個人私帳),錄完就刪掉 | 200 | 編輯成功 |
| `transactions-delete.json` | `DELETE /transactions/:id`,刪除上面那筆 | 200 | `{success, data: null}` 視為成功 |
| `transactions-delete-not-found.json` | 再刪一次同一個 id | 404 | 「紀錄不存在」原樣傳遞 |
| `export-transactions.csv` | `GET /export/csv?from=2026-09-01&to=2026-09-30` | 200,`text/csv` | UTF-8 加 BOM 的 CSV 原樣回傳(不是 JSON envelope) |
| `recurring-create-rent.json` | `POST /recurring`,週期支出「房租」12000,每月 5 號，關聯「iOS 測試存款」 | 201 | 新增成功 |
| `recurring-create-insurance.json` | `POST /recurring`,週期支出「年繳保費」24000,每年 15 號，不指定關聯帳戶 | 201 | `account_id` 是 `null` |
| `recurring-create-salary.json` | `POST /recurring`,週期收入「薪水」45000,每月 25 號，關聯「iOS 測試存款」 | 201 | 新增成功 |
| `recurring-create-missing-name.json` | `POST /recurring`,沒有 `name` | 400 | 「請填寫所有必填欄位」原樣傳遞 |
| `recurring-list.json` | `GET /recurring`,上面三項建立之後 | 200 | snake_case;`account_id` 可以是 `null`;JOIN 的 `account_name` |
| `recurring-amortize.json` | `GET /recurring/amortize`,同上 | 200 | 後端算好的 `monthly_expense` 14000、`monthly_income` 45000 |
| `recurring-update.json` | `PUT /recurring/:id`,用暫時建立的項目(改成每半年 20 號 360),錄完就刪掉 | 200 | 編輯成功(回傳更新後的資料列) |
| `recurring-delete.json` | `DELETE /recurring/:id`,刪除上面那個暫時項目 | 200 | `{success, data: null}` 視為成功 |
| `recurring-delete-not-found.json` | 再刪一次同一個 id | 404 | 「項目不存在」原樣傳遞 |
| `recurring-create-quarterly.json` | `POST /recurring`,週期支出「iOS 測試保險費」3000,每季 5 號、`month_of_cycle` 2 | 201 | 回傳 `month_of_cycle`(上游 `feabed3`) |
| `recurring-list-with-month.json` | `GET /recurring`,上面那項存在時 | 200 | 每項都帶 `month_of_cycle`;舊項目是 `1` |
| `recurring-update-month.json` | `PUT /recurring/:id`,把上面那項改成每半年、`month_of_cycle` 4 | 200 | 回傳更新後的 `month_of_cycle` |
| `recurring-delete-quarterly.json` | `DELETE /recurring/:id`,刪除上面那個暫時項目 | 200 | `{success, data: null}` |
| `recurring-list-scope-all.json` | `GET /recurring?scope=all`(上游 ADR 0016 起) | 200 | 多了 `is_shared`(0/1)、`account_is_joint`、`user_name`;全部 = 我建立的加上家人的家庭公帳 |
| `recurring-list-scope-household.json` | `GET /recurring?scope=household` | 200 | 測試帳號沒有家庭公帳項目,回空陣列 |
| `recurring-list-scope-personal.json` | `GET /recurring?scope=personal` | 200 | 我建立的個人私帳項目 |
| `recurring-amortize-scope-all.json` | `GET /recurring/amortize?scope=all` | 200 | 除了 `monthly_expense`、`monthly_income`,後端也回 `items`(iOS 不解碼) |
| `recurring-amortize-scope-household.json` | `GET /recurring/amortize?scope=household` | 200 | 兩個合計都是 0 |
| `forecast-scope-all.json` | `GET /forecast?scope=all`(上游 ADR 0016、0017 起) | 200 | 上游 5b2faa6 起:多 `startingBalance`、`cashTotal`、`bankTotal`;繳卡費是合併事件「繳卡費 · 卡名（已出帳）」(金額＝已出帳＋待出帳,沒有 💳);`minDate` 永遠有值。2026-10-06 重錄 |
| `forecast-card-billed-and-unbilled.json` | 暫時在「iOS 測試信用卡」記一筆私帳支出 880(未出帳),再 `GET /forecast?scope=all`(2026-10-07,錄完刪除該筆) | 200 | 60 天;已出帳與未出帳是兩筆獨立事件:「繳卡費 · iOS 測試信用卡（已出帳）」16,380(11/5)與「（未出帳）」880(12/5,識別碼 `card_due:<帳戶>:2026-12-05:unbilled`) |
| `forecast-settle-card-unbilled.json` | 同上,`POST /forecast/settle` 把未出帳那筆標成已繳(之後已取消還原) | 200 | `{event_key(含 :unbilled), is_settled:true}` |
| `forecast-card-unbilled-settled.json` | 同上標成已繳後 `GET /forecast?scope=all` | 200 | 未出帳那筆 `is_settled: true` 仍在清單 |
| `forecast-scope-household.json` | `GET /forecast?scope=household` | 200 | 測試帳號不在任何家庭:起始餘額 6900、沒有事件、最低餘額發生在第一天 |
| `forecast-scope-personal.json` | `GET /forecast?scope=personal` | 200 | 個人私帳:自己的帳戶與項目 |
| `forecast-scope-all-settled.json` | 先 `POST /forecast/settle` 把「房租」(`recurring:<id>:<日期>`)標成已繳，再 `GET /forecast?scope=all`(錄完已還原) | 200 | 房租 `is_settled: true`、仍在事件清單，最低餘額 61,570 → 73,570(後端把已繳的 12,000 排除);其他事件 `is_settled: false`、`can_settle: true` |
| `forecast-credit-card-recurring.json` | 暫時建立信用卡「iOS 測試週期卡」(結帳日 8、繳款日 18)與綁定它的週期支出「iOS 測試卡訂閱」(每月 6 號 500)，再 `GET /forecast?scope=all`(錄完全部刪除，上游 ADR 0019 第 4 點) | 200 | 訂閱的事件日期是**繳款日** 2026-10-18(不是每月 6 號)，名稱「iOS 測試卡訂閱 (iOS 測試週期卡 · 信用卡繳款日扣款)」照後端，`event_key` 的日期部分也是平移後的，`can_settle: true`;最低餘額 61,070 |
| `forecast-settle-credit-card-recurring.json` | 同上，`POST /forecast/settle` 把那筆訂閱事件標成已繳 | 200 | `{event_key, is_settled:true}` |
| `forecast-credit-card-recurring-settled.json` | 同上，標成已繳之後再 `GET /forecast?scope=all`(錄完已還原) | 200 | 訂閱事件 `is_settled: true`、仍在清單，最低餘額 61,070 → 61,570(後端排除已繳的 500) |
| `forecast-settle-on.json` | `POST /forecast/settle {event_key, settled:true}`(上游 ADR 0018) | 200 | `{event_key, is_settled:true}` |
| `forecast-settle-off.json` | 同上 `settled:false` | 200 | `{event_key, is_settled:false}` |
| `forecast-settle-invalid.json` | 同上少了 `event_key` | 400 | 「缺少 event_key」原樣傳遞 |
| `forecast-purchase-scope-household.json` | `POST /forecast/purchase-check {amount:10000, scope:household}` | 200 | 不建議購買、`affectedGoals` 空(公帳視角不檢核個人儲蓄目標) |
| `forecast-purchase-scope-personal.json` | `POST /forecast/purchase-check {amount:10000, scope:personal}` | 200 | 放心購買、`affectedGoals` 帶出儲蓄目標 |
| `recurring-create-shared.json` | `POST /recurring`,週期支出「iOS 測試網路費」899,`is_shared: 1` | 201 | 回傳 `is_shared`、`user_name`(上游 ADR 0016) |
| `recurring-update-ownership.json` | `PUT /recurring/:id`,把上面那項改成 `is_shared: 0` | 200 | 回傳更新後的 `is_shared` |
| `recurring-delete-shared.json` | `DELETE /recurring/:id`,刪除上面那個暫時項目 | 200 | `{success, data: null}` |
| `export-recurring.csv` | `GET /export/recurring` | 200,`text/csv` | UTF-8 加 BOM 的 CSV 原樣回傳 |
| `goals-list-empty.json` | `GET /goals`,測試帳號還沒有任何儲蓄目標時 | 200 | 空清單 |
| `goals-create-trip.json` | `POST /goals`,✈️「沖繩旅遊」60000,每月預留 5000,截止日 2027-03-31 | 201 | 建立成功 |
| `goals-create-emergency.json` | `POST /goals`,🏥「緊急備用金」100000,沒有每月預留與截止日 | 201 | `deadline` 是 `null` |
| `goals-create-missing-name.json` | `POST /goals`,沒有 `name` | 400 | 「請填寫目標名稱和金額」原樣傳遞 |
| `goals-deposit.json` | `POST /goals/:id/deposit {amount: 3000}`,存入「沖繩旅遊」 | 200 | 回傳更新後的目標(已存 3000) |
| `goals-deposit-capped.json` | 用暫時建立的 🎒「iOS 小目標」(目標 1000)存入 5000 | 200 | 後端把已存金額卡在目標金額 1000 |
| `goals-deposit-invalid.json` | `POST /goals/:id/deposit {amount: 0}` | 400 | 「金額必須大於 0」原樣傳遞 |
| `goals-new-default.json` | `POST /goals {name, target_amount}`(沒帶圖示;上游 efd5064,錄完刪除) | 200 | 後端預設存 `emoji: "target"` |
| `goals-new-key.json` | 同上帶 `emoji: "plane"` | 200 | 圖示代號原樣存回 |
| `goals-list-icon-keys.json` | `GET /goals`,舊資料(✈️、🏥)與上面兩個新目標並存 | 200 | 同一個欄位新舊值並存(emoji 與代號);錄完刪除兩個新目標 |
| `goals-list.json` | `GET /goals`,上面三個目標建立並存入之後 | 200 | snake_case;`deadline` 可以是 `null`;含已達成的目標 |
| `goals-update.json` | `PUT /goals/:id`,改暫時目標(改名、改 emoji、不送 `deadline`),錄完就刪掉 | 200 | 沒送 `deadline` 時後端清成 `null`;已存金額不變(後端的 PUT 不動 `saved_amount`) |
| `goals-delete.json` | `DELETE /goals/:id`,刪除上面那個暫時目標 | 200 | `{success, data: null}` 視為成功 |
| `goals-delete-not-found.json` | 再刪一次同一個 id | 404 | 「目標不存在」原樣傳遞 |
| `stats-category.json` | `GET /transactions/summary/category?month=2026-09&scope=all` | 200 | 依金額由大到小(購物 880、餐飲 120),不含「信用卡還款」 |
| `stats-category-personal.json` | 同上，`scope=personal` | 200 | 我記的支出(已花的來源之一) |
| `stats-category-empty.json` | 同上，`month=2026-08` | 200 | 空清單 |
| `stats-monthly.json` | `GET /transactions/summary/monthly?year=2026&scope=all` | 200 | 每個月的收入、支出各一列(`month`、`type`、`total`) |
| `stats-household-shares-empty.json` | `GET /transactions/summary/household-shares?month=2026-09`,測試帳號沒有家庭群組時 | 200 | 空清單 |
| `stats-household-shares.json` | 同上。先讓測試帳號自己建立一個只有自己的家庭群組「iOS 測試家庭」,錄完就離開(最後一位成員離開時，後端會刪掉整個家庭群組) | 200 | `user_id`、`user_name`、`total`;兩人的分攤建議用單元測試驗證 |
| `budgets-list-empty.json` | `GET /budgets?month=2026-09`,還沒有任何預算額度時 | 200 | 空清單 |
| `budgets-put-create.json` | `PUT /budgets`,餐飲 5000(新增) | 200 | 回傳設定後的資料列 |
| `budgets-put-update.json` | `PUT /budgets`,餐飲改成 100(同分類同月份會調整原本那筆) | 200 | 同一個 `id` |
| `budgets-put-missing-amount.json` | `PUT /budgets`,沒有 `amount` | 400 | 「請填寫所有欄位」原樣傳遞 |
| `budgets-list.json` | `GET /budgets?month=2026-09`,餐飲 100、購物 1000 設定之後 | 200 | 後端算好的 `spent` 與 `over`(餐飲超支、購物 88%)。舊格式(沒有 `summary`),驗證補上分類合計 |
| `forecast.json` | `GET /forecast`,台灣時間 2026-09-28 早上錄的 | 200 | camelCase;(舊回應)30 天逐日餘額、`minBalance`、`minDate`、`willOverdraft`、預定收支(房租、薪水)。第一天是 2026-09-27,因為當時後端用 UTC 的今天(`bd0507b` 已改用台灣時間) |
| `forecast-purchase-safe.json` | `POST /forecast/purchase-check {amount: 1000}` | 200 | 放心購買;`affectedGoals` 列出所有有每月預留的儲蓄目標，不管評估結果是哪一種 |
| `forecast-purchase-caution.json` | 同上 `{amount: 50000}`。錄之前先把「沖繩旅遊」的每月預留暫時改成 20000,錄完改回 5000 | 200 | 審慎評估(`affectsSavings: true`) |
| `forecast-purchase-danger.json` | 同上 `{amount: 60000}` | 200 | 不建議購買，最低餘額 -6560 |
| `forecast-purchase-invalid.json` | 同上 `{amount: 0}` | 400 | 「請輸入有效金額」原樣傳遞 |
| `bot-bindings-empty.json` | `GET /bot/bindings`,測試帳號還沒有機器人綁定時 | 200 | 空清單 |
| `bot-pairing-code.json` | `POST /bot/pairing-code` | 200 | 6 碼大寫英數的綁定驗證碼、`expires_in_seconds: 600` |
| `bot-simulate-missing-text.json` | `POST /bot/test-simulate {text: "", platform: "line"}` | 400 | 「請輸入測試訊息」原樣傳遞 |
| `bot-simulate-expense.json` | 同上 `{text: "午餐 120"}`。**會在測試帳號寫入一筆真的收支明細**(預期的結果) | 200 | `reply` 是機器人的回覆文字;上游 aa57b1b 起沒有 emoji(▪ 符號)。2026-10-06 重錄(明細已刪除) |
| `bot-simulate-query.json` | 同上 `{text: "查帳"}` | 200 | 查帳不寫入任何資料 |
| `bot-bindings.json` | `GET /bot/bindings`,模擬對話之後 | 200 | 後端會自動建立「模擬測試助手」的 LINE 綁定 |
| `bot-unbind.json` | `DELETE /bot/bindings/:id`,解除上面那個綁定;錄完測試帳號回到沒有綁定 | 200 | 只回 `{success, message}` |
| `households-current-none.json` | `GET /households/current`,測試帳號沒有家庭群組時 | 200 | `household: null`、`myRole: null` |
| `households-join-invalid.json` | `POST /households/join {code: "FAM-0000"}`。0 不在後端的邀請碼字元表裡，這組不可能存在，不會誤加入別人的家庭 | 404 | 「邀請碼無效或已過期」原樣傳遞 |
| `households-create-missing-name.json` | `POST /households {name: "  "}` | 400 | 「請輸入家庭名稱」原樣傳遞 |
| `households-create.json` | `POST /households {name: "iOS 測試家庭"}`,測試帳號自己建立 | 201 | 我是家庭管理員 |
| `households-current.json` | `GET /households/current`,上面那個家庭群組 | 200 | 成員名冊：`user_id`、`role`、`joined_at`(UTC 的 `YYYY-MM-DD HH:MM:SS`)、`name`、`email` |
| `households-invite.json` | `POST /households/invite` | 200 | `code` 是 `FAM-XXXX`,`expires_at` 是有毫秒的 ISO 8601 |
| `households-join-already-member.json` | 已經在家庭群組裡時 `POST /households/join` | 400 | 「你已經加入家庭群組，無法重複加入」原樣傳遞 |
| `households-invite-none.json` | 沒有家庭時 `POST /households/invite` | 400 | `{success:false, error}` 原樣傳遞;測試把狀態碼換成 403，驗證權限不足的 403 走同一條路(測試帳號只有自己一人、是家庭管理員，錄不到真正的 403) |
| `households-remove-self.json` | 家庭管理員 `DELETE /households/members/自己` | 400 | 「請使用離開家庭功能」原樣傳遞 |
| `households-leave.json` | `DELETE /households/leave`。測試帳號是唯一的成員，離開後後端會刪掉整個家庭群組 | 200 | 只回 `{success, message}`,沒有 `data` |
| `households-leave-none.json` | 再離開一次 | 400 | 「你未加入任何家庭」原樣傳遞 |

### 對齊上游 `bd0507b`(#43)

以下是 2026-09-28 對 `bd0507b` 的後端錄的。

| fixture | 請求 | HTTP | 用來驗證 |
|---|---|---|---|
| `accounts-create-cash.json` | `POST /accounts`,建立現金「iOS 測試皮夾」(`type: cash`,餘額 1500,個人私帳) | 201 | 建立後的回應 |
| `accounts-list-with-cash.json` | `GET /accounts?scope=all`,上面那個現金建立之後 | 200 | `type: "cash"` 解讀成現金;把它改成不認得的類型時只略過那一個 |
| `accounts-balance-with-cash.json` | `GET /accounts/balance?scope=all`,同上 | 200 | `cashTotal` 1500;`available` 由後端算好，含現金(1500 + 101700 − 24380 − 5000 = 73820) |
| `accounts-list-household.json` | `GET /accounts?scope=household` | 200 | 只回傳歸屬家庭共同基金(`is_joint = 1`)的帳戶:「iOS 家庭共同基金」 |
| `accounts-list-household-card-advance.json` | `GET /accounts?scope=household`(2026-10-03,上游 `4fbf863`),測試帳號的個人信用卡記了一筆公帳支出 777 之後;錄完把交易刪掉，帳號還原 | 200 | 公帳範圍多回自己有家庭代墊欠款的個人信用卡(`shared_debt` 777、`unbilled` 777、沒有 `is_masked`);確認 prod 已部署 ADR 0015。**錄不到他人的脫敏卡**(需要第二個帳號)，`is_masked` 的解碼測試用這份真實回應手改欄位，測試裡有註明 |
| `accounts-balance-household-card-advance.json` | `GET /accounts/balance?scope=household`,同上 | 200 | 私卡的家庭代墊算進信用卡待繳:`ccUnbilled` 777、淨可用餘額 `available` 6123 = 6900 − 777 |
| `accounts-balance-personal.json` | `GET /accounts/balance?scope=personal` | 200 | 不含歸屬家庭共同基金的帳戶：活存帳戶 94700(少了共同基金 7000)、淨可用餘額 66820 |
| `accounts-transfer-atm.json` | `POST /accounts/transfer`,「iOS 測試存款」轉 500 到「iOS 測試皮夾」,日期 2026-09-28,備註「ATM 提款」 | 200 | 訊息在 `data.message`;後端建立兩筆「ATM提款」收支明細;上游 efd5064 起訊息箭頭是 `->`(原本 ➡️)。2026-10-06 重錄:轉帳明細是系統分類刪不掉,錄完反向轉帳 500 還原餘額 |
| `accounts-transfer-same-account.json` | 同上，轉出與轉入都是「iOS 測試皮夾」 | 400 | 「轉出與轉入帳戶不能相同」原樣傳遞 |
| `accounts-transfer-insufficient.json` | 同上，從「iOS 測試皮夾」轉 999999 | 400 | 「轉出帳戶餘額不足（目前餘額：NT$ 2,000）」原樣傳遞 |
| `transactions-list-with-transfer.json` | `GET /transactions?from=2026-09-28&to=2026-09-28&scope=all&limit=200&offset=0`,上面的 ATM 提款之後 | 200 | 兩筆分類「ATM提款」(一筆支出、一筆收入)是系統分類 |
| `transactions-create-cash-advance.json` | `POST /transactions`,「iOS 測試皮夾」家庭公帳支出 餐飲 250「全家晚餐」 | 201 | 用個人現金付公帳支出(個人現金公帳代墊) |
| `households-advances.json` | `GET /households/advances`。先讓測試帳號自己建立一個只有自己的家庭群組「iOS 測試家庭」,錄完下面三份就離開 | 200 | snake_case;累計代墊 250、已報銷 0、待報銷 250;代墊明細帶扣款帳戶名稱與類型 |
| `households-reimburse.json` | `POST /households/reimburse`,從「iOS 家庭共同基金」撥 100 給自己的「iOS 測試存款」 | 200 | 訊息在 `data.message`;後端建立兩筆「公帳代墊報銷」收支明細 |
| `households-reimburse-not-joint.json` | 同上，撥款帳戶用個人的「iOS 測試存款」 | 400 | 「撥款帳戶必須為家庭共同基金公帳 (公用帳戶)」原樣傳遞 |
| `households-advances-after-reimburse.json` | `GET /households/advances`,上面的報銷之後 | 200 | 已報銷 100、待報銷 150;報銷明細帶收款帳戶名稱 |
| `households-advances-with-time.json` | **手寫**(不是 prod 實錄):`households-advances-after-reimburse.json` 的代墊與報銷明細各加 `created_at: "2026-09-27 19:57:02"`。測試帳號沒有加入家庭,依上游 718ace9 的原始碼(B:handlers/households.ts)補欄位;格式與 `GET /transactions` 的 `created_at` 相同(UTC,無時區標記) | 200 | 718ace9 起明細帶 `created_at` |
| `households-advances-no-household.json` | `GET /households/advances`,離開測試家庭群組之後 | 200 | 沒有家庭群組時是空陣列 |

### 對齊上游 `b5cbe09`(#45)

以下是 2026-09-29 對 `b5cbe09` 的後端錄的。

| fixture | 請求 | HTTP | 用來驗證 |
|---|---|---|---|
| `households-advances-with-receiving.json` | `GET /households/advances`。先讓測試帳號自己建立只有自己的家庭群組「iOS 測試家庭」,錄完就離開 | 200 | 每位成員多 `receiving_accounts`(`id`、`name`、`type`,只有 `bank`、`cash`,不含餘額);測試帳號的「iOS 測試存款」「iOS 測試皮夾」 |
| `accounts-reconcile.json` | `POST /accounts/:id/reconcile`,「iOS 測試信用卡」(結帳日 15 號;9/15 之後沒有消費，未出帳本來就是 0) | 200 | 訊息在 `data.message`,另外有 `unbilled`、`shared_debt`、`personal_debt` |
| `accounts-reconcile-not-card.json` | 同上，帶「iOS 測試存款」的 id | 404 | 「信用卡不存在或無權限」原樣傳遞 |
| `accounts-reconcile-preview.json` | `GET /accounts/:id/reconcile-preview`(上游 `8ff5179`,#380),「iOS 測試信用卡」(結帳日 15 號)先記 5 筆暫存收支:12/1 午餐 1200、11/28 延至下期 500、11/25 刷退 300、11/20 公帳 800、10/10 歷史 2000 | 200 | 外層 camelCase、明細 snake_case;4 筆仍未出帳、1 筆歷史待歸入(`priorToSettleTransactions`),`hasChanges` true。錄完刪掉 5 筆收支 |
| `accounts-reconcile-preview-no-diff.json` | 同上,暫存信用卡「iOS 暫存卡校準」(沒有結帳日、沒有收支) | 200 | `hasChanges` false、差額 0、沒有明細 |
| `accounts-reconcile-preview-no-statement-day.json` | 同一張暫存卡記一筆 12/2 晚餐 650 之後 | 200 | `hasStatementDay` false,區間與 `prevStatementDate` 是 null;錄完刪掉暫存卡(收支一併刪除) |
| `accounts-reconcile-preview-missing.json` | 帶不存在的卡 id | 404 | 「信用卡不存在或無權限」原樣傳遞 |

### 對齊上游 `97f4789`(#98)

以下是 2026-10-01 對 `97f4789` 的後端錄的，用的是測試帳號自己的資料，沒有建立或加入家庭。錄之前先用唯讀的 `GET` 比對現況，只重錄真的變了的:

- 交易列(`GET /transactions`)的每一筆多了 `unbilled_offset`(信用卡還款沖到未出帳款的部分，校準用)。iOS 不解碼、不使用。
- 出帳作業的訊息文字改了:成功是「帳單出帳作業完成！已轉入已出帳待繳款。」,沒有未出帳款是「目前無未出帳金額需出帳」。
- 資產帳戶的資料列多了 `last_rollover_at`(`f32ff6c` 就有，iOS 不解碼)。
- 沒變、不重錄:扣款還款與校準的回應形狀和訊息都沒變;家庭的三則訊息(「家庭群組群組」的疊字)`97f4789` 修掉了，而現有的 fixture 本來就是沒有疊字的文字，所以也不用重錄。

| fixture | 請求 | HTTP | 用來驗證 |
|---|---|---|---|
| `transactions-list-unbilled-offset.json` | `GET /transactions?from=2026-09-01&to=2026-09-30&scope=all&limit=200&offset=0`(唯讀) | 200 | 每筆多 `unbilled_offset`,解讀不受影響;包含 4 筆系統分類(ATM提款、公帳代墊報銷)與 1 筆餐飲 |
| `accounts-rollover-statement.json`、`accounts-rollover-statement-none.json` | 見上面「清單」兩列，已用 `97f4789` 重錄 | 200、400 | 訊息原樣傳遞 |

**錄完的狀態**:「iOS 測試小額卡」做過出帳作業，已出帳待繳款 13000、未出帳 0。測試帳號沒有家庭，也沒有留下暫時資料。

### 對齊上游 `f32ff6c`(#54)

`da82a11` 和 `f32ff6c` 沒有新增或變更 fixture。回應的形狀沒變，只有資產帳戶的資料列多了 `last_rollover_at`(上一次結帳日出帳作業的時間),iOS 不解碼，所以不重錄。

後端有幾則訊息的文字改了，例如「紀錄不存在」改成「交易記錄不存在」。上面各表引用的是錄製當時的原文;iOS 原樣顯示後端的訊息，不依文字判斷。出帳作業的兩則訊息在 `97f4789` 又改了，已重錄(見上一節)。

### 從缺:`auth-register-success.json`

2026-09-28 用 `POST /auth/register` 註冊測試帳號時，當時的腳本沒有先建立 `Fixtures/` 目錄，後端回了成功(429 bytes),回應卻沒寫進檔案。註冊同一個 email 只能成功一次，之後只會回 409「此 Email 已被使用」。腳本已經修正成先確認寫得進檔案再打 API。

要補錄註冊成功的回應，得再註冊一個專用 email,需要維護者同意。在那之前，註冊成功的解碼測試沿用 `auth-login-success.json`:後端 `/auth/register` 與 `/auth/login` 回傳的 `data` 形狀相同(`{token, user: {id, email, name}}`)。

### 從缺:加入家庭成功、移除成員成功

兩者都需要第二個帳號:加入得有別人的邀請碼，移除得有另一位一般成員。測試帳號只能加入自己建立的測試家庭，註冊第二個帳號需要維護者同意，所以沒有錄。

- `POST /households/join` 成功時，iOS 只看 `success`,不讀 `data`。
- `DELETE /households/members/:userId` 成功時回 `{success, message}`,形狀跟 `households-leave.json` 一樣。

### 對齊上游 `42149e7`(#236、#237)

以下是 2026-10-10 對 `38f0a88`～`42149e7` 的後端錄的。**舊的 fixture 不重錄**:新欄位都是加欄位(`account_is_joint`、`account_type`、`reimbursement_id`),舊的回應是新回應的子集,解碼要能容忍;新行為用下面新增的 fixture 驗證。錄製時測試帳號暫時建立家庭「iOS 測試家庭」(錄完離開)、在共同基金記一筆公帳午餐 80、用個人現金墊付一筆公帳交通 120,再從共同基金勾選那筆墊付撥款報銷;錄完刪掉能刪的兩筆收支、離開家庭,帳戶餘額用帳戶更新還原到錄製前。**無法還原的**:報銷產生的兩筆「公帳代墊報銷」系統紀錄(後端禁止刪除,跟先前的報銷 fixture 一樣),所以測試帳號的收支比錄製前多 2 筆。

| fixture | 請求 | HTTP | 用來驗證 |
|---|---|---|---|
| `households-advances-itemized.json` | `GET /households/advances`(先記兩筆個人墊付:全家晚餐 250、代墊捷運 120;已有舊的報銷 100) | 200 | `pending_reimburse` = 未結清明細加總 370(不是累計代墊 370 減已報銷 100) |
| `households-reimburse-itemized.json` | `POST /households/reimburse`,`advance_ids` 只帶「代墊捷運」的 ID,金額 120,從「iOS 家庭共同基金」撥到「iOS 測試存款」 | 200 | 請求的 `advance_ids`;回應形狀跟既有的報銷一樣 |
| `households-advances-after-itemized-reimburse.json` | 上面的報銷之後 `GET /households/advances` | 200 | 被勾選的代墊從 `advance_items` 移出;`total_reimbursed` 220、`pending_reimburse` 250(只剩全家晚餐) |
| `transactions-list-shared-states.json` | `GET /transactions?scope=all&limit=200&offset=0`(同一個時點) | 200 | 公帳三態:共同基金直接扣款(`account_is_joint: 1`)、個人墊付待報銷(`account_is_joint: 0`、`reimbursement_id: null`)、個人墊付已撥款(`reimbursement_id` 有值);另有 `account_type` |
| `stats-monthly-all-records.json` | `GET /transactions/summary/monthly?year=2026&scope=all` | 200 | 不再排除任何分類(ATM 提款、內部轉帳、公帳代墊報銷都算進收入與支出) |

**沒錄到的**:`38f0a88` 的「結帳日當天保留未出帳」只在信用卡結帳日當天才看得到差異,錄製當天(2026-10-10)測試帳號的信用卡結帳日是 15 號,所以沒有新的帳戶 fixture;iOS 顯示後端回傳的信用卡數字,不受影響(#243 核對相關文字)。

### 對齊上游 `10b7b03`(上游 ADR 0024)

2026-10-16 對 `2a1a238`～`10b7b03` 的後端錄的。**錄製方式**:出帳作業現在會依底層明細冪等重算卡上的餘額,而測試帳號既有兩張卡的 `balance` 是建立時給的種子值(不是從明細算出來的),直接出帳會把它覆寫掉。所以用暫存卡「iOS 暫存卡」(結帳日 15 號)錄:先記六筆(本期午餐 1,200、本期刷退 300、本期延期 800、上期延入 500、上期已出帳 400、下期消費 150),錄完刪除暫存卡(連同明細),測試帳號回到原狀。沒設結帳日的卡另建一張暫存卡錄,同樣刪除。

| fixture | 請求 | HTTP | 用來驗證 |
|---|---|---|---|
| `accounts-rollover-preview.json` | `GET /accounts/:id/rollover-preview`,暫存卡,還沒出過帳 | 200 | 頂層 camelCase、明細 snake_case;`is_initially_deferred`(只有「本期延期」是 true,「上期延入」是 false)、`is_prior_deferred`;基準值 `baseNetBilled` 400、`baseNetUnbilled` 150;`StatementPreview.outlook` 維持開窗延期時等於後端的 `netRolledAmount` 1400、`projectedBalance` 1800、`projectedUnbilled` 950 |
| `accounts-rollover-preview-rolled.json` | 出帳之後再 `GET .../rollover-preview` | 200 | `hasRolledCycle: true`;延期的那筆仍是 `is_initially_deferred: true`;上期延入款已出帳,不在明細裡 |
| `accounts-rollover-preview-empty.json` | `GET .../rollover-preview`,「iOS 測試小額卡」本期沒有明細 | 200 | `transactions: []`,翻成空清單 |
| `accounts-rollover-preview-no-statement-day.json` | `GET .../rollover-preview`,沒設結帳日的暫存卡 | 200 | `statementDate`、`prevStatementDate` 是**空字串**,翻成沒有區間;未出帳的消費照常列出 |
| `accounts-rollover-statement-missing.json` | `POST /accounts/nonexistent-card/rollover-statement` | 404 | 「信用卡不存在」原樣傳遞(預覽的 404 同樣訊息) |

`POST .../rollover-statement` 的 body 是 `{"deferredTxIds": [...]}`(都不延期送空陣列);舊的不帶 body 也能用(後端把它當空陣列),iOS 一律帶。

### 對齊上游 `fe90634`(#257、#258、#259)

2026-10-17 對 `a4c0f4b`～`fe90634`(ADR 0025～0030)的後端錄的。**一次家庭情境涵蓋三張票**:測試帳號暫時建立家庭「iOS 測試家庭」,建三張暫存卡(「iOS 暫存卡25」結帳日 25 號、「iOS 暫存卡15」結帳日 15 號、「iOS 暫存卡無結帳日」),錄的當天是 2026-10-17(25 號的結帳日還沒到、15 號的已過)。卡 25 記:家庭晚餐 600(公帳)、家庭交通 400(公帳)、個人購物 300、公帳刷退 100、上期延入 250(8/20,標延期)、結帳日之後的消費 150(9/30)。錄製順序:預覽 → 帳戶清單 → 家庭代墊統計 → 報銷家庭晚餐(從「iOS 家庭共同基金」撥 600 給「iOS 測試存款」)→ 標記家庭交通為已額外處理 → 解除報銷(兩種)→ 卡 25 出帳(延期上期延入款)→ 再錄預覽與帳戶清單 → 共同基金繳家庭代墊 500。錄完刪三張暫存卡、離開家庭,「iOS 測試存款」「iOS 家庭共同基金」的餘額用帳戶更新還原到 94,300 與 6,900,其餘帳戶逐項核對與錄製前相同。**無法還原的**:報銷與繳款產生的「公帳代墊報銷」「信用卡還款」系統紀錄(後端禁止刪除),測試帳號的收支比錄製前多幾筆,跟先前的報銷 fixture 一樣。

**後端行為備忘**(照實錄,不是 iOS 要修的):出帳之後再開預覽,上期延入款(`上期延入` 那筆)仍是 `is_initially_deferred: false`、`is_prior_deferred: true`(ADR 0030 §2:上期延入一律預設列入);預覽的 GET 會補寫 `billed_statement_date`(不是純讀取);出帳回應的 `unbilled` 與之後帳戶清單的 `unbilled` 不一致(前者含延期的上期延入款 250,後者 150),iOS 以重新載入的帳戶清單為準。

| fixture | 請求 | HTTP | 用來驗證 |
|---|---|---|---|
| `accounts-rollover-preview.json`(取代 0024 的錄製) | `GET /accounts/:id/rollover-preview`,卡 25,還沒出過帳 | 200 | `startDate`/`endDate`(8/26～9/25,結帳日未到結算上一期)、`statusLabel: before_statement`、`baseUnbilledCount`、明細的 `reimbursement_id`;試算在開窗時等於後端的 `netRolledAmount` 1450、`sharedDebt` 900、`personalDebt` 550 |
| `accounts-rollover-preview-after-statement.json` | 同上,卡 15 | 200 | 結帳日已過(9/16～10/15)、`after_statement`;延期的 500 開窗就是延期 |
| `accounts-rollover-preview-rolled.json` | 卡 25 出帳(延期上期延入款)之後 | 200 | `hasRolledCycle: true`、區間不變;上期延入款仍預設納入 |
| `accounts-rollover-preview-reimbursed.json` | 報銷家庭晚餐之後 | 200 | 該筆 `reimbursement_id` 是撥款流水 ID;`sharedDebt` 300、`personalDebt` 1150 |
| `accounts-rollover-preview-external-settled.json` | 標記家庭交通為已額外處理之後 | 200 | `reimbursement_id: "EXTERNAL_SETTLED"`;`sharedDebt` 0 |
| `accounts-rollover-preview-empty.json` | 「iOS 測試小額卡」本期沒有明細 | 200 | `transactions: []` |
| `accounts-rollover-preview-no-statement-day.json` | 沒設結帳日的暫存卡(取代先前 200 的錄製) | **400** | 「此信用卡尚未設定每月結帳日…」原樣傳遞 |
| `accounts-rollover-statement.json` | `POST .../rollover-statement`,卡 25,body 延期上期延入款 | 200 | 回應多了 `startDate`、`endDate`、`displayText`、`statusLabel`;訊息原樣傳遞 |
| `accounts-rollover-statement-none.json` | 對本期沒有刷卡記錄的「iOS 測試信用卡」出帳 | 400 | 「目前結帳週期內無任何刷卡記錄」 |
| `accounts-rollover-statement-no-statement-day.json` | 對沒設結帳日的卡出帳 | 400 | 同預覽的訊息 |
| `accounts-list-debt-matrix.json` | `GET /accounts?scope=all`,卡 25 出帳之後 | 200 | 信用卡多四個欄位 `billed_shared_debt`(900)、`billed_personal_debt`(300)、`unbilled_shared_debt`(0)、`unbilled_personal_debt`(150) |
| `accounts-list-debt-matrix-after-shared-payment.json` | 共同基金繳家庭代墊 500 之後 | 200 | 先沖已出帳公帳:`billed_shared_debt` 900 → 400 |
| `accounts-pay-credit-card-shared-from-fund.json` | `POST /accounts/pay-credit-card`,共同基金繳卡 25 公帳 500 | 200 | 回應多 `bank_balance`、`card_balance`、`card_unbilled` |
| `households-advances-refund-and-surplus.json` | `GET /households/advances`(報銷前) | 200 | 公帳刷退(`type: "income"`)以負項進待報銷;`total_reimbursed` 220 但 `linked_reimbursed` 0 → `unlinked_reimbursed` 220(溢撥預收);刷卡代墊帶 `is_billed`、`defer_to_next_statement` |
| `households-advances-with-settled-items.json` | 報銷家庭晚餐之後 | 200 | `settled_items` 多一筆(`reimbursement_id` 是撥款流水);`linked_reimbursed` 600、待報銷 550 |
| `households-advances-external-settled.json` | 標記家庭交通為已額外處理之後 | 200 | `settled_items` 有 `reimbursement_id: "EXTERNAL_SETTLED"`;待報銷 150;`linked_reimbursed` 仍 600(不計入已額外處理) |
| `households-advances-after-unlink.json` | 兩筆都解除報銷之後 | 200 | 都回到待報銷;`linked_reimbursed` 0、`unlinked_reimbursed` 820 |
| `households-advances-mark-settled.json` | `POST /households/advances/mark-settled`,勾選家庭交通 | 200 | `{success, data: {message, count}}`(訊息在 `data.message`;解除報銷的訊息則在最上層 `message`) |
| `households-advances-mark-settled-empty.json` | `advance_ids: []` | 400 | 「請至少勾選一筆…」 |
| `households-advances-mark-settled-no-household.json` | 沒有家庭時 | 400 | 「尚未建立或加入家庭群組」 |
| `households-advance-unlink.json` | `POST /households/advances/:id/unlink`,已額外處理的家庭交通 | 200 | 只回 `{success, message}`,沒有 `data` |
| `households-advance-unlink-not-settled.json` | 再解除一次 | 400 | 「該筆收支尚未報銷或非已結清項目」 |
| `households-advance-unlink-missing.json` | 不存在的 ID | 404 | 「找不到該筆收支明細」 |
| `households-advance-unlink-no-household.json` | 沒有家庭時 | 400 | 「尚未建立或加入家庭群組」 |

| `accounts-list-household-masked-card-debt-matrix.json` | **手寫**(不是 prod 實錄):他人私卡脫敏後的回應,依上游 `fe90634` 的 `backend/src/handlers/accounts.ts` 組成——`balance` 是已出帳公帳、`unbilled` 是未出帳公帳、私帳欄位 0、`credit_limit: null`、`is_masked: true`(拿卡 25 的回應改欄位) | — | 脫敏的卡直接用 `balance`/`unbilled` 當已出帳公帳/未出帳公帳,不需特別翻譯。測試帳號沒有第二個帳號,錄不到 |
| `transactions-list-shared-states-external-settled.json` | `GET /transactions?scope=all&limit=200&offset=0`(同一個時點,標記家庭交通為已額外處理之後) | 200 | 收支明細的 `reimbursement_id` 是 `EXTERNAL_SETTLED` → 「家庭公帳・已額外處理」;撥款流水 ID 仍是已撥款 |

**舊 fixture 不重錄**:`accounts-list*.json` 等沒有新欄位的回應,解碼要能容忍(視為 0)。他人私卡脫敏的四欄位回應需要第二個帳號,測試帳號錄不到,另外**手寫**一份(見 #258 的測試說明)。

### 對齊上游 `3d09060`(信用卡預設扣款帳戶,#262)

2026-10-18 錄的。測試帳號建暫存卡「iOS 暫存卡扣款」綁定「iOS 測試存款」,依序列表、編輯不送欄位、更換、清除;另建暫存活存「iOS 暫存活存」測試非信用卡、再建「iOS 暫存卡懸空」綁定它、刪掉暫存活存錄懸空的回應。錄完全部暫存帳戶已刪除,其餘帳戶逐項核對與錄製前相同。

| fixture | 請求 | HTTP | 用來驗證 |
|---|---|---|---|
| `accounts-create-credit-card-payment-account.json` | `POST /accounts`,信用卡帶 `payment_account_id` | 201 | 回應多 `payment_account_id` |
| `accounts-list-payment-account.json` | `GET /accounts?scope=all` | 200 | 每個帳戶都有 `payment_account_id`、`payment_account_name`;綁定的卡有 ID 與名稱,沒綁定是 null |
| `accounts-update-keeps-payment-account.json` | `PUT /accounts/:id` **不送** `payment_account_id`(只改名稱) | 200 | 綁定保留 |
| `accounts-update-change-payment-account.json` | `PUT` 送另一個活存帳戶 ID | 200 | 綁定換掉 |
| `accounts-update-clear-payment-account.json` | `PUT` 送 `"payment_account_id": null` | 200 | 綁定清除(所以 iOS 要送明確的 null) |
| `accounts-create-bank-ignores-payment-account.json` | `POST /accounts`,**活存帳戶**也帶 `payment_account_id` | 201 | 後端忽略(存成 null),只有信用卡會寫入 |
| `accounts-list-payment-account-dangling.json` | 綁定的活存帳戶被刪除之後的 `GET /accounts` | 200 | 卡上還留著 `payment_account_id`、`payment_account_name` 是 null(懸空) |
| `accounts-list-payment-single.json` | 「iOS 測試信用卡」綁「iOS 測試存款」之後的 `GET /accounts`(上游 `f8b9cae`,#379) | 200 | 綁定的卡有 `payment_account_balance`(94300)、`payment_account_is_joint`(0)、`payment_account_bound_count`(1)、`payment_account_bound_billed_total`(16380);沒綁的卡四個都是 null。錄完解除綁定 |
| `accounts-list-payment-shared-bank.json` | 兩張卡都綁「iOS 測試存款」 | 200 | 兩張卡的張數都是 2、合計已出帳 29380。錄完解除綁定 |
| `accounts-list-payment-insufficient.json` | 兩張卡都綁「iOS 家庭共同基金」 | 200 | 餘額 6900 小於合計 29380(存款不足),`payment_account_is_joint` 是 1。錄完解除綁定 |
| `accounts-list-payment-unset.json` | 兩張卡都沒綁 | 200 | 四個扣款帳戶資訊欄位都是 null(他人私帳活存帳戶也是 null) |
| `forecast-365-days.json` | `GET /forecast`(2026-10-23,上游 `aecab6b`) | 200 | 預測延長到 12 個月:365 筆逐日餘額(#276);其他預測 fixture 是 60 天或更舊的期程,形狀相同,不重錄 |

### OAuth(#334,2026-11-15,後端 `c899f01`)

`/oauth/*` 不是 `{success, data}` envelope,也不是 JSON body:用 `scripts/record-oauth-fixtures.sh` 一次錄完(不用 `record-fixture.sh`)。腳本用測試帳號走一次授權碼流程:`GET /oauth/authorize` 從 Worker 登入頁取 `csrf_token` → `POST /oauth/authorize`(form)拿到 302 callback 的 `code` → 換權杖 → 同一個 code 再換一次 → 用更新權杖 refresh(#335)→ 用不存在的更新權杖 refresh → 撤銷剛建立的工作階段(測試帳號不留下多餘的登入裝置)。存檔前存取權杖(JWT)**只換掉簽章**(header 與 payload 保留,測試要從 payload 解出使用者;沒有簽章的權杖不能用),更新權杖換成 `fake-fixture-refresh-token`(輪替後的換成 `fake-fixture-rotated-refresh-token`);回應含有密碼或真的更新權杖時不存檔。

DPoP(#337,2026-11-15 重錄):腳本每次用 openssl 產生暫時的 P-256 金鑰(放暫存目錄,結束時刪掉),換碼與 refresh 都帶 proof,所以 `oauth-token-authorization-code.json`、`oauth-token-refresh.json` 是 `token_type: "DPoP"`。`invalid_dpop_proof` 回應另帶 `Date`,不存進 `.headers`(每次不同),測試用 `HTTPStub.setHeaders(_:forFirstReplyOf:)` 指定。

**注意**:`oauth-token-*.json` 的存取權杖保留測試帳號真實的 JWT payload(`sub`、`sid`、`cnf.jkt`,以及 `email`、`name`),只有簽章是假的;錄完腳本已撤銷那些工作階段,`cnf.jkt` 對應的暫時金鑰也已刪掉,這些值不能再拿來呼叫 API。

| fixture | 請求 | HTTP | 用來驗證 |
|---|---|---|---|
| `oauth-token-authorization-code.json` | `POST /oauth/token`,`grant_type=authorization_code`(PKCE) | 200 | `{access_token, token_type, expires_in: 900, refresh_token, scope}`;使用者取自存取權杖的 payload(`sub`、`email`、`name`) |
| `oauth-token-invalid-grant.json` | 同一個 code 再換一次 | 400 | `{error: "invalid_grant", error_description: "授權碼無效或已被使用"}`,照顯示 `error_description` |
| `oauth-token-refresh.json` | `POST /oauth/token`,`grant_type=refresh_token`、`client_id=ios`(#335) | 200 | 同換碼的格式;`refresh_token` 是輪替後的新權杖,要改存它 |
| `oauth-token-refresh-invalid-grant.json` | 用不存在的更新權杖 refresh | 400 | `{error: "invalid_grant", error_description: "Refresh Token 無效或已過期"}`:清掉登入狀態回登入頁 |
| `oauth-revoke.json` | `POST /oauth/revoke`,`token=<更新權杖>` | 200 | `{success: true}`(RFC 7009:不論權杖是否有效都回 200) |
| `oauth-token-invalid-dpop-proof.json` | 換碼帶 htu 錯誤的 DPoP proof(#337) | 400 | `{error: "invalid_dpop_proof", error_description}`:依 `Date` 校正時鐘、重簽送一次(proof 驗證失敗不會消費授權碼) |
| `accounts-invalid-dpop-proof.json` | `GET /accounts`,DPoP 權杖配 htu 錯誤的 proof(#337) | 401 | `WWW-Authenticate: DPoP error="invalid_dpop_proof"`(`.headers`):重簽重送一次,仍失敗照顯示、不登出 |

### 帳號安全(#338,2026-11-15,後端 `c899f01`)

`/auth/sessions` 與 `/auth/password` 要 OAuth 的存取權杖(舊版權杖沒有工作階段,`current` 全是 false):用 `scripts/record-oauth-fixtures.sh account-security` 錄。腳本登入兩次(iPhone 與 iPad 的 User-Agent),錄完刪掉 iPad 那個、撤銷 iPhone 那個,測試帳號不留下多餘的登入裝置。**沒有改到密碼**:「目前密碼錯誤」用錯的目前密碼,「新密碼太短」在驗證目前密碼之前就擋下;第二次登入成功會清掉那次累計的失敗次數。

| fixture | 請求 | HTTP | 用來驗證 |
|---|---|---|---|
| `auth-sessions.json` | `GET /auth/sessions` | 200 | snake_case,`created_at`、`last_used_at` 是 Unix 秒;`current` 標示這台;裝置名稱「iPhone · My Money App」「iPad · My Money App」 |
| `auth-session-delete.json` | `DELETE /auth/sessions/:id`,刪 iPad 那個 | 200 | `{success, data: {id}}` |
| `auth-session-delete-not-found.json` | 同一個 id 再刪一次 | 404 | 「找不到此裝置工作階段」原樣傳遞 |
| `auth-password-wrong-current.json` | `POST /auth/password`,目前密碼錯誤 | 401 | **沒有** `WWW-Authenticate`(腳本有檢查):照顯示「目前密碼錯誤」、不登出 |
| `auth-password-too-short.json` | `POST /auth/password`,新密碼 5 個字元 | 400 | 「新密碼至少 6 個字元」原樣傳遞 |
| `auth-sessions-revoke-others.json` | **手寫**:`DELETE /auth/sessions?scope=others`,依上游 `c899f01` `handlers/auth.ts` 的回應 `{success, data: {revoked_count}}`。不錄:會撤銷測試帳號其他所有工作階段(別的開發環境可能正在用) | 200 | 成功 |
| `auth-password-changed.json` | **手寫**:`POST /auth/password` 成功,依同一支原始碼的 `{success, data: {message: "密碼已更新，其他裝置已登出"}}`。不錄:會改到測試帳號的密碼並撤銷其他工作階段 | 200 | 顯示後端的成功訊息 |

### Passkey(#339,2026-11-15,後端 `c899f01`)

用 `scripts/record-oauth-fixtures.sh passkey` 錄:登入一次、錄 options、空清單與錯誤回應,錄完撤銷工作階段。測試帳號**沒有 passkey**(要真機的 Face ID 才建得出來,而且上游 AASA 還沒有 Team ID,onion523/my-money#211),所以成功的建立、非空清單、改名與刪除依上游 `c899f01` 的 `handlers/passkey.ts` 手寫。passkey 登入已移除(#353 改由登入網頁刷臉),不再錄登入 options 與 `/oauth/passkey/authorize`。註冊 options 會在後端存一筆 5 分鐘到期的 challenge;註冊 options 第一次呼叫時替測試帳號產生 `webauthn_user_id`,不影響其他資料。

| fixture | 請求 | HTTP | 用來驗證 |
|---|---|---|---|
| `passkey-register-options.json` | `POST /auth/passkey/register/options` | 200 | `rp.id`、base64url 的 `challenge` 與 `user.id`、`user.name` 是 email |
| `passkeys-empty.json` | `GET /auth/passkeys` | 200 | 空清單 |
| `passkey-rename-not-found.json` | `PATCH /auth/passkeys/fixture-nonexistent-passkey` | 404 | 「找不到指定的 Passkey」原樣傳遞 |
| `passkeys-list.json` | **手寫**:`GET /auth/passkeys`,兩筆(`last_used_at` 一筆 `null`) | 200 | snake_case,Unix 秒 |
| `passkey-register-verify.json` | **手寫**:`POST /auth/passkey/register/verify` 成功,`{success, data: {id, name, created_at, last_used_at: null}}` | 201 | 成功 |
| `passkey-rename.json` | **手寫**:`PATCH /auth/passkeys/:id` 成功,`{success, data: {id, name}}` | 200 | 成功 |
| `passkey-delete.json` | **手寫**:`DELETE /auth/passkeys/:id` 成功,`{success, data: {deleted: true}}` | 200 | 成功 |

### 對齊上游 `8dd0755`(#362)

2026-11-17 對 `8dd0755`(上游 ADR 0043:上期延入只含 `defer_to_next_statement = 1`,沒勾的歷史未出帳款在確認出帳或校準時轉為已出帳)的後端錄的。只打 GET,不出帳、不校準(那兩個是 POST,會改動測試帳號)。測試帳號兩張卡本期都沒有明細,所以只能比對頂層欄位:跟既有的 `accounts-rollover-preview.json` 完全相同;明細欄位上游的 SELECT 沒變。

| fixture | 請求 | HTTP | 用來驗證 |
|---|---|---|---|
| `accounts-rollover-preview-empty.json`(重錄) | `GET /accounts/:id/rollover-preview`,「iOS 測試小額卡」 | 200 | `transactions: []`;區間 10/2～11/1 |

### 對齊上游 `63d438c`(2026-12-04,#370)

| fixture | 請求 | HTTP | 用來驗證 |
|---|---|---|---|
| `recurring-create-weekly.json` | `POST /recurring`,週期支出「iOS 測試每週早餐」700,每週五(`cycle: weekly`、`day_of_cycle: 5`),錄完刪除 | 201 | 回傳 `cycle: weekly`、`month_of_cycle: 1` |
| `recurring-list-weekly.json` | `GET /recurring?scope=all`,上面那項加上暫時建立的信用卡「iOS 測試週期卡」(結帳日 8、繳款日 18)與綁它的每週二 90「iOS 測試每週串流」 | 200 | 每週項目的 `day_of_cycle` 是星期幾 |
| `recurring-amortize-weekly.json` | `GET /recurring/amortize?scope=all`,同上 | 200 | 每週項目的 `monthly_share` 是 × 4(2800、360);上游 ADR 0047、0048 的準備金欄位(`remaining_monthly_expense`、`catchup_monthly_add`、`reserve_shortfall`…) |
| `forecast-weekly-credit-card.json` | `GET /forecast?scope=all`,同上(錄完把兩個週期項目與信用卡都刪掉) | 200 | 每週五各一筆;綁卡的每週刷卡平移到繳款日，每次刷卡一筆，`event_key` 帶原刷卡日、名稱帶「MM/DD 刷」 |
| `accounts-balance-reserve-all.json` | `GET /accounts/balance?scope=all` | 200 | 上游 ADR 0046～0048 的新欄位:`mainBankTotal`、`reserveBankTotal`、`remainingMonthlyFixed`(24,000 = 每月平均 14,000 + 追補 10,000)、`monthlyBudget`、`monthSpent`、`remainingBudget`;`disposable` 43,470 = 73,570 − 0 − 24,000 − 5,000 − 1,100 |
| `accounts-balance-reserve-household.json`、`accounts-balance-reserve-personal.json` | 同上,`scope=household`、`personal` | 200 | 同一組欄位隨視角 |
| `transactions-summary-monthly-exclude-system.json` | `GET /transactions/summary/monthly?year=2026&scope=all&exclude_system=1`(上游 `5414244`) | 200 | 排除 4 項系統移轉分類：同一年全量是 9 月支出 1,470／收入 1,220、10 月支出 1,600／收入 1,100,排除後只剩 9 月支出 250 |
| `budgets-list-scope-all.json`、`budgets-list-scope-household.json`、`budgets-list-scope-personal.json` | `GET /budgets?month=2026-12&scope=…`(上游 ADR 0046:原本 2026-09 的單月預算升級成常駐預設，`id` 帶 `_def`) | 200 | 頂層 `summary`;兩層的 `personal_amount`／`shared_amount`、`is_persistent`;家庭視角沒有預算時 `data` 是空的、`summary` 全是 0 |
| `budgets-list-spent.json` | `GET /budgets?month=2026-09&scope=all` | 200 | 單月預算(`is_persistent: false`)的已花不含系統分類:餐飲已花 250 超支，`summary` 的 `total_spent` 250、`remaining_budget` 850 |
| `budgets-put-default-personal.json`、`budgets-put-default-shared.json` | `PUT /budgets`,寵物毛孩 2000(私帳)、500(公帳),`month: default` | 200 | 常駐預算的兩層 |
| `budgets-put-total.json` | `PUT /budgets`,`__TOTAL__` 30000,`month: default`、私帳 | 200 | 每月總預算 |
| `budgets-list-layers.json` | `GET /budgets?month=2026-12&scope=all`,上面三筆設定之後 | 200 | 寵物毛孩 2500 = 私帳 2000 + 公帳 500;`manual_total_budget` 30000 大於分類合計 3600,有效總預算是 30000 |
| `budgets-delete.json`、`budgets-delete-total.json` | `DELETE /budgets?category=寵物毛孩&is_shared=1`、`DELETE /budgets?category=__TOTAL__&is_shared=0`(錄完把寵物毛孩私帳也清掉，測試帳號還原成只有餐飲 100、購物 1000) | 200 | `{deleted, category, is_shared}` |
| `budgets-delete-missing-category.json` | `DELETE /budgets?is_shared=0`(沒有分類) | 400 | 「請指定要清除的預算分類」原樣傳遞 |
| `forecast-include-budget.json` | `GET /forecast?scope=all&include_budget=1`(測試帳號有常駐預算餐飲 100、購物 1000) | 200 | 當月月底「每月預算剩餘預留（2026-12）」1,100,之後每月月底「每月預算預留（YYYY-MM）」;`event_key` 是 `budget:all:YYYY-MM`、可以勾已繳 |
| `forecast-purchase-check-include-budget.json` | `POST /forecast/purchase-check {amount: 3000, scope: all, include_budget: true}` | 200 | 帶 `include_budget` 時回應格式不變 |
| `accounts-create-reserve.json` | `POST /accounts`,活存帳戶「iOS 測試預留金」5,000,`is_reserve: 1`、`parent_account_id` 是 iOS 測試存款 | 201 | 回傳 `is_reserve`、`parent_account_id` |
| `accounts-list-reserve.json`、`accounts-balance-with-reserve.json` | `GET /accounts?scope=all`、`GET /accounts/balance?scope=all`,同上 | 200 | 子帳戶的兩個欄位;`bankTotal` 106,200 = `mainBankTotal` 101,200 + `reserveBankTotal` 5,000 |
| `accounts-update-reserve-off.json` | `PUT /accounts/:id`,`is_reserve: 0`、`parent_account_id: null`(錄完刪除這個帳戶) | 200 | 取消預留與主帳戶 |
| `recurring-settle.json`、`recurring-settle-missing.json` | `POST /recurring/:id/settle {settled: true, month: 2026-12}`(房租);不存在的 id | 200、404 | 標記本期已繳;找不到時的訊息 |
| `recurring-unsettle.json` | `POST /recurring/:id/settle {settled: false, month: 2026-12}` | 500 | **上游 bug 的證據**:取消已繳一律回 500(疑似 D1 LIKE 樣式長度上限),iOS 改用 `/forecast/settle` 取消(還原時也是這樣清掉的) |
| `recurring-amortize-settled.json`、`forecast-recurring-settled.json` | `GET /recurring/amortize?scope=all`、`GET /forecast?scope=all`,房租標記本期已繳之後 | 200 | 每一項的 `is_settled_current_cycle`、`settled_source: manual`、`settled_amount_this_cycle`;預測當月那一筆也是已繳 |
| `recurring-amortize-shortfall.json` | `GET /recurring/amortize?scope=all`,沒有預留金帳戶 | 200 | 預留不足:年繳保費缺口 20,000、往後平攤 2 個月每月 +10,000,本月待預留 24,000 |
| `recurring-amortize-reserve-enough.json` | 同上，暫時建立 30,000 的預留金子帳戶(錄完刪除) | 200 | 預留足夠：沒有追補，`actual_reserve_balance` 30,000、`allocated_reserve_balance` 20,000 |
| `bot-bindings-delete-data-message.json` | `DELETE /bot/bindings/fixture-nonexistent-binding`(不存在的 id,不動到資料;上游 `63d438c`) | 200 | 訊息型成功回應改成 `{success, data:{message}, message}`,頂層 `message` 仍在;舊的 `bot-bindings-delete.json` 留著當舊格式 |

### 對齊上游 `c94fa2f`、`38216c8`(2026-12-19,#397)

| fixture | 請求 | HTTP | 用來驗證 |
|---|---|---|---|
| `recurring-unsettle.json`(重錄) | `POST /recurring/:id/settle {settled: false, month: 2026-12}`(房租) | 200 | 上游 `c94fa2f` 修復 D1 `LIKE` 長度上限(#259)後，取消本期已繳直接回 200 `{id, month, is_settled: false}` |
| `recurring-amortize-split.json` | `GET /recurring/amortize?scope=all` | 200 | 上游 `38216c8` 新增每一項的 `base_remaining_monthly_share`(年繳保費 2,000、總 `remaining_monthly_share` 12,000),與頂層 `base_remaining_monthly_expense` 14,000、`catchup_monthly_add` 10,000 |

### 對齊上游 `a90d2b7`(2026-12-19,#398)

| fixture | 請求 | HTTP | 用來驗證 |
|---|---|---|---|
| `recurring-create-with-category.json` | `POST /recurring`,週期支出「iOS 測試串流」390、`category: "數位訂閱"`,錄完刪除 | 201 | 建立時寫入標準分類 |
| `recurring-list-with-category.json` | `GET /recurring?scope=all`,上面那項存在時 | 200 | 列表每項帶 `category`(新項目「數位訂閱」、舊項目「其他」) |
| `recurring-update-category.json` | `PUT /recurring/:id`,把上面那項的 `category` 改成「居家水電」 | 200 | 編輯時更新標準分類 |
| `recurring-create-invalid-category.json` | `POST /recurring`,支出項目送收入分類「薪資」 | 400 | 「分類不屬於對應收支類型之標準分類」原樣傳遞 |

### 對齊上游 `c77f231`(個人存取權杖與第三方存取,#404)

2026-12-19 對 prod 錄製 `/auth/tokens` CRUD,建立的暫存權杖「iOS 測試權杖」錄完即撤銷並確認清單回到空陣列;`auth-tokens-create.json` 的明文 `token` 已替換為保留相同 `last4` 的假值。

| fixture | 請求 | HTTP | 用來驗證 |
|---|---|---|---|
| `auth-tokens-empty.json` | `GET /auth/tokens` | 200 | 尚未建立權杖時回空陣列 |
| `auth-tokens-create.json` | `POST /auth/tokens {name:"iOS 測試權杖", scopes:["read","transactions:write"], expires_in_days:30}` | 201 | 建立回應含 `token`、`last4`、`scopes`、`expires_at`、`created_at`(明文已脫敏為假值) |
| `auth-tokens-list.json` | `GET /auth/tokens`,建立暫存權杖後 | 200 | snake_case 列表解碼,含 `last_used_at: null`、`expired: false` |
| `auth-tokens-delete.json` | `DELETE /auth/tokens/:id`,撤銷暫存權杖 | 200 | 撤銷成功 |
| `auth-tokens-delete-not-found.json` | 再撤銷同一個 id | 404 | 「找不到此個人存取權杖」原樣傳遞 |
| `auth-tokens-create-invalid-name.json` | `POST /auth/tokens`,名稱為空白 | 400 | 「請填寫權杖名稱（1–64 字元）」原樣傳遞 |
| `auth-tokens-create-invalid-days.json` | `POST /auth/tokens`,效期 91 天 | 400 | 「效期必須介於 1 至 90 天」原樣傳遞 |
| `auth-sessions-third-party.json` | **手寫**(依 `auth-sessions.json` 與上游 `c77f231` `backend/src/handlers/auth.ts` 補上第三方 MCP OAuth 欄位,因錄製腳本無法啟動外部 CIMD client) | 200 | `client_name`、`scope` 拆陣列、`is_third_party` 區分第一方裝置與第三方應用程式 |

### 對齊上游 `b3c0a9e`(常用記帳選項,#400)

2026-12-19 對 prod 錄製 `/quick-presets` CRUD 與排序,建立的兩筆暫存選項(「早餐咖啡」「臨時收入」)錄完皆已刪除並確認清單回到空陣列。

| fixture | 請求 | HTTP | 用來驗證 |
|---|---|---|---|
| `quick-presets-list-empty.json` | `GET /quick-presets` | 200 | 尚未建立常用記帳選項時回空陣列 |
| `quick-presets-create-full.json` | `POST /quick-presets`,家庭公帳支出「早餐咖啡」餐飲 65「7-11 美式」綁定「iOS 測試存款」 | 201 | 建立含金額、備註與綁定帳戶的常用選項,回傳 `account_name` 與 `sort_order` |
| `quick-presets-create-minimal.json` | `POST /quick-presets`,個人私帳收入「臨時收入」兼職,`amount: null`、`account_id: null` | 201 | 建立未設金額與帳戶的常用選項 |
| `quick-presets-create-missing-name.json` | `POST /quick-presets`,名稱為空字串 | 400 | 「請填寫常用選項名稱」原樣傳遞 |
| `quick-presets-list.json` | `GET /quick-presets`,上面兩筆存在時 | 200 | snake_case 列表解碼,含 `is_shared` 0/1、`amount` nullable、`account_id`/`account_name` nullable、`sort_order` |
| `quick-presets-update-clear.json` | `PUT /quick-presets/:id`,把「早餐咖啡」的 `amount` 與 `account_id` 明確設為 `null` | 200 | 清空選填欄位時必須明確送 `null`,後端回傳 `amount: null`、`account_id: null`、`account_name: null` |
| `quick-presets-reorder.json` | `PUT /quick-presets/reorder {ids: [id2, id1]}` | 200 | 批次更新排序回 `{success: true}` |
| `quick-presets-delete.json` | `DELETE /quick-presets/:id`,刪除「早餐咖啡」 | 200 | 刪除成功回 `{success: true}` |
| `quick-presets-delete-not-found.json` | 再刪一次同一個 id | 404 | 「找不到該常用記帳選項」原樣傳遞 |

## 對齊上游 ADR 0051 與結帳週期明細(2026-12-26,上游 `5478678`,#421、規格 #420)

全部錄自 prod,測試帳號。代墊分頁那四份先讓測試帳號建立只有自己的家庭「iOS 測試家庭」、記三筆家庭代墊(各 100、110、120,日期 12/08～12/10)並逐筆報銷,錄完把造出的收支全部刪除、離開家庭,四個帳戶餘額與錄製前一致(存款 94300、信用卡 16380、小額卡 13000、共同基金 6900、皮夾 1750)。

| fixture | 請求 | HTTP | 用來驗證 |
|---|---|---|---|
| `households-advances-history-all.json` | `GET /households/advances`(不帶分頁參數) | 200 | 每位成員多 `settled_total`、`settled_has_more`、`reimbursement_total`、`reimbursement_has_more`;已結清 3 筆、報銷單 6 筆(每筆報銷兩邊的紀錄)全部回來,兩個旗標都是 false |
| `households-advances-history-page1.json` | `GET /households/advances?history_limit=1&history_offset=0` | 200 | 兩個清單各 1 筆,兩個旗標 true |
| `households-advances-history-page2.json` | `…&history_offset=1` | 200 | 第二批,旗標仍是 true |
| `households-advances-history-last.json` | `…&history_offset=2` | 200 | 已結清到底(`settled_has_more` false),報銷單還有(`reimbursement_has_more` true):兩個旗標各自獨立,共用同一組位移 |
| `transactions-cycle-current-plain.json` | `GET /transactions?account_id=<信用卡,結帳日 15 號>&from=2026-12-16&to=2027-01-15`;卡上有 12/10 延至下期 300(上期延入)、12/20 一般 500、12/22 延至下期 200(錄完刪除) | 200 | 只有本期區間內兩筆 |
| `transactions-cycle-current-with-prior-deferred.json` | 同上加 `include_prior_deferred=1` | 200 | 多出 12/10 的上期延入款(未出帳、`defer_to_next_statement: 1`),本期內延至下期的 12/22 仍在 |
| `transactions-summary-range-plain.json` | `GET /transactions/summary/range`,同上條件 | 200 | 支出 700、2 筆 |
| `transactions-summary-range-with-prior-deferred.json` | 同上加 `include_prior_deferred=1` | 200 | 支出 1000、3 筆:區間統計與清單一致 |
| `dashboard-bootstrap-all.json`、`-household.json`、`-personal.json` | `GET /dashboard/bootstrap?scope=…&month=2026-12` | 200 | 聚合回應的鍵:`balance`、`accounts`、`all_accounts`、`transactions`、`monthly_stats`、`budgets`、`budget_summary`、`goals`、`recurring_items`、`quick_presets` |

沒錄到:歷史週期(`cycle_statement_date`)。要有歷史週期必須讓信用卡實際出帳一次,會改動卡的已出帳與未出帳餘額,風險高,規格 #420 決定不錄;iOS 只把參數帶過去,歷史週期的納入規則由後端負責。

