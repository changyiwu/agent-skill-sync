#!/usr/bin/env pwsh
#requires -Version 7
<#
.SYNOPSIS
  只驗不複製：比對專案 skills/ 底下的全域技能正本，與這台電腦四家 Agent 的安裝副本。

.DESCRIPTION
  skill-sync 步驟 6 的逐檔 hash 驗證就是這支腳本；單獨跑它＝「只驗不複製」模式。
  只讀不寫：不複製、不刪除、不動 git、不更新安裝清單。

  比對規則（排除清單、安裝名取自 frontmatter name、只看已存在的副本）的正本在這裡，
  SKILL.md 的步驟 1、3、5 沿用同一套——改這裡的 $skip 或 $dests，那邊要一起改。

  結束代碼：0＝全部一致（僅換行／BOM 差異也算 0，但會單獨列出）；1＝有不一致。

.PARAMETER Source
  專案根目錄（底下要有 skills/），可給多個。省略＝目前工作目錄。

.PARAMETER Siblings
  連同每個 Source 的同層資料夾一起驗（只收底下有 skills/ 的）。
  全域技能通常來自好幾個專案；換電腦後要知道「哪些副本沒跟上」，得全部看過。

.PARAMETER Brief
  精簡輸出：一致的副本不逐行印，只印不一致的項目與總結。給開工這類每次都跑的場合用。

.EXAMPLE
  pwsh -NoProfile -File verify-copies.ps1 -Source .

.EXAMPLE
  pwsh -NoProfile -File verify-copies.ps1 -Source . -Siblings -Brief

.NOTES
  改這支腳本之前先看懂：
  - 兩邊的 Get-ChildItem 都要 -Force，否則隱藏檔複製了卻不在比對範圍內。
  - 兩邊都要套 $skip，而且跟 SKILL.md 步驟 5 同一套。複製時排除、比對時不排除的話，
    __pycache__ 這類衍生物每次都會被誤報成「副本多出」，誤報會訓練人忽略警告。
  - hash 只會說「不同」，不會說「哪裡不同」，所以報出差異的檔案要再做一次正規化比對，
    才分得出真內容差異與僅換行／BOM 差異。
  - 「副本缺檔」要先擋掉再做正規化比對。缺檔的 hash 是 $null，直接去讀會丟一整螢幕例外。
  - 去 BOM 用位移（GetString 的三參數多載），不要切陣列。if 表達式會把空陣列展開成 $null，
    「只有 BOM 的空檔」會讓 GetString 丟 Value cannot be null。
  - 內容一律直接讀 bytes，不要經過 PowerShell 的文字層。管線與 Out-String 會用 CRLF 重接，
    轉向到檔案（Out-File）會重新編碼並改寫換行。要跟 git blob 比就整段換到 Bash
    （git cat-file blob HEAD:<路徑> | md5sum；macOS 用 md5 或 shasum -a 256）。
#>
param(
  [string[]]$Source = @((Get-Location).Path),
  [switch]$Siblings,
  [switch]$Brief
)

[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)   # 從 Bash 呼叫時中文才不會變亂碼
$ErrorActionPreference = 'Stop'

$sep  = [IO.Path]::DirectorySeparatorChar
$skip = '[\\/](\.git|node_modules|\.venv|venv|site-packages|generated|dist|build|__pycache__)[\\/]'

$dests = [ordered]@{
  'Claude Code' = Join-Path $HOME '.claude' 'skills'
  'Codex'       = Join-Path $HOME '.agents' 'skills'
  'OpenCode'    = Join-Path $HOME '.config' 'opencode' 'skills'
  'Antigravity' = Join-Path $HOME '.gemini' 'config' 'skills'
}

# ── 要驗哪些專案 ──
$projects = [Collections.Generic.List[string]]::new()
foreach ($one in $Source) {
  if (-not (Test-Path -LiteralPath $one -PathType Container)) {
    "❌ 找不到專案資料夾：$one"
    exit 1
  }
  $root = (Resolve-Path -LiteralPath $one).ProviderPath
  $cands = @($root)
  if ($Siblings) {
    $parent = Split-Path $root -Parent
    if ($parent) { $cands += @(Get-ChildItem -LiteralPath $parent -Directory | Sort-Object Name | ForEach-Object FullName) }
  }
  foreach ($c in $cands) {
    if ($projects -notcontains $c) { $projects.Add($c) }
  }
}
$withSkills = @($projects | Where-Object { Test-Path -LiteralPath (Join-Path $_ 'skills') -PathType Container })
if (-not $withSkills) {
  "⏭️ 沒有 skills/，沒有全域技能可驗：" + (($projects | ForEach-Object { Split-Path $_ -Leaf }) -join '、')
  exit 0
}

