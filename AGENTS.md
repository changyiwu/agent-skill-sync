# agent-skill-sync

> 跨 Agent 的專案藍圖（AGENTS.md 開放標準），每個 session 都會讀。Claude Code 由 `CLAUDE.md` 的 `@AGENTS.md` 載入本檔。

## 專案簡介

全域技能 `skill-sync` 的正本（`skills/skill-sync/` 的 `SKILL.md` 與 `verify-copies.ps1`）。口令「同步技能」：把專案 `skills/` 底下的技能覆蓋到四家 Agent（Claude Code／Codex／OpenCode／Antigravity）的全域技能目錄，並逐檔 hash 驗證；「驗證技能副本」只驗不複製。它要擋的四個坑與四條鐵則寫在 `README.md`。

## 待辦

- [ ] macOS 實測：技能與 `verify-copies.ps1` 只在 Windows 跑過（與 `agent-project-flow` 的待辦是同一件事）
- [ ] 首裝新流程實跑：`SKILL.md` 精簡後，首裝改成「把那一項加進 `$plan` 再跑步驟 5」，只在暫存目錄測過，還沒在真的首裝用過

## 專案專屬規則

**改技能**

- 本資料夾是技能正本。改動只改這裡，改完在本專案說「同步技能」。四家的安裝副本只能由那個流程用 `Copy-Item` 從磁碟複製，絕不可用 Write／Edit 重建
- `SKILL.md` 不可存成含 BOM 的 UTF-8，否則 frontmatter 解析失敗、技能觸發不了
- 技能是在別的專案裡執行的，那時讀不到本檔。執行時要用的知識（CRLF 三條規則、三個 PowerShell 實作坑）正本在 `SKILL.md`，改腳本才用得到的在 `verify-copies.ps1` 檔頭的 `.NOTES`，不要搬回本檔，也不要兩邊各存一份
- 逐檔驗證的正本是 `verify-copies.ps1`，不要在 `SKILL.md` 或別的專案另寫一份比對，要驗就呼叫它。`-Source`／`-Siblings`／`-Brief` 與結束代碼是 `project-startup`、`project-shutdown` 在用的介面，要改就連那兩個技能一起改
- `verify-copies.ps1` 的 `$skip`、`$dests` 與 `SKILL.md` 步驟 1、3 是同一份規則，改一邊要一起改另一邊。它只讀不寫、不問 git，所以「不一致」不能直接讀成「副本落後」
- 步驟 1 只收 `<專案根目錄>/skills/<資料夾>/SKILL.md`，不要改回遞迴掃描。技能放置規則的正本在 `agent-project-flow` 的 `AGENTS.md`（檢查器 `tools/check-skills.py`）；同名來源是放置違規，修來源，不修技能
- `git update-index --really-refresh` 已評估後撤回，不要加進技能

**刻意的取捨（不是 bug，不要去修；完整版在 Obsidian 筆記〈已知限制〉）**

- 四家都沒裝過的技能只列出來問，不自動首裝，「別台有裝」也只是提示
- 驗證不做換行正規化，那會讓它對「副本被安裝器改寫」失明。換行差異靠來源端的 `.gitattributes` 根治，技能只負責警告並分開列
- 跨電腦安裝清單只記有沒有裝，不記版本。名單一致不等於內容一致，要在那台實際跑一次逐檔 hash 才知道
- 安裝時會改寫內容的技能（替換占位符、注入金鑰，例如 `slides-html` 的 `references/firebase-config.md`）偵測不到，只能改來源端
- 來源同時改了 `name:` 又大改內容時，「安裝名對不上」的三個訊號全部失效，舊名副本會靜靜留著
- 只保證副本等於源檔，不保證源檔內容是對的

**診斷與操作**

- 工作區是 CRLF 時先分成因：用 `git cat-file blob HEAD:<路徑>` 與工作區逐檔比 CRLF 數。兩邊相同是 committed CRLF（每台 clone 都一樣，不用管）；只有工作區有，是 checkout 轉出來的（危險）。`git status` 顯示乾淨證明不了工作區是 LF，本 repo 自己就是兩邊都 CRLF 卻一直乾淨的例子
- 同一檔案前後讀到不同內容，先查 commit 時間再下結論。「來源被人改了」比「雲端硬碟餵舊內容」常見得多
- 沙箱會攔下含 `Remove-Item` 的整段 PowerShell（訊息 `system path '/' is blocked`），清暫存檔改用 Bash 的 `rm`
- 寫 `.ps1` 一律用 Write 工具，不要用 Bash heredoc：帶引號的 `<<'EOF'` 仍會把 `\\` 吃成 `\`，`$skip` 的 `[\\/]` 從此永遠不匹配，而且不報錯
- 不要用沒加 `-r` 的 Bash `read` 把 Windows 路徑餵給 pwsh，反斜線會被吃掉。路徑清單寫在 `.ps1` 裡用 `Join-Path` 組，並把「來源檔數 = 0」當成失敗
- 讀 `handoff.md` 先看是哪台電腦寫的：技能副本每台各一份，它描述的永遠是單機狀態
- 進 git 的檔案不寫真實電腦名，用 `<電腦A>` 這類代號；對照表在 Obsidian 筆記開頭

## 工作約定

- 同步：GitHub `changyiwu/agent-skill-sync`（公開）；Obsidian 筆記 `agent-skill-sync/專案工作流程.md`。
- 開工先讀 `handoff.md`，收工整份重寫。它不進 git，只放下一個 session 要用的事。
- 本檔只放長期有效的規則。歷史、決策理由、踩坑經過寫 Obsidian 筆記，或看 `git log`。
- 回應與文件用繁體中文。產出放 `output/`，不進 git。
