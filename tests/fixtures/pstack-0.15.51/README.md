# pstack 0.15.51 的 `log.sh`

進度檔由 pstack 的 `log.sh` 寫，smart compact 只讀。測試用的進度檔都由這裡的 `log.sh` 當場產生，而不是手寫，所以格式跟 agent 寫出來的相同。

- **來源**：[cursor/plugins](https://github.com/cursor/plugins) 的 commit `3f7f415`，`pstack/skills/show-me-your-work/scripts/log.sh`，版本 0.15.51，內容沒有改過
- **授權**：MIT，全文在 `LICENSE`
- **產生方式**：`bash log.sh <進度檔> <編號> <做了什麼> <為什麼> <證據> <結果>` 一次加一列，檔案不存在時先寫標頭。`tests/lib/progress.sh` 的 `prog` 用它產生整份進度檔
- **更新**：pstack 改版時，用新版的 `log.sh` 與 `LICENSE` 開一個新的資料夾，改 `tests/lib/progress.sh` 的路徑 (`tests/run` 的測試與 e2e 情境都用它)，再跑 `bash tests/run` 與 `bash tests/roles/claude_code/smart-compact-e2e.sh`