# ── 逐檔 hash：兩邊都要 -Force（含隱藏檔）、都套同一套 $skip，且比對的是「相對路徑」 ──
function Get-HashMap([string]$root) {
  $m = @{}
  Get-ChildItem -LiteralPath $root -Recurse -File -Force | ForEach-Object {
    $rel = [IO.Path]::GetRelativePath($root, $_.FullName)
    if ("$sep$rel" -notmatch $skip) { $m[$rel] = (Get-FileHash -LiteralPath $_.FullName).Hash }
  }
  return , $m
}

# hash 只會說「不同」；去 BOM ＋ CRLF→LF 之後再比一次，才分得出是內容還是表示法
function Get-FileFacts([string]$p) {
  $b   = [IO.File]::ReadAllBytes($p)
  $bom = ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF)
  $off = if ($bom) { 3 } else { 0 }
  $s   = [Text.Encoding]::UTF8.GetString($b, $off, $b.Length - $off)   # 用位移，不要切陣列（空檔會變 $null）
  $n   = [Text.Encoding]::UTF8.GetBytes(($s -replace "`r`n", "`n"))
  [pscustomobject]@{
    Bytes    = $b.Length - $off
    BOM      = $bom
    CRLF     = ([regex]::Matches($s, "`r`n")).Count
    NormHash = [BitConverter]::ToString([Security.Cryptography.SHA256]::HashData($n)) -replace '-', ''
  }
}

if (-not $Brief) {
  foreach ($d in $dests.GetEnumerator()) {
    if (-not (Test-Path -LiteralPath $d.Value -PathType Container)) { "   {0,-12} 目錄不存在，略過（這台沒裝）" -f $d.Key }
  }
}

$nOk = 0; $nEol = 0; $nBad = 0; $nUnchecked = 0; $nSkills = 0
$badBy = [ordered]@{}        # 專案名 → 不一致的技能名（給總結用）

