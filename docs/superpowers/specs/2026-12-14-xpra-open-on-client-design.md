# xpra：把連結與檔案開在 client 上

## 動機

在 xpra session 裡跑桌面程式 (例如 Claude Desktop) 時，按下登入會在遠端機器上開 Chrome，而遠端的 Chrome 沒有使用者的登入狀態、2FA 與 passkey，所以登入必須開在 client 的瀏覽器。圖片、影片、聲音、PDF 也有同樣的問題：遠端沒有檢視器就開不起來，而 client 其實可以直接開。

## 目標與非目標

目標：

- 在 xpra session 裡，程式透過 `xdg-open` 開 http/https 連結時，改由 client 的瀏覽器開啟
- 同樣的機制涵蓋圖片、PDF，以及 VLC 支援的音訊與影片，由 client 的預設程式開啟。使用者的 client 裝了 VLC，所以以 VLC 宣告的支援清單為準
- 坐在這台機器前使用本機桌面的人完全不受影響，仍然用本機的 Chrome 與預設程式

非目標：

- 不處理登入完成後的 callback (自訂協定如 `claude://`，或 `localhost:PORT`)。方向是 client 的瀏覽器連回遠端程式，不是遠端程式呼叫 `xdg-open`，這個模式幫不上忙
- 不處理目錄，以及 `vscode://` 這類需要 client 另外安裝程式的協定
- 不處理 `mailto:` 與串流協定 (`rtsp`、`rtp`、`rtmp`、`mms`、`mmsh`、`icy`、`icyx`)：xpra client 預設只接受 http/https 網址，server 端無法得知 client 接受哪些協定，所以不轉送 (細節見「設計」一節)
- 不處理光碟類型 (`x-content/*`、`application/x-cd-image`)、Flash (`application/x-shockwave-flash`)，以及 VLC 為相容舊格式保留的 4 個類型 (`text/google-video-pointer`、`text/x-google-video-pointer`、`misc/ultravox`、`image/vnd.rn-realpix`)，因為都不是拿來播放的現行格式
- 不需要改 client 端設定。client 預設會對每個連結與檔案跳確認視窗，這是想要的行為
- 不提供開關變數，因為這個功能必須搭配 xpra client 才有意義

## 實測得到的限制

這些都在這台機器 (Ubuntu 24.04，xpra 7.0，xdg-utils 1.1.3) 或 Docker 裡實測過，不是推論：

- xpra 附有 wrapper `/usr/libexec/xpra/xdg-open`，`forward-xdg-open` 預設在 seamless session 為 true，把 wrapper 放進 `PATH`
- Claude Desktop 呼叫 `xdg-open` 時，`PATH` 被換成固定清單 `/usr/local/bin:/usr/local/sbin:/usr/bin:/bin:/usr/sbin:/sbin:/snap/bin:/run/current-system/sw/bin:/run/current-system/profile/bin`，所以執行的是真的 `/usr/bin/xdg-open`，不是 xpra 的 wrapper。其他環境變數 (`DISPLAY`、`XPRA_SERVER_SOCKET`、`XDG_CURRENT_DESKTOP=Xpra`) 都有保留
- 真的 `xdg-open` 靠 `x-scheme-handler/<scheme>` 或 MIME type 的預設處理程式決定怎麼開。預設處理程式的優先順序高於 `$BROWSER`
- xdg 規範的 `$XDG_CONFIG_HOME/<桌面名稱>-mimeapps.list` 在 xdg-utils 1.1.3 有效，檔名必須是小寫。xpra 設給 session 子程式的 `XDG_CURRENT_DESKTOP` 是 `Xpra`
- wrapper 在沒有 `DISPLAY` 也沒有 `XPRA_SERVER_SOCKET` 時會 `exit 1`，不會 fallback 到真的 `xdg-open`
- client 預設 `file-transfer`、`open-files`、`open-url` 都是 `auto`，等同 `ask`。實測 URL 與圖片各只跳一次「下載並開啟」對話框

## 做法與取捨

要讓真的 `xdg-open` 把請求交給 xpra 的 wrapper，考慮過這幾種：

