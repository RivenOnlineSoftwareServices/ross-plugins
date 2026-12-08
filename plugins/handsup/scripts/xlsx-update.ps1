<#
.SYNOPSIS
  Changes ONE cell in the scheme's register: the row is found by its key (erf), the column by its header.

.DESCRIPTION
  Purpose: keep the resident register up to date from HandsUp, after the person has approved the exact
  change. Uses Microsoft Excel itself (so formatting, formulas and tables are kept), changes one cell and
  saves. SharePoint/OneDrive version history holds every earlier version.

  Safety:
  - Refuses if the workbook opens read-only (someone else has it open, or it is locked).
  - Refuses unless exactly one row has the key and exactly one column has the header.
  - Refuses if the cell's current value is not the one the person saw (-Expect), so a change made by
    someone else in the meantime is never overwritten.
  - Refuses to write into a formula cell.
  - Prints the old and new value; nothing else is printed or logged.

.PARAMETER Path
  The .xlsx register.
.PARAMETER Key
  The row's key, e.g. the erf number (exact match in the key column).
.PARAMETER KeyHeader
  The key column's header (default "Erf").
.PARAMETER Column
  The header of the column to change, e.g. "Email". If several columns share that header, use -ColumnNumber.
.PARAMETER Group
  The group label above the header (e.g. Resident, Co-Resident, Contractor) when several columns share a header.
.PARAMETER ColumnNumber
  The column number (A=1) instead of -Column.
.PARAMETER Expect
  The value the cell holds now, as shown to the person (use '' for an empty cell).
.PARAMETER Value
  The new value.
