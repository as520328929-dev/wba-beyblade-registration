# WBA 會員系統正式開發規格

## 狀態
- 開發分支：`feature/wba-member-system-foundation`
- 正式網站：不變更
- 正式 Supabase schema：尚未變更
- 本文件是實作基準與風險清單，不代表會員功能已部署。

## 已確認的產品規則
1. 會員使用 Email + 密碼註冊與登入。
2. 公開賽事報名維持免登入；會員登入是選擇性功能。
3. 會員暱稱全站唯一；比對前去除前後空白，採不區分大小寫的唯一性檢查。
4. 會員可自行更改暱稱，但新暱稱仍須符合全站唯一限制。
5. 舊報名紀錄不得僅憑暱稱自動認領；認領需經安全驗證與管理員審核。
6. 賽季每 30 天一季；賽季結束後封存該季積分與 TOP 24，再開啟下一季。
7. 積分依比賽名次給分；分數表與平手規則需由管理員可設定或另行確認。
8. 沿用既有管理員帳號與 `public.admins` 權限；會員不得因此取得主辦方權限。
9. 保留既有報名、取消報名、場次統計、Google Sheets 同步與現有賽事共同規範。

## 目前系統檢查結果
- 前端是單頁 `index.html`，直接使用 Supabase JS v2 與 publishable key。
- 現有報名透過 `submit_wba_signup` RPC 寫入 `public.signups`。
- 既有報名以 `player_name` 儲存，該 RPC 目前只阻擋「同一場賽事」重複暱稱，不是全站會員暱稱限制。
- `signups.nickname` 欄位目前未被現有報名流程使用。
- 檢查時 `signups` 共 19 筆，19 筆皆有 phone，0 筆有 nickname；因此舊報名認領不能靠 nickname 欄位直接進行。
- 現有管理員以 `admins.user_id` 對應 `auth.users.id`。
- 不可把會員註冊者加入 `admins`。

## 建議資料模型
### `player_profiles`
- `user_id uuid primary key references auth.users(id) on delete cascade`
- `nickname text not null`
- `nickname_normalized text not null unique`（由資料庫函式正規化；去除前後空白、統一大小寫）
- `created_at timestamptz not null default now()`
- `updated_at timestamptz not null default now()`

### `signups` 擴充
- 新增 nullable `member_id uuid references auth.users(id)`
- 新會員登入報名時，經安全的資料庫函式綁定 `auth.uid()`。
- 匿名報名時 `member_id` 保持 NULL；既有報名資料不自動綁定。

### `signup_claim_requests`
- 會員只能為自己建立認領申請。
- 記錄會員、報名紀錄、申請狀態、審核管理員及時間。
- 管理員核對資料後批准；同一筆 signup 不得被多個會員認領。
- 不向一般會員公開其他玩家的電話或私人資料。

### `seasons`
- `id uuid primary key`
- `name text not null`
- `starts_at timestamptz not null`
- `ends_at timestamptz not null`（starts_at + 30 days）
- `status text check (status in ('scheduled','active','pending_settlement','archived'))`
- `settled_at timestamptz null`
- 同一時間最多一個 active season；結算由管理員確認後封存。

### `competition_results`
- 每場賽事、會員、名次及核定積分。
- 管理員可新增或修正；會員唯讀自己的結果。
- 應避免同一會員同一場賽事重複核定。

### `member_points`
- 保存積分流水與來源賽事、賽季。
- 積分不可由前端自行提交或修改。
- 歷屆賽季資料不可因新賽季開始而清空。

## 安全與權限
- 所有新增 public schema 資料表必須啟用 RLS，並明確設定 GRANT。
- 會員資料只允許本人讀取及更新；唯一暱稱檢查必須由資料庫唯一限制保障，不能只依賴前端查詢。
- 會員權限不使用可由使用者自行修改的 user_metadata 作授權判斷。
- 不在瀏覽器放置 service_role 或 secret key。
- 任何 SECURITY DEFINER RPC 必須固定 search_path、限制 EXECUTE 對象、驗證 auth.uid()，並審查函式可被匿名呼叫的風險。
- 現有公開報名 RPC 必須保留匿名呼叫；安全檢查不能粗暴撤銷既有公開報名所需權限。
- Supabase Email confirmation 預設可能啟用；需檢查 Auth redirect URL 與寄信設定，再啟用會員註冊。

## 實作順序
1. 盤點現有 RLS policies、RPC 函式、Storage 與 Google Sheets Edge Function。
2. 建立會員 schema 與 RLS；先在開發分支／測試環境驗證，不直接套用正式資料庫。
3. 實作 Email 註冊、驗證信、登入、登出、忘記密碼及會員暱稱建立／更改。
4. 實作會員中心與個人參賽紀錄；匿名報名流程保持原樣。
5. 實作舊紀錄認領申請及管理員審核。
6. 實作 30 天賽季、名次積分、結算封存與 TOP 24。
7. 回歸測試公開報名、取消報名、場次統計、Google Sheets 同步、管理員登入及手機版。
8. 通過測試後才安排正式部署。

## 上線前必測
- 未登入玩家可報名、查詢、取消；原有行為不退化。
- 同一會員不可建立重複（忽略大小寫與前後空白）的會員暱稱。
- 兩名使用者同時搶同一暱稱時，資料庫唯一限制只能讓一人成功。
- 一般會員無法讀取或修改他人會員資料、電話、報名資料或成績。
- 會員不能呼叫管理員操作或寫入 admins。
- 會員認領必須經管理員核准，且不能重複認領。
- 30 天賽季跨期、結算、封存及下一季開啟均正確。
- Google Sheets 的新增、取消同步及原有事件操作不受影響。

## 待管理端設定／確認
- 正式會員網站網址需加入 Supabase Auth Redirect URLs。
- 確認 Email 寄送服務及驗證信範本。
- 定義各名次的積分表、平手處理、退賽／取消成績規則。
- 設定第一季起始時間；每季長度固定 30 天。