- **改 `PATH`**：app 會自己換掉，無法影響，不可行
- **在 `/usr/local/bin` 放 symlink 指向 wrapper**：實測可行，但整台機器生效，而且在沒有 `DISPLAY` 的 shell (例如 ssh) 裡任何程式呼叫 `xdg-open` 都會失敗。使用者明確不要
- **設 `$BROWSER`**：已有預設處理程式 (這台是 Chrome) 時會被忽略，不可行
- **改一般的 `~/.config/mimeapps.list`**：會把本機桌面的預設瀏覽器也換掉。使用者明確不要
- **`~/.config/xpra-mimeapps.list` (採用)**：只有 `XDG_CURRENT_DESKTOP=Xpra` 的 session 會讀到，本機桌面與一般 `mimeapps.list` 完全不動

## 設計

新增 `ansible/roles/xpra/tasks/open-on-client.yml`，由 `tasks/main.yml` 最後用 `include_tasks` 引入。內容是三個 task：

1. 建立 `{{ setup_user_home }}/.local/share/applications` 與 `{{ setup_user_home }}/.config` (若不存在)，擁有者為 `setup_user`
2. 用 `ansible.builtin.template` 部署 `~/.local/share/applications/xpra-forward.desktop`：`Exec=/usr/libexec/xpra/xdg-open %u`、`NoDisplay=true`，**不寫 `MimeType=`**。實作時的測試發現，若 `.desktop` 宣告了 `MimeType=`，在沒有其他預設處理程式時 `xdg-mime query default` 會把它當成候選，連本機桌面 (`XDG_CURRENT_DESKTOP=GNOME` 或未設定) 也被轉送。不宣告的話，只有 `xpra-mimeapps.list` 指定它的 `Xpra` session 會用到 (`xdg-mime` 與 `gio mime` 都已在 Docker 驗證)
3. 用 `ansible.builtin.template` 部署 `~/.config/xpra-mimeapps.list`：`[Default Applications]` 下每個項目都指向 `xpra-forward.desktop`

另有三個 task 在最前面：安裝 `xdg-utils`，確認 wrapper 存在 (不存在就失敗，`--check` 除外)，以及逐層建立目錄讓中間目錄屬於 `setup_user`。

這兩個檔案是這個 role 專屬的整檔，需要把清單展開成多行，所以用 `template`，不需要 `blockinfile`。兩個檔案都由同一份清單產生，所以清單是一個變數 `xpra_open_on_client_types`，不是為了開關，而是避免兩處各寫一份而不同步。

清單有 140 項，放進現有的 `defaults/main.yml` 會太冗長。`defaults/main.yml` 本身無法引用其他檔案，但 Ansible 允許 `defaults/` 改成 `defaults/main/` 目錄，裡面所有 `.yml` 都會被載入 (已在 ansible-core 2.20.3 實測)。因為 `main.yml` 與 `main/` 目錄不能並存，做法是：

- 把現有的 `defaults/main.yml` 原封不動移到 `defaults/main/main.yml`
- 新增 `defaults/main/open_on_client.yml`，放 `xpra_open_on_client_types` 與來源說明的註解，以及 wrapper 路徑變數 `xpra_open_on_client_wrapper` (實作時決定的，因為 `.desktop` 與存在性檢查都要用同一個路徑)

預設清單共 140 項 (使用者決定採靜態清單，不從 `/usr/share/mime/types` 產生，因為靜態清單的結果固定，看 diff 就知道送了什麼)：

- `x-scheme-handler/http`、`x-scheme-handler/https`
- `image/png`、`image/jpeg`、`image/gif`、`image/webp`
- `application/pdf`
- Ubuntu 24.04 `vlc` 套件 (3.0.20-3build6) 的 `vlc.desktop` 宣告的 `MimeType`，共 151 項，扣掉上面「非目標」列的 18 項 (11 項非播放格式加 7 項串流協定) 後剩 133 項：70 個 `audio/*`、43 個 `video/*`、20 個 `application/*` (容器與播放清單，例如 `application/ogg`、`application/x-matroska`、`application/vnd.apple.mpegurl`)

清單的來源與扣除規則要寫在 `defaults/main/open_on_client.yml` 的註解裡，之後 VLC 新增格式時才知道怎麼更新。

