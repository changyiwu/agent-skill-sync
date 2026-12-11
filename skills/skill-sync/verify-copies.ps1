#!/usr/bin/env pwsh
#requires -Version 7
<#
.SYNOPSIS
  只驗不複製：比對專案 skills/ 底下的全域技能正本，與這台電腦四家 Agent 的安裝副本。

.DESCRIPTION
  skill-sync 步驟 6 的逐檔 hash 驗證就是這支腳本；單獨跑它＝「只驗不複製」模式。
  只讀不寫：不複製、不刪除、不動 git、不更新安裝清單。

  比對規則（排除清單、安裝名取自 frontmatter name、只看已存在的副本）的正本在這裡，
  SKILL.md 的步驟 1、4、5 沿用同一套——改這裡的 $skip 或 $dests，那邊要一起改。

  結束代碼：0＝全部一致（僅換行／BOM 差異也算 0，但會單獨列出）；1＝有不一致。

.PARAMETER Source
  專案根目錄（底下要有 skills/）。省略＝目前工作目錄。

.EXAMPLE
  pwsh -NoProfile -File verify-copies.ps1 -Source .
#>
param(
  [string]$Source = (Get-Location).Path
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

if (-not (Test-Path -LiteralPath $Source -PathType Container)) {
  "❌ 找不到專案資料夾：$Source"
  exit 1
}
$src       = (Resolve-Path -LiteralPath $Source).ProviderPath
$skillsDir = Join-Path $src 'skills'
if (-not (Test-Path -LiteralPath $skillsDir -PathType Container)) {
  "⏭️ $(Split-Path $src -Leaf) 沒有 skills/，沒有全域技能可驗"
  exit 0
}

# ── 來源技能：只收 skills/<資料夾>/SKILL.md 這一層，安裝名取自 frontmatter 的 name ──
$skills = @(foreach ($d in Get-ChildItem -LiteralPath $skillsDir -Directory | Sort-Object Name) {
  $f = Join-Path $d.FullName 'SKILL.md'
  if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { continue }
  $line = Get-Content -LiteralPath $f -TotalCount 12 | Where-Object { $_ -match '^\s*name:' } | Select-Object -First 1
  $name = ("$line" -replace '^\s*name:\s*', '').Trim().Trim('"', "'")
  [pscustomobject]@{ Path = $d.FullName; Folder = $d.Name; Name = $name }
})

$invalid = @($skills | Where-Object { $_.Name -notmatch '^[A-Za-z0-9._-]+$' })
$dupes   = @($skills | Where-Object { $_.Name -match '^[A-Za-z0-9._-]+$' } |
             Group-Object Name | Where-Object { $_.Count -gt 1 })
$dupeNames = @($dupes | ForEach-Object { $_.Name })
$todo    = @($skills | Where-Object { $_.Name -match '^[A-Za-z0-9._-]+$' -and $_.Name -notin $dupeNames })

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

"📦 來源：$(Split-Path $src -Leaf)（$($skills.Count) 個技能）"
foreach ($d in $dests.GetEnumerator()) {
  if (-not (Test-Path -LiteralPath $d.Value -PathType Container)) { "   {0,-12} 目錄不存在，略過（這台沒裝）" -f $d.Key }
}

$nOk = 0; $nEol = 0; $nBad = 0
$notInstalled = @()

foreach ($s in $todo) {
  $sMap  = $null
  $found = $false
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
      "   {0,-12} {1}　OK（{2} 檔）" -f $d.Key, $label, $sMap.Count
    } elseif ($real -eq 0 -and $extra.Count -eq 0) {
      $nEol++
      "📐 {0,-12} {1}　僅換行／BOM 差異 {2} 檔（內容相同，非落後）" -f $d.Key, $label, $eol
      $lines
    } else {
      $nBad++
      "⚠️ {0,-12} {1}　不一致：內容差異 {2}、副本多出 {3}、僅換行／BOM {4}" -f $d.Key, $label, $real, $extra.Count, $eol
      $lines
    }
  }
  if (-not $found) { $notInstalled += $label }
}

if ($notInstalled) { "⏭️ 這台四家都沒裝（未比對）：" + ($notInstalled -join '、') }
foreach ($s in $invalid) {
  "⚠️ skills/{0} 的 name「{1}」不能當資料夾名（或沒有 name），未比對" -f $s.Folder, $s.Name
}
foreach ($g in $dupes) {
  "⚠️ 同名來源 {0}（{1} 份：{2}），未比對——先決定哪份是正本" -f
    $g.Name, $g.Count, (($g.Group | ForEach-Object { "skills/$($_.Folder)" }) -join '、')
}

''
$unchecked = $invalid.Count + $dupes.Count
if ($nBad -gt 0) {
  "⚠️ {0} 份副本與來源不一致（一致 {1}、僅換行／BOM {2}）。說「同步技能」可覆蓋；" -f $nBad, $nOk, $nEol
  "   「不一致」不等於「副本落後」——來源被雲端硬碟倒回舊版時長得一樣，同步前先讓 git 確認來源可信。"
  exit 1
}
if ($nOk + $nEol -eq 0) {
  "ℹ️ 沒有任何副本可比對" + $(if ($unchecked) { "（另有 $unchecked 項未比對，見上）" })
  exit 0
}
"✅ {0} 份副本與來源一致" -f $nOk +
  $(if ($nEol)      { "；另有 $nEol 份僅換行／BOM 差異（內容相同）" }) +
  $(if ($unchecked) { "；另有 $unchecked 項未比對，見上" })
exit 0