#>
param(
  [Parameter(Mandatory = $true)][string]$Path,
  [Parameter(Mandatory = $true)][string]$Key,
  [string]$KeyHeader = 'Erf',
  [string]$Column,
  [string]$Group,
  [int]$ColumnNumber = 0,
  [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Expect,
  [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Value
)
$ErrorActionPreference = 'Stop'
# '(empty)' stands for an empty cell: some shells drop an empty '' argument.
if ($Expect -eq '(empty)') { $Expect = '' }
if (-not $Column -and $ColumnNumber -le 0) { throw 'Give -Column (header text) or -ColumnNumber.' }
$full = (Resolve-Path -LiteralPath $Path).Path
# Only a real macro-free .xlsx: the name AND the package contents are checked before Excel opens it,
# so a renamed macro workbook (VBA or Excel 4.0 macro sheets) is refused and no code can run.
if ([System.IO.Path]::GetExtension($full) -ine '.xlsx') { throw 'Only .xlsx registers are changed here (no macro-enabled files).' }
Add-Type -AssemblyName System.IO.Compression
$pzip = $null
$pfs =New-Object System.IO.FileStream($full, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
try {
  $pzip = New-Object System.IO.Compression.ZipArchive($pfs, [System.IO.Compression.ZipArchiveMode]::Read)
  $ct = $pzip.GetEntry('[Content_Types].xml')
  if ($null -eq $ct) { throw 'This file is not a normal .xlsx workbook. Nothing was changed.' }
  $rd = New-Object System.IO.StreamReader($ct.Open())
  try { $types = $rd.ReadToEnd() } finally { $rd.Dispose() }
  $macroParts = @($pzip.Entries | Where-Object { $_.FullName -imatch '(vbaProject|macrosheets/|xl/dialogsheets/|intlMacrosheets/)' })
  if ($types -notmatch 'spreadsheetml\.sheet\.main\+xml' -or $types -imatch '(macroEnabled|vbaProject|macrosheet|dialogsheet)' -or $macroParts.Count -gt 0) {
    throw 'This workbook contains macros or is not a plain .xlsx, so it is not opened. Nothing was changed.'
  }
} finally { if ($pzip) { $pzip.Dispose() }; $pfs.Dispose() }

$xl = $null; $wb = $null
try {
  $xl = New-Object -ComObject Excel.Application
  $xl.Visible = $false
  $xl.DisplayAlerts = $false
  # Never run macros in the register: msoAutomationSecurityForceDisable (3), set before opening.
  $xl.AutomationSecurity = 3
  # UpdateLinks = 0 (never), ReadOnly = false.
  $wb = $xl.Workbooks.Open($full, 0, $false)
  if ($wb.ReadOnly) { throw 'The register is open by someone else or locked, so it opened read-only. Nothing was changed; try again when it is closed.' }

  # Find the sheet, header row and key column: the header is the widest all-text row in the first 10.
  # Every sheet is checked, and the key must be on exactly one row across the whole workbook.
  $found = $null; $sheetsWithKey = 0; $allHits = 0
  foreach ($ws in $wb.Worksheets) {
    $used = $ws.UsedRange
    $r0 = $used.Row; $c0 = $used.Column
    $rows = $used.Rows.Count; $cols = $used.Columns.Count
    if ($rows -lt 2) { continue }
    # The window starts at the first row holding a value (as xlsx-lookup.ps1 does), not at UsedRange,
    # which can begin at formatting-only rows above the data.
    $first = -1
    for ($r = $r0; $r -le $r0 + $rows - 1 -and $first -lt 0; $r++) {
      if ($xl.WorksheetFunction.CountA($ws.Rows.Item($r)) -gt 0) { $first = $r }
    }
    if ($first -lt 0) { continue }
    $best = -1; $bestCount = 0
    for ($r = $first; $r -lt [Math]::Min($first + 10, $r0 + $rows); $r++) {
      $n = 0; $allText = $true
      for ($c = $c0; $c -lt $c0 + $cols; $c++) {
        $t = [string]$ws.Cells.Item($r, $c).Text
        if ($t.Trim() -ne '') { $n++; if ($t.Trim() -match '^[0-9.,-]+$') { $allText = $false } }
      }
      if ($allText -and $n -gt $bestCount) { $bestCount = $n; $best = $r }
    }
    if ($best -lt 0) { continue }
    $headers = @{}
    for ($c = $c0; $c -lt $c0 + $cols; $c++) { $headers[$c] = ([string]$ws.Cells.Item($best, $c).Text).Trim() }
    $keyCols = @($headers.Keys | Where-Object { $headers[$_] -ieq $KeyHeader })
    # A sheet without a key column holds no residents (e.g. lists); one with several is ambiguous: refuse.
    if ($keyCols.Count -gt 1) { throw "Sheet '$($ws.Name)' has $($keyCols.Count) columns headed '$KeyHeader', so its rows cannot be told apart. Nothing was changed; fix the headers first." }
    if ($keyCols.Count -eq 0) { continue }
    $sheetsWithKey++
    $sheetHits = @()
    for ($r = $best + 1; $r -le $r0 + $rows - 1; $r++) {
      if (([string]$ws.Cells.Item($r, $keyCols[0]).Text).Trim() -eq $Key.Trim()) { $sheetHits += $r }
    }
    $allHits += $sheetHits.Count
    if ($sheetHits.Count -ge 1) { $found = @{ ws = $ws; header = $best; headers = $headers; keyCol = $keyCols[0]; hits = $sheetHits } }
  }
  if ($sheetsWithKey -eq 0) { throw "No sheet has exactly one column headed '$KeyHeader'." }
  if ($allHits -ne 1) { throw "Found $allHits rows with $KeyHeader '$Key' across the workbook; exactly one is needed. Nothing was changed." }
  $ws = $found.ws

  # The target column.
  # Group labels in the row above the header (e.g. Resident | Co-Resident | Contractor) cover the columns to their right.
  $groupOf = @{}
  if ($found.header -gt 1) {
    $current = ''
    foreach ($c in ($found.headers.Keys | Sort-Object)) {
      $g = ([string]$ws.Cells.Item($found.header - 1, $c).Text).Trim()
      if ($g -ne '') { $current = $g }
      $groupOf[$c] = $current
    }
  }
  if ($ColumnNumber -gt 0) { $col = $ColumnNumber }
  else {
    $cands = @($found.headers.Keys | Where-Object { $found.headers[$_] -ieq $Column.Trim() } | Sort-Object)
    if ($Group) { $cands = @($cands | Where-Object { $groupOf[$_] -ieq $Group.Trim() }) }
    if ($cands.Count -eq 0) { throw "No column headed '$Column'$(if ($Group) { " under '$Group'" })." }
    if ($cands.Count -gt 1) {
      $names = ($cands | ForEach-Object { "'$($groupOf[$_])'" }) -join ', '
      throw "Several columns are headed '$Column' (under $names); add -Group with the right one."
    }
    $col = $cands[0]
  }
  if ($col -eq $found.keyCol) { throw 'The key column itself is not changed here.' }

  # The row: the one row with this key (checked across the workbook above).
  $cell = $ws.Cells.Item($found.hits[0], $col)
  if ($cell.HasFormula) { throw 'That cell holds a formula; it is not changed here.' }
  $old = [string]$cell.Text
  # Exact, case-sensitive comparison: a change in case or spacing by someone else also counts as a change.
  if (-not [string]::Equals($old, $Expect, [System.StringComparison]::Ordinal)) { throw "The cell now holds '$old', not the expected '$Expect' (someone may have changed it). Nothing was changed." }

  # Write as text when the value is not a plain number, so phone numbers keep leading zeros.
  if ($Value -match '^[0-9]+(\.[0-9]+)?$' -and $Value -notmatch '^0[0-9]') { $cell.Value2 = [double]$Value } else { $cell.NumberFormat = '@'; $cell.Value2 = $Value }
  $wb.Save()
  Write-Output "Changed: sheet '$($ws.Name)', $KeyHeader $Key, column '$(($groupOf[$col] + ' ' + $found.headers[$col]).Trim())': '$old' -> '$Value'"
} finally {
  if ($null -ne $wb) { try { $wb.Close($false) } catch { }; try { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($wb) } catch { } }
  if ($null -ne $xl) { try { $xl.AutomationSecurity = 1 } catch { }; try { $xl.Quit() } catch { }; try { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($xl) } catch { } }
}