`mailto:` 已驗證不可行，不實作：wrapper 只接受含 `://` 的網址，會對 `mailto:` 印出 `unrecognized argument form` 並 `exit 1`。即使繞過 wrapper 直接用 `xpra control ... open-url mailto:...`，server 回報 `url sent to 1 clients`，但 client 的 `_process_open_url` 只接受前綴在 `XPRA_URL_PREFIXES` 裡的網址，預設只有 `http://,https://`，其餘直接丟掉 (`xpra/net/file_transfer.py`)。這是 client 端的環境變數，不是 server 能決定的。

串流協定同樣受這個限制：實測 `rtsp://` 與 `mms://` 經 `xdg-open` 轉送時 server 端成功，client 卻沒有開啟。`xpra info` 列出的 2143 個 client 欄位裡沒有任何一個是接受的協定前綴，client 丟掉網址時也不回覆 server，所以 server 無法事先偵測，也無法事後改用本機開啟 (這台機器本來就沒有這些協定的本機處理程式)。因此決定不轉送這 7 個協定。之後若在 client 設定了 `XPRA_URL_PREFIXES`，再把它們加回清單即可。

使用代價：檔案整個傳完才會開，沒有串流，超過 `file-size-limit` (預設 1G) 會被拒絕。client 收到後用它自己的預設程式開，是否是 VLC 取決於 client 的設定，role 無法決定。

role 自己安裝 `xdg-utils` (放在 task 檔最前面)。真的 `xdg-open` 與它用來查預設處理程式的 `xdg-mime` 都是它提供的，而 xpra role 的其他部分和 meta 依賴都不會帶進它，依 CLAUDE.md 的慣例不能假設它「通常已經裝了」。原本以為 `claude-desktop` 已依賴它所以不用裝，但 `xpra` 並不依賴 `claude_desktop`，單獨使用 xpra role 的主機就會缺少它 (這是程式碼審查指出的)。

README 照常更新：

- 角色表 `xpra` 那一列補上這個功能的說明 (xpra session 裡的連結與檔案開在 client)
- 「新增 role」段落 (目前寫「Optionally add `defaults/main.yml`」) 補一句 `defaults/` 也可以是 `defaults/main/` 目錄

## 驗證

已完成：

- Docker：URL 轉送、桌面名稱分流 (Xpra 轉送、GNOME 與未設定走本機)、一般 `mimeapps.list` 不被修改
- 這台機器：Claude Desktop 按 SSO 後走完整條路，遠端沒有啟動 Chrome，client 跳出對話框；PNG 經由真的 `xdg-open` 轉送，client 同樣只跳一次對話框

實作後要做：

- `uv run ansible-lint`，並確認 lint 能接受 `defaults/main/` 目錄形式 (載入本身已實測，但 lint 是在 scratchpad 外的測試沒跑成，要在 repo 裡正式跑)
- 依 CLAUDE.md 在 Docker 跑兩次，第二次要是 `changed=0`
- 清單裡除了 http/https 與 `image/png` 之外的類型沒有逐一實測，機制相同，所以只在 Docker 抽樣驗證各類型各一個 (音訊、影片、PDF)
- 抽樣驗證已完成：http/https、png、mp3、mp4、pdf 經真的 `xdg-open` 都到達 client；`rtsp://`、`mms://`、`mailto:` 被 client 的 `XPRA_URL_PREFIXES` 擋下，所以不在清單內

## 留給實作的細節

- `.desktop` 的 `Name` 與 `Comment` 文字
- 移動 `defaults/main.yml` 時，裡面未 commit 的 `im-emoji-picker` 註解區塊保持原樣，只是跟著檔案搬位置。`git` 會把它顯示成刪除加新增，實作時用純 `mv`，不動 index，更名在 commit 時由內容相似度辨識
- CLAUDE.md 有幾處寫「看 role 的 `defaults/main.yml`」，`xpra` 變成目錄形式後，實作時評估是否要補一句說明
- 不同發行版 (Debian 12/13) 的 `xdg-utils` 版本是否同樣支援小寫的桌面專屬檔，實作時查，不在這次範圍內驗證
