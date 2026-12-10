<#
.SYNOPSIS
  Finds rows in an Excel workbook (.xlsx) that contain a search term, read-only, without Excel.

.DESCRIPTION
  Purpose: HandsUp letters need a resident's details (name, erf, address, e-mail) from the scheme's own
  register spreadsheet. This prints only the matching rows (with the header row), so Claude sees what it
  needs for one letter and not the whole register. The workbook is opened read-only and shared, so it may
  be open in Excel at the same time; nothing is written anywhere.
  Works on Windows PowerShell 5.1 and PowerShell 7; needs nothing installed.

  Request field "Path" (see below):
  The .xlsx file.

  Request field "Find" (see below):
  The text to look for (for example an erf, unit or door number, or a surname). Case is ignored. A number,
  optionally with up to two letters (305, 305A), is matched in the key column only and must equal it exactly
  (so 12 does not match 120, nor a row whose phone or arrears is 12); other text matches anywhere in a cell.
  Sheets a keyed search could not look in are named in the output.

  Request field "KeyHeader" (see below):
  The key column's header, used for number searches. Without it, each sheet uses the one of these headers
  it has: Erf, Unit, Unit no, Door, Door no, Section, Section no, Stand (a sectional scheme numbers its
  units or doors, an estate its erven). A sheet with two of them refuses a number search: name one. A column
  under a group label is never picked by itself. With KeyHeader, every search (a number or a unit such as
  305A) is an exact match in that column only.

  Request field "Max" (see below):
  The most matching rows to print (default 10).

.OUTPUTS
  Per sheet with matches: "Sheet: <name>", the header row, then each matching row as "Header: value" pairs.
#>
$Path = ''; $Find = ''; $KeyHeader = ''; $Max = 10
$KeyNames = @('Erf', 'Erf no', 'Unit', 'Unit no', 'Door', 'Door no', 'Section', 'Section no', 'Stand', 'Stand no')
$ErrorActionPreference = 'Stop'
# The command line carries no inputs (text typed into a command can break out of
# its quotes): with no parameters the inputs come from the request file Claude
# wrote with the Write tool (see Read-HandsUpRequest in handsup-find.ps1).
. (Join-Path $PSScriptRoot 'handsup-find.ps1')
function Stop-Request([string]$why) { Write-Output "REQUEST ERROR: $why"; exit 2 }
if ($true) {
  $req = Read-HandsUpRequest 'xlsx-lookup'
  if (-not $req.Ok) { Stop-Request $req.Error }
  $d = $req.Data
  $Path = [string]$d.path; $Find = [string]$d.find
  # Checked as given, BEFORE trimming, so a control character at either end is refused too (Codex #11 r1).
  # It must be text: a number, list, object or true/false is refused, as is one that is blank once trimmed (Gemini on #11).
  if ($d.PSObject.Properties.Name -contains 'keyHeader' -and $null -ne $d.keyHeader) {
    if ($d.keyHeader -isnot [string]) { Stop-Request 'keyHeader must be text' }
    $kh = [string]$d.keyHeader
    if ($kh.Length -gt 50 -or $kh -match '[\x00-\x1F\x7F-\x9F]') { Stop-Request 'keyHeader must be up to 50 characters with no control characters' }
    # Inner runs of spaces count as one, as in the headers ("Door  no" is "Door no").
    $KeyHeader = ($kh -replace '\s+', ' ').Trim()
    if (-not $KeyHeader) { Stop-Request 'keyHeader must not be blank' }
  }
  if ($d.PSObject.Properties.Name -contains 'max') {
    # Checked before any cast: only a whole number from 1 to 50 is accepted.
    $m = $d.max
    $isNum = ($m -is [int] -or $m -is [long] -or $m -is [double] -or $m -is [decimal])
    if (-not $isNum -or [math]::Floor([double]$m) -ne [double]$m -or [double]$m -lt 1 -or [double]$m -gt 50) { Stop-Request 'max must be 1 to 50' }
    $Max = [int]$m
  }
  if (-not (Test-RequestPath $Path)) { Stop-Request 'path must be a full path to the register' }
  if ($Find.Length -lt 1 -or $Find.Length -gt 100 -or $Find -match '[\x00-\x1F]') { Stop-Request 'find must be 1 to 100 characters with no control characters' }
  if ($Max -lt 1 -or $Max -gt 50) { Stop-Request 'max must be 1 to 50' }
}
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$S = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main'
$R = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships'
# Any erf number may be searched; text needs at least 2 characters so a search cannot list the register.
if (-not $Find.Trim()) { throw 'Search for something: the search text is blank.' }
# With keyHeader the match is exact in one column, so a one-letter unit (A, B) cannot list the register (Gemini #11 r2).
if (-not $KeyHeader -and $Find.Trim() -notmatch '^[0-9]+$' -and $Find.Trim().Length -lt 2) { throw 'Search for at least 2 characters.' }