foreach ($src in $withSkills) {
  $proj      = Split-Path $src -Leaf
  $skillsDir = Join-Path $src 'skills'

  # 來源技能：只收 skills/<資料夾>/SKILL.md 這一層，安裝名取自 frontmatter 的 name
  $skills = @(foreach ($d in Get-ChildItem -LiteralPath $skillsDir -Directory | Sort-Object Name) {
    $f = Join-Path $d.FullName 'SKILL.md'
    if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { continue }
    $line = Get-Content -LiteralPath $f -TotalCount 12 | Where-Object { $_ -match '^\s*name:' } | Select-Object -First 1
    $name = ("$line" -replace '^\s*name:\s*', '').Trim().Trim('"', "'")
    [pscustomobject]@{ Path = $d.FullName; Folder = $d.Name; Name = $name }
  })
  $nSkills += $skills.Count

  $invalid   = @($skills | Where-Object { $_.Name -notmatch '^[A-Za-z0-9._-]+$' })
  $dupes     = @($skills | Where-Object { $_.Name -match '^[A-Za-z0-9._-]+$' } |
                 Group-Object Name | Where-Object { $_.Count -gt 1 })
  $dupeNames = @($dupes | ForEach-Object { $_.Name })
  $todo      = @($skills | Where-Object { $_.Name -match '^[A-Za-z0-9._-]+$' -and $_.Name -notin $dupeNames })

  $out = @()                 # 這個專案要印的行；精簡模式下只有出事才印
  $notInstalled = @()

  foreach ($s in $todo) {
    $sMap  = $null
    $found = $false
    $found_ = @()            # 這個技能各家的非 OK 結果
    $label = if ($s.Folder -ne $s.Name) { "$($s.Name)（來源 skills/$($s.Folder)）" } else { $s.Name }

    foreach ($d in $dests.GetEnumerator()) {
      if (-not (Test-Path -LiteralPath $d.Value -PathType Container)) { continue }
      $t = Join-Path $d.Value $s.Name
      if (-not (Test-Path -LiteralPath $t -PathType Container)) { continue }
      $found = $true
      if ($null -eq $sMap) { $sMap = Get-HashMap $s.Path }
      $tMap = Get-HashMap $t

      $diff  = @($sMap.Keys | Where-Object { $tMap[$_] -ne $sMap[$_] } | Sort-Object)
      $extra = @($tMap.Keys | Where-Object { -not $sMap.ContainsKey($_) } | Sort-Object)

      $lines = @(); $real = 0; $eol = 0
      foreach ($rel in $diff) {
        if (-not $tMap.ContainsKey($rel)) {
          $real++
          $lines += "      {0}　副本缺這個檔" -f $rel
          continue
        }
        $a = Get-FileFacts (Join-Path $s.Path $rel)
        $c = Get-FileFacts (Join-Path $t $rel)
        if ($a.NormHash -eq $c.NormHash) {
          $eol++
          $lines += "      {0}　僅換行／BOM 差異　源:CRLF={1} BOM={2} ／ 副本:CRLF={3} BOM={4}" -f
                    $rel, $a.CRLF, $a.BOM, $c.CRLF, $c.BOM
        } else {
          $real++
          $lines += "      {0}　真內容差異　源:{1}B ／ 副本:{2}B" -f $rel, $a.Bytes, $c.Bytes
        }
      }
      foreach ($rel in $extra) { $lines += "      {0}　副本多出（來源沒有這個檔）" -f $rel }

      if ($real -eq 0 -and $extra.Count -eq 0 -and $eol -eq 0) {
        $nOk++
        if (-not $Brief) { $out += "   {0,-12} {1}　OK（{2} 檔）" -f $d.Key, $label, $sMap.Count }
        continue
      }
      if ($real -eq 0 -and $extra.Count -eq 0) {
        $nEol++
        $mark = '📐'
        $msg  = "僅換行／BOM 差異 {0} 檔（內容相同，非落後）" -f $eol
      } else {
        $nBad++
        if (-not $badBy.Contains($proj)) { $badBy[$proj] = @() }
        if ($badBy[$proj] -notcontains $s.Name) { $badBy[$proj] += $s.Name }
        $mark = '⚠️'
        $msg  = "不一致：內容差異 {0}、副本多出 {1}、僅換行／BOM {2}" -f $real, $extra.Count, $eol
      }
      $found_ += [pscustomobject]@{ Tool = $d.Key; Mark = $mark; Msg = $msg; Lines = $lines }
    }

    # 精簡模式：幾家的結果一模一樣時併成一筆（四家通常同時落後，逐家重複印只是雜訊）
    if ($Brief) {
      foreach ($g in $found_ | Group-Object { $_.Msg + "`n" + ($_.Lines -join "`n") }) {
        $out += "{0} {1}　{2}（{3}）" -f $g.Group[0].Mark, $label, $g.Group[0].Msg, (($g.Group | ForEach-Object Tool) -join '、')
        $out += $g.Group[0].Lines
      }
    } else {
      foreach ($r in $found_) {
        $out += "{0} {1,-12} {2}　{3}" -f $r.Mark, $r.Tool, $label, $r.Msg
        $out += $r.Lines
      }
    }
    if (-not $found) { $notInstalled += $label }
  }

  if ($notInstalled -and -not $Brief) { $out += "⏭️ 這台四家都沒裝（未比對）：" + ($notInstalled -join '、') }
  foreach ($s in $invalid) {
    $nUnchecked++
    $out += "⚠️ skills/{0} 的 name「{1}」不能當資料夾名（或沒有 name），未比對" -f $s.Folder, $s.Name
  }
  foreach ($g in $dupes) {
    $nUnchecked++
    $out += "⚠️ 同名來源 {0}（{1} 份：{2}），未比對——先決定哪份是正本" -f
            $g.Name, $g.Count, (($g.Group | ForEach-Object { "skills/$($_.Folder)" }) -join '、')
  }

  if ($out -or -not $Brief) {
    "📦 來源：$proj（$($skills.Count) 個技能）"
    $out
  }
}

''
$scope = "$($withSkills.Count) 個專案、$nSkills 個技能"
if ($nBad -gt 0) {
  "⚠️ {0} 份副本與來源不一致（{1}；一致 {2}、僅換行／BOM {3}）" -f $nBad, $scope, $nOk, $nEol
  foreach ($k in $badBy.Keys) { "   {0}：{1}" -f $k, ($badBy[$k] -join '、') }
  "   到上面各專案說「同步技能」可覆蓋。「不一致」不等於「副本落後」——來源還沒 pull、"
  "   或被雲端硬碟倒回舊版時長得一樣，同步流程會先讓 git 確認來源可信。"
  exit 1
}
if ($nOk + $nEol -eq 0) {
  "ℹ️ 沒有任何副本可比對（$scope）" + $(if ($nUnchecked) { "；另有 $nUnchecked 項未比對，見上" })
  exit 0
}
"✅ {0} 份副本與來源一致（{1}）" -f $nOk, $scope +
  $(if ($nEol)       { "；另有 $nEol 份僅換行／BOM 差異（內容相同）" }) +
  $(if ($nUnchecked) { "；另有 $nUnchecked 項未比對，見上" })
exit 0