# Loads XML without resolving any external entity.
function Read-Xml($zip, [string]$name) {
  $e = $zip.GetEntry($name)
  # Zip names are case-sensitive but Excel's relationship targets are not always written in the same case.
  if ($null -eq $e) { $e = $zip.Entries | Where-Object { $_.FullName -ieq $name } | Select-Object -First 1 }
  if ($null -eq $e) { return $null }
  $rd = New-Object System.IO.StreamReader($e.Open(), [System.Text.Encoding]::UTF8)
  try { $t = $rd.ReadToEnd() } finally { $rd.Dispose() }
  $d = New-Object System.Xml.XmlDocument
  $d.XmlResolver = $null
  $d.LoadXml($t)
  return $d
}

# Column letters of a cell reference (B12 -> B) as a number (A=1).
function Get-ColNumber([string]$ref) {
  $n = 0
  foreach ($ch in ($ref -replace '[^A-Za-z]', '').ToUpper().ToCharArray()) { $n = $n * 26 + ([int]$ch - 64) }
  return $n
}

$full = (Resolve-Path -LiteralPath $Path).Path
# Read-only and shared: works while the file is open in Excel or being synced.
$fs = New-Object System.IO.FileStream($full, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
$zip = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Read)
try {
  $ns = $null
  # Shared strings (most text cells point into this list).
  $shared = @()
  $ss = Read-Xml $zip 'xl/sharedStrings.xml'
  if ($null -ne $ss) {
    $ns = New-Object System.Xml.XmlNamespaceManager($ss.NameTable); $ns.AddNamespace('s', $S)
    foreach ($si in $ss.SelectNodes('/s:sst/s:si', $ns)) {
      $shared += (($si.SelectNodes('.//s:t', $ns) | ForEach-Object { $_.InnerText }) -join '')
    }
  }
  # Sheet names and their files.
  $wb = Read-Xml $zip 'xl/workbook.xml'
  $rels = Read-Xml $zip 'xl/_rels/workbook.xml.rels'
  $wns = New-Object System.Xml.XmlNamespaceManager($wb.NameTable); $wns.AddNamespace('s', $S); $wns.AddNamespace('r', $R)
  $target = @{}
  foreach ($rel in $rels.DocumentElement.ChildNodes) { if ($rel.Attributes) { $target[$rel.GetAttribute('Id')] = $rel.GetAttribute('Target') } }

  # An identifier is a number, optionally with up to two letters (305, 305A, 12BB): it is matched exactly in the
  # key column, never as part of another cell (an e-mail holding "305a"); a surname never looks like one (Codex #11 r2).
  $isNumber = $Find.Trim() -match '^[0-9]+[A-Za-z]{0,2}$'
  $needle = $Find.Trim().ToLowerInvariant()
  # Output is collected and printed only at the end, after EVERY sheet's headers were checked, so an
  # ambiguous sheet refuses the whole search before any resident row is shown.
  $printed = 0; $out = New-Object System.Collections.ArrayList; $truncated = $false
  # Sheets a keyed search could not look in (no key column): named in the output, so a single match is not
  # taken as the only one when another sheet numbers its rows under another header (Codex #11 r2).
  $skipped = New-Object System.Collections.ArrayList
  # Sheets that could not be opened are named in the output, never dropped silently (Gemini #11 r2).
  $unreadable = New-Object System.Collections.ArrayList
  $hints = New-Object System.Collections.ArrayList
  # Doubts about a sheet's header row or the label above it, for EVERY sheet searched, with or without a match:
  # a doubtful header can hide a row as easily as it can mislabel one (Codex #12 r3).
  $doubts = New-Object System.Collections.ArrayList
  # The layout each searched sheet was read with: its header row (number and text) and any group row or single
  # label above it. No rule picks the header right every time, so Claude has the person confirm this exact line
  # once per register and sheet, and again whenever it changes (Gemini #12 final pass).
  $layouts = New-Object System.Collections.ArrayList
  foreach ($sheet in $wb.SelectNodes('/s:workbook/s:sheets/s:sheet', $wns)) {
    $rid = $sheet.GetAttribute('id', $R)
    # A hidden sheet is often an old list: it is searched, but marked so a former owner is not taken as current.
    $label = $sheet.GetAttribute('name'); if ($sheet.GetAttribute('state') -in @('hidden', 'veryHidden')) { $label += ' (hidden)' }
    $t = $target[$rid]
    if (-not $t) { [void]$unreadable.Add($label); continue }
    $t = $t.Replace([string][char]92, '/')
    $entry = if ($t.StartsWith('/')) { $t.TrimStart('/') } elseif ($t.StartsWith('xl/', [System.StringComparison]::OrdinalIgnoreCase)) { $t } else { 'xl/' + $t }
    $sd = Read-Xml $zip $entry
    if ($null -eq $sd) { [void]$unreadable.Add($label); continue }
    $sns = New-Object System.Xml.XmlNamespaceManager($sd.NameTable); $sns.AddNamespace('s', $S)
    # Pass 1: every non-empty row as column number -> text, keeping its sheet row number ($rowNum) so the
    # header and group rows are chosen by the same physical-row rule as xlsx-update.ps1.
    $rows = New-Object System.Collections.ArrayList
    $rowNum = New-Object System.Collections.ArrayList
    # A row or cell with no usable r attribute is the next one in order: r is optional in the file format
    # (Gemini finder on #14 1e8fe375).
    $curRow = 0
    foreach ($row in $sd.SelectNodes('/s:worksheet/s:sheetData/s:row', $sns)) {
      $cells = @{}; $curCol = 0; $rn = 0
      if ([int]::TryParse([string]$row.GetAttribute('r'), [ref]$rn) -and $rn -gt 0) { $curRow = $rn } else { $curRow++ }
      foreach ($c in $row.SelectNodes('s:c', $sns)) {
        $cn = Get-ColNumber $c.GetAttribute('r'); if ($cn -gt 0) { $curCol = $cn } else { $curCol++ }
        $v = $c.SelectSingleNode('s:v', $sns)
        $type = $c.GetAttribute('t')
        $si = 0
        $text = if ($type -eq 's' -and $null -ne $v) { if ([int]::TryParse(([string]$v.InnerText).Trim(), [ref]$si) -and $si -ge 0 -and $si -lt @($shared).Count) { $shared[$si] } else { '' } }
                elseif ($type -eq 'inlineStr') { (($c.SelectNodes('.//s:t', $sns) | ForEach-Object { $_.InnerText }) -join '') }
                elseif ($null -ne $v) { $v.InnerText } else { '' }
        # A cell holding only spaces is empty, as a cleared cell is (Gemini final pass on #13).
        if (([string]$text).Trim() -ne '') { $cells[$curCol] = $text }
      }
      if ($cells.Count -gt 0) { [void]$rows.Add($cells); [void]$rowNum.Add($curRow) }
    }
    if ($rows.Count -eq 0) { continue }
    # The header is the widest all-text row among the first 10 sheet rows from the first used row
    # (registers often start with a title row). Blank rows count, as in Excel's UsedRange.
    # A cell holding a number, a code with digits (305A, G05, 1st, 2FA) or an email looks like data (Gemini #11 r4,
    # Codex #12 r1). No rule can always tell a header from a row of text, so the choice is checked: if a row above
    # the chosen header could also be the header (2+ cells, no plain number), or no row clearly is one, the result
    # says so and Claude asks which row is the header (Codex #12 r2).
    $hi = -1; $best = 0; $loose = @(); $lBest = 0; $lHi = -1; $winRows = @()
    for ($i = 0; $i -lt $rows.Count -and $rowNum[$i] -lt $rowNum[0] + 10; $i++) {
      $vals = @($rows[$i].Values)
      $allText = -not ($vals | Where-Object { $cell = ([string]$_).Trim(); $cell -match '^(?=.*[0-9])[0-9.,-]+$' -or $cell -match '^[A-Za-z]{0,3}[0-9]+[A-Za-z]{0,3}$' -or $cell -match '^[^@\s]+@[^@\s]+\.[^@\s]+$' })
      # A header has 2+ cells, so a one-cell title above a code-like header never wins (Codex #12 r3).
      if ($allText -and $vals.Count -ge 2 -and $vals.Count -gt $best) { $best = $vals.Count; $hi = $i }
      $noNumber = -not ($vals | Where-Object { ([string]$_).Trim() -match '^(?=.*[0-9])[0-9.,-]+$' })
      if ($noNumber -and $vals.Count -ge 2) { $loose += $i; if ($vals.Count -gt $lBest) { $lBest = $vals.Count; $lHi = $i } }
      $winRows += $i
    }
    $hdrDoubt = ''; $taken = $false
    if ($hi -lt 0 -and $lHi -ge 0) { $hi = $lHi; $taken = $true }
    # The window: the first 10 sheet rows from the first used one, and always the first row after the header, even
    # past the tenth (a sub-header there is named and fingerprinted like any other row; Gemini finder on #14 aa9a5c0f).
    $winEnd = [int]$rowNum[0] + 9
    if ($hi -ge 0 -and $hi + 1 -lt $rows.Count -and [int]$rowNum[$hi + 1] -gt $winEnd) { $winEnd = [int]$rowNum[$hi + 1]; $winRows += ($hi + 1) }
    $header = if ($hi -ge 0) { $rows[$hi] } else { @{} }
    # A group row just above the header (e.g. Resident | Co-Resident | Contractor) names the columns under it,
    # so repeated headers read as "Resident Email", "Co-Resident Email". Used if it has 2+ labels; one label, see below.
    $group = @{}
    # Every merged range as row/column bounds ($ of an absolute ref ignored; a ref with no row skipped).
    $merges = @(foreach ($mc in $sd.SelectNodes('/s:worksheet/s:mergeCells/s:mergeCell', $sns)) {
      $ref = [string]$mc.GetAttribute('ref'); $ends = $ref.Split(':')
      $s1 = $ends[0] -replace '[^0-9]', ''; $s2 = $ends[$ends.Count - 1] -replace '[^0-9]', ''
      if ($s1 -eq '' -or $s2 -eq '') { continue }
      $c1 = Get-ColNumber $ends[0]; $c2 = Get-ColNumber $ends[$ends.Count - 1]
      [pscustomobject]@{ Ref = $ref.ToUpper(); R1 = [math]::Min([int]$s1, [int]$s2); R2 = [math]::Max([int]$s1, [int]$s2); C1 = [math]::Min($c1, $c2); C2 = [math]::Max($c1, $c2) }
    })
    # The labels on the sheet row just above the header: its own cells, plus the text of any range merged DOWN
    # onto it from a row higher up (Excel keeps a merge's text in its top-left cell only), so a group or title
    # merged over two rows is not lost (Gemini finder on #13 bf468265).
    # $labelCells: each cell ("row,column") whose text was read as one of these labels (shown on the Layout line).
    $labels = @{}; $mEnd = @{}; $aboveRow = 0; $labelCells = @{}
    if ($hi -ge 0) {
      $aboveRow = [int]$rowNum[$hi] - 1
      if ($hi -ge 1 -and $rowNum[$hi - 1] -eq $aboveRow) { foreach ($k in $rows[$hi - 1].Keys) { $labels[$k] = $rows[$hi - 1][$k]; $labelCells["$aboveRow,$k"] = $true } }
      foreach ($m in $merges) {
        if ($m.R1 -le $aboveRow -and $m.R2 -ge $aboveRow) {
          $ti = $rowNum.IndexOf($m.R1)
          if ($ti -ge 0 -and $rows[$ti].ContainsKey($m.C1)) { if (-not $labels.ContainsKey($m.C1)) { $labels[$m.C1] = $rows[$ti][$m.C1]; $labelCells["$($m.R1),$($m.C1)"] = $true }; $mEnd[$m.C1] = $m.C2 }
        }
      }
    }
    $rowText = { param($r) (@($rows[$r].Keys | Sort-Object) | ForEach-Object { ([string]$rows[$r][$_]) -replace '\s+', ' ' }) -join ' | ' }
    if ($hi -lt 0) {
      $hdrDoubt = "(Header row? No header row was found; this sheet cannot be read reliably by column. Confirm that it holds no row to use before using a name; if it does, the layout is wrong.)"
    } else {
      # EVERY other row in the first 10 that could be the header (2+ cells, no plain number; a row past the 10th is named below with the other unread rows) is named, above or
      # below the one taken, wherever the data seems to start: no rule tells a header from a row of text, so none is
      # guessed (Gemini and Codex on #12; Codex #13 r1, r5, r6; Gemini final pass on #13). It may over-ask; the
      # person confirms once per fingerprint.
      # A row read as labels above the header is still named here: it may be the real header (tests 0.3.4), so it is
      # asked about twice rather than not at all (Gemini finder on #14 aa9a5c0f, answered by design).
      $others = @($loose | Where-Object { $_ -ne $hi })
      # Named by number only, never quoted: a resident's row may be among them, and the fingerprint already changes
      # if any of them does (Codex #13 r6).
      $parts = @(foreach ($eRow in $others) { "row $($rowNum[$eRow]) could also be the header" })
      if ($taken) {
        $hdrDoubt = "(Header row? No row is clearly the header; row $($rowNum[$hi]) was taken: '$(& $rowText $hi)'$(if ($parts.Count -gt 0) { '; ' + ($parts -join '; ') }). Confirm which row is the header, and that no other row named here is part of it or labels a column, before using a name.)"
      } elseif ($parts.Count -gt 0) {
        $hdrDoubt = "(Header row? Row $($rowNum[$hi]) was taken as the header, but $($parts -join '; '). Confirm which row is the header, and that no other row named here is part of it or labels a column, before using a name.)"
      }
    }
    $above = $labels.Count -gt 0
    if ($labels.Count -ge 2) {
      # A merged label covers its merged columns and no more; an unmerged one runs on to the next label as
      # before (Gemini finder on #13 bf468265).
      $current = ''; $stopAt = 0
      $maxCol = (@($header.Keys) + @($labels.Keys) + @($mEnd.Values) | Measure-Object -Maximum).Maximum
      for ($k = 1; $k -le $maxCol; $k++) {
        if ($labels.ContainsKey($k)) { $current = (([string]$labels[$k]) -replace '\s+', ' ').Trim(); $stopAt = if ($mEnd.ContainsKey($k)) { $mEnd[$k] } else { 0 } }
        $group[$k] = $current
        if ($stopAt -gt 0 -and $k -ge $stopAt) { $current = ''; $stopAt = 0 }
      }
    }
    # ONE label right above the header is never used as a group: it could be the sheet's title or a group over
    # some columns, and neither its position nor a merge (made before a column was added, say) settles which.
    # The sheet is always flagged Title or group? and Claude asks, merged across the header or not
    # (Gemini #11 r3, Codex #12 r1, Gemini #12 r1; simplified after Gemini's final pass on #12).
    $oneLabel = ''
    if ($labels.Count -eq 1) { $oneLabel = (([string]@($labels.Values)[0]) -replace '\s+', ' ').Trim() }
    # A header row with a range merged across columns may itself be a group row over the real header (one
    # with a year cell, say, which is not counted as a possible header): flag it (Gemini finder on #13 bf468265).
    if ($hi -ge 0) {
      $hm = @($merges | Where-Object { $_.R1 -le [int]$rowNum[$hi] -and $_.R2 -ge [int]$rowNum[$hi] -and ($_.C2 -gt $_.C1 -or $_.R2 -gt $_.R1) } | ForEach-Object { $_.Ref })
      if ($hm.Count -gt 0) {
        $mNote = "Row $($rowNum[$hi]), taken as the header, has merged cells ($($hm -join ', ')), so it may be a group row over the real header or part of a header over two rows."
        $hdrDoubt = if ($hdrDoubt) { $hdrDoubt.Substring(0, $hdrDoubt.Length - 1) + " $mNote)" } else { "(Header row? $mNote Confirm which row is the header, and that no other row named here is part of it or labels a column, before using a name.)" }
      }
      # Every other row in the window that is not on the Layout line is named, by number only: no rule tells a row of
      # data from a sub-header (a row of years under two Owner columns looks like data), so none is guessed (Gemini
      # finder on #14, 1e8fe375 and 6635976f; Codex r3 and r5). ABOVE the header a row is skipped only if each of its
      # cells was read as a label; rows already named as possible headers are not repeated. It costs no extra question:
      # the sheet's Layout line is confirmed once per fingerprint anyway, and the fingerprint covers these rows.
      $sRows = @(foreach ($i in $winRows) {
        if ($i -eq $hi -or $others -contains $i) { continue }
        $rn = [int]$rowNum[$i]
        if ($i -gt $hi -or @($rows[$i].Keys | Where-Object { -not $labelCells.ContainsKey("$rn,$_") }).Count -gt 0) { $rn }
      })
      if ($sRows.Count -gt 0) {
        $sNote = "Row$(if ($sRows.Count -gt 1) { 's' }) $($sRows -join ', ') $(if ($sRows.Count -gt 1) { 'were' } else { 'was' }) not read as part of the header but may be part of it or label its columns."
        $hdrDoubt = if ($hdrDoubt) { $hdrDoubt.Substring(0, $hdrDoubt.Length - 1) + " $sNote)" } else { "(Header row? $sNote Confirm which row is the header, and that no other row named here is part of it or labels a column, before using a name.)" }
      }
    }
    # A number is matched in the key column only, which must be exactly one column: the named one, or else
    # the ONE of $KeyNames this sheet has. A sheet with two of them (say Erf and Unit) cannot tell which number
    # was meant, so a number search there refuses and asks for keyHeader instead of guessing (Codex #11 r1);
    # nor can a sheet with two columns of the key's name.
    # A column under a group label (Postal Address | Unit) is named with it ("Postal Address Unit"), as in the
    # output. keyHeader must name it with its group in front ($keyLabel), so "Unit" never reaches a postal-address Unit (Gemini #11 r2),
    # and such a column is never picked automatically (Gemini on #11).
    # A header wrapped onto two lines in Excel (Alt+Enter) reads as one line: "Door<newline>no" is "Door no".
    $plain = { param($k) (([string]$header[$k]) -replace '\s+', ' ').Trim() }
    # Whether a column is grouped is kept apart from how its label reads: group "Unit" over "Unit no" is still grouped (Codex #11 r2).
    $grouped = { param($k) [bool]($group.ContainsKey($k) -and $group[$k]) }
    $full = { param($k) $h = & $plain $k; if ((& $grouped $k) -and -not $h.StartsWith($group[$k], [System.StringComparison]::OrdinalIgnoreCase)) { "$($group[$k]) $h" } else { $h } }
    # The name keyHeader must use: a grouped column ALWAYS carries its group, even when the header already starts
    # with it ("Unit" under group "Unit" is "Unit Unit"), so it can never be confused with an ungrouped Unit (Codex #11 r8).
    $keyLabel = { param($k) $h = & $plain $k; if (& $grouped $k) { "$($group[$k]) $h" } else { $h } }
    $keyCols = @(); $keyName = ''
    if ($KeyHeader) {
      # A trailing full stop is ignored on both sides, as for the automatic key names ("Erf no" finds "Erf No.").
      $keyCols = @($header.Keys | Where-Object { ((& $keyLabel $_) -replace '\.$', '') -ieq ($KeyHeader -replace '\.$', '') }); $keyName = $KeyHeader
    } else {
      # A trailing full stop is ignored, so "Unit No." is "Unit no" (Gemini #11 r4).
      $auto = { param($kn) @($header.Keys | Where-Object { -not (& $grouped $_) -and ((& $plain $_) -replace '\.$', '') -ieq $kn }) }
      $found = @($KeyNames | Where-Object { (& $auto $_).Count -gt 0 })
      if ($found.Count -gt 1 -and $isNumber) { throw "Sheet '$($sheet.GetAttribute('name'))' has more than one number column ($(($found | ForEach-Object { & $auto $_ } | ForEach-Object { & $keyLabel $_ }) -join ', ')), so '$Find' could be any of them. Ask which is meant and search again with keyHeader." }
      if ($found.Count -ge 1) { $keyName = $found[0]; $keyCols = & $auto $keyName }
    }
    # With keyHeader, ANY search (a number, or a unit like 305A) is an exact match in that one column only.
    $keyed = $isNumber -or [bool]$KeyHeader
    if ($hdrDoubt) { [void]$doubts.Add("'$label': $hdrDoubt") }
    $titleDoubt = ''
    if ($oneLabel) { $titleDoubt = "(Title or group? The row above the header holds only '$oneLabel'. The columns were read without it: if it labels any column, some or all, the layout is wrong. Confirm it is only the sheet's title before using a name.)"; [void]$doubts.Add("'$label': $titleDoubt") }
    # Each cell as column=value, the value quoted with any ' doubled, so a moved column or a merged label over
    # other columns changes the line and needs confirming again (Codex #12 r7).
    $colName = { param($n) $t = ''; while ($n -gt 0) { $m = ($n - 1) % 26; $t = [string][char](65 + $m) + $t; $n = [int][math]::Floor(($n - 1) / 26) }; $t }
    # A wrapped cell (Alt+Enter) is shown on one line, its line breaks as spaces, so the line stays one line.
    $cellsOf = { param($r) ((@($rows[$r].Keys | Sort-Object) | ForEach-Object { "$(& $colName $_)='" + ((([string]$rows[$r][$_]) -replace '\s+', ' ').Replace("'", "''")) + "'" }) -join ' ') }
    # A fingerprint of every row in the window (the first 10 sheet rows from the first used one, through the row after the header), on
    # every Layout line, header found or not: any change there changes the line, so a saved confirmation never
    # covers a layout the person has not seen (Codex #13 r2, r3). It hashes the RAW values, whitespace and all,
    # each as row, column number and length-prefixed value, so no two different windows serialise alike; the
    # spacing is collapsed only for display.
    if ($rows.Count -gt 0) {
      $win = New-Object System.Text.StringBuilder
      for ($w = 0; $w -lt $rows.Count -and $rowNum[$w] -le $winEnd; $w++) {
        [void]$win.Append("r$($rowNum[$w]);")
        foreach ($k in @($rows[$w].Keys | Sort-Object)) { $v = [string]$rows[$w][$k]; [void]$win.Append("c$k,$($v.Length):$v;") }
      }
      # Merged ranges touching the window count too, so a changed merge there changes the line on any sheet.
      $wTop = [int]$rowNum[0]; $wBot = $winEnd
      foreach ($mc in $sd.SelectNodes('/s:worksheet/s:mergeCells/s:mergeCell', $sns)) {
        $ref = [string]$mc.GetAttribute('ref'); $ends = $ref.Split(':')
        $s1 = $ends[0] -replace '[^0-9]', ''; $s2 = $ends[$ends.Count - 1] -replace '[^0-9]', ''
        if ($s1 -eq '' -or $s2 -eq '') { continue }
        if ([math]::Min([int]$s1, [int]$s2) -le $wBot -and [math]::Max([int]$s1, [int]$s2) -ge $wTop) { [void]$win.Append("m$($ref.ToUpper());") }
      }
    }
    # The fingerprint also hashes the line as shown and the sheet's Check lines, so a new script version that
    # reads the same rows differently gives a new fingerprint and the person confirms again (Codex #13 r6).
    # Every column's name as resolved (group and header), so a change in how labels map onto columns, a new
    # script version say, changes the fingerprint even when the rows and the Layout text do not (Gemini on #14).
    $colMap = ((@(@($header.Keys) + @($group.Keys) | Sort-Object -Unique) | ForEach-Object { $kl = [string](& $keyLabel $_); "h$_,$($kl.Length):$kl" }) -join ';')
    $fpFor = { param($body)
      if ($rows.Count -eq 0) { return '' }
      $sha = [System.Security.Cryptography.SHA256]::Create()
      try { $fp = (($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($win.ToString() + "`n" + $body + "`n" + $hdrDoubt + "`n" + $titleDoubt + "`n" + $colMap)) | Select-Object -First 6 | ForEach-Object { $_.ToString('x2') }) -join '') } finally { $sha.Dispose() }
      "; top rows $($rowNum[0])-$winEnd fingerprint $fp"
    }
    if ($hi -lt 0) { $nh = "'$label': no header row found"; [void]$layouts.Add($nh + (& $fpFor $nh)) }
    else {
      $lay = "'$label': header row $($rowNum[$hi]): $(& $cellsOf $hi)"
      $labText = ((@($labels.Keys | Sort-Object) | ForEach-Object { "$(& $colName $_)='" + ((([string]$labels[$_]) -replace '\s+', ' ').Replace("'", "''")) + "'" }) -join ' ')
      if ($labels.Count -ge 2) { $lay += "; group row $($aboveRow): $labText" }
      elseif ($labels.Count -eq 1) { $lay += "; row $($aboveRow) holds only $labText" }
      # Every merged range that touches the header row or the row above it, exactly as the file has it (across,
      # down or both), so a changed merge changes the line (Codex #12 r8).
      # By worksheet row: the header's own row and the one directly above it, blank or not (Codex #12 r9).
      $bot = [int]$rowNum[$hi]; $top = $bot - 1
      $mrefs = @(foreach ($mc in $sd.SelectNodes('/s:worksheet/s:mergeCells/s:mergeCell', $sns)) {
        $ref = [string]$mc.GetAttribute('ref'); $ends = $ref.Split(':')
        # Digits only, so an absolute ref ($A$1:$B$1) reads too; a ref with no row is skipped (Gemini final pass on #13).
        $s1 = $ends[0] -replace '[^0-9]', ''; $s2 = $ends[$ends.Count - 1] -replace '[^0-9]', ''
        if ($s1 -eq '' -or $s2 -eq '') { continue }
        $r1 = [int]$s1; $r2 = [int]$s2
        if ([math]::Min($r1, $r2) -le $bot -and [math]::Max($r1, $r2) -ge $top) { $ref.ToUpper() }
      })
      $lay += "; merged cells: $(if ($mrefs.Count -gt 0) { $mrefs -join ', ' } else { 'none' })"
      [void]$layouts.Add($lay + (& $fpFor $lay))
    }
    if ($keyCols.Count -gt 1 -and $keyed) { throw "Sheet '$($sheet.GetAttribute('name'))' has $($keyCols.Count) columns headed '$keyName', so its rows cannot be told apart. Fix the headers first." }
    if ($keyed -and $keyCols.Count -eq 0) {
      # Name the sheet's columns too, so the person can say which one holds the number (Gemini #11 r3).
      $cols = @($header.Keys | Sort-Object | Select-Object -First 8 | ForEach-Object { & $keyLabel $_ })
      [void]$skipped.Add("'$label' (its columns: $($cols -join ', ')$(if ($header.Count -gt 8) { ', ...' }))")
      # A keyHeader saved under the older naming ("Unit no" for "Unit no" under the group "Unit") no longer matches.
      # Never fall back to it silently (an ungrouped column could carry that name elsewhere): name the grouped
      # column it may have meant, so the person can confirm it and the new name is saved (Codex #11 r9).
      if ($KeyHeader) {
        foreach ($k in @($header.Keys | Where-Object { (& $grouped $_) -and (((& $plain $_) -replace '\.$', '') -ieq ($KeyHeader -replace '\.$', '') -or ((& $full $_) -replace '\.$', '') -ieq ($KeyHeader -replace '\.$', '')) })) {
          [void]$hints.Add("'$label' has the grouped column '$(& $keyLabel $k)': if that is the one meant, confirm it and search again with keyHeader '$(& $keyLabel $k)', and save that name.")
        }
      }
      continue
    }
    $shown = $false
    # Pass 2: rows below the header that contain the term.
    for ($i = $hi + 1; $i -lt $rows.Count -and -not $truncated; $i++) {
      $cells = $rows[$i]
      $hit = $false
      if ($keyed) {
        $hit = $cells.ContainsKey($keyCols[0]) -and ([string]$cells[$keyCols[0]]).Trim().ToLowerInvariant() -eq $needle
      } else {
        foreach ($val in $cells.Values) {
          if (([string]$val).Trim().ToLowerInvariant().Contains($needle)) { $hit = $true; break }
        }
      }
      if (-not $hit) { continue }
      if ($printed -ge $Max) { $truncated = $true; break }
      if (-not $shown) {
        [void]$out.Add("Sheet: $label"); $shown = $true
        # Says which column the number was matched in, so it can be checked against the kind of number asked for.
        if ($keyed) { [void]$out.Add("(matched in column '$(& $keyLabel $keyCols[0])')") }
      }
      $pairs = foreach ($k in ($cells.Keys | Sort-Object)) {
        # Row labels use the same names as keyHeader and the matched-column line, so a grouped column always
        # shows its group ("Unit Unit: 305" next to an ungrouped "Unit: 12") (Gemini #11 r4).
        $h = if ($header.ContainsKey($k)) { & $keyLabel $k } elseif (& $grouped $k) { "$($group[$k]) Column $k" } else { "Column $k" }
        "${h}: $($cells[$k])"
      }
      [void]$out.Add('- ' + ($pairs -join ' | '))
      $printed++
    }
  }
  $out | ForEach-Object { Write-Output $_ }
  if ($truncated) { Write-Output "(more than $Max rows match; only $Max are shown, and later rows and sheets were not read. Do not pick a person from this list: search again with a higher max, up to 50, or ask.)" }
  if ($skipped.Count -gt 0) { Write-Output "Not searched (no $(if ($KeyHeader) { "'$KeyHeader'" } else { 'key' }) column): $($skipped -join ', '). If one of these sheets lists owners, the match above may not be the only one." }
  foreach ($h in $hints) { Write-Output "Not the same name: $h" }
  foreach ($dbt in $doubts) { Write-Output "Check sheet $dbt" }
  foreach ($lay in $layouts) { Write-Output "Layout $lay" }
  if ($unreadable.Count -gt 0) { Write-Output "Could not read: $(($unreadable | ForEach-Object { "'$_'" }) -join ', '). These sheets were not searched, so the result above may be incomplete." }
  if ($printed -eq 0) {
    if ($KeyHeader) { Write-Output "No row has $KeyHeader '$Find' (only sheets with exactly one '$KeyHeader' column are searched)." }
    elseif ($isNumber) { Write-Output "No row has '$Find' in its key column (a sheet's key column is its one ungrouped column headed $($KeyNames -join ', '); under another header, or under a group label, name it with keyHeader)." }
    else { Write-Output "No row contains '$Find'." }
  }
} finally { $zip.Dispose(); $fs.Dispose() }
