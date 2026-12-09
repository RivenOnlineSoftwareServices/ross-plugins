<#
.SYNOPSIS
  Makes a letter on the scheme's letterhead: copies the letterhead .docx and fills its body from a simple text file.

.DESCRIPTION
  Purpose: HandsUp letters use the scheme's own letterhead template. Headers, footers, logo and styles are left
  untouched; only the body is replaced. Optionally also saves a PDF through Microsoft Word, if it is installed.
  Works on Windows PowerShell 5.1 and PowerShell 7; needs nothing installed for the .docx.

  Never overwrites anything: the script picks a base name for which none of <name>.txt, <name>.docx and
  <name>.pdf exist, builds the letter in a temporary file, and moves it into place only when it is complete.

  Content file format (UTF-8), one paragraph per line, blank lines ignored:
    label: <text>     small line above the title (style Label)
    title: <text>     the letter's title (style Title)
    # <text>          section heading (style Heading1)
    ## <text>         sub-heading (style Heading2)
    - <text>          bullet point (the template's own bullet)
    > <text>          a quoted rule: written EXACTLY as given (no markup is read), indented and italic.
                      A clause of several paragraphs is several "> " lines.
    | <text>          a body line written EXACTLY as given (use it when a line starts with #, -, > or label:)
    anything else     body text (Normal); **bold** spans are made bold.

  Request field "Template" (see below):
  The letterhead .docx (never changed).

  Request field "Content" (see below):
  The content text file described above. A copy is kept next to the letter as <name>.txt.

  Request field "OutDir" (see below):
  The folder for the letter (created if missing).

  Request field "BaseName" (see below):
  The wanted file name without extension, e.g. 2026-12-08-noise. If taken, -2, -3 ... is added.

  Request field "Pdf" (see below):
  Also save a PDF, using Microsoft Word. If Word fails, the reason is reported and the .docx is still kept.

.OUTPUTS
  Prints "Letter: <path>", "Text: <path>" and, only when it was really made, "PDF: <path>".
#>
$Template = ''; $Content = ''; $OutDir = ''; $BaseName = ''; $Pdf = $false
$ErrorActionPreference = 'Stop'
# The command line carries no inputs (text typed into a command can break out of
# its quotes): with no parameters the inputs come from the request file Claude
# wrote with the Write tool (see Read-HandsUpRequest in handsup-find.ps1).
. (Join-Path $PSScriptRoot 'handsup-find.ps1')
function Stop-Request([string]$why) { Write-Output "REQUEST ERROR: $why"; exit 2 }
if ($true) {
  $req = Read-HandsUpRequest 'new-letter'
  if (-not $req.Ok) { Stop-Request $req.Error }
  $d = $req.Data
  $Template = [string]$d.template; $Content = [string]$d.content; $OutDir = [string]$d.outDir; $BaseName = [string]$d.baseName; $Pdf = ($d.pdf -eq $true)
  foreach ($pair in @(@('template', $Template), @('content', $Content), @('outDir', $OutDir))) { if (-not (Test-RequestPath $pair[1])) { Stop-Request "$($pair[0]) must be a full path" } }
  if ($BaseName -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,80}$') { Stop-Request 'baseName must be a plain file name: letters, digits, space, dot, dash, underscore (1 to 81 characters)' }
}
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$W = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main'

# Removes characters that XML 1.0 cannot hold (control characters other than tab, LF, CR).
function Remove-BadXmlChars([string]$s) {
  # Escapes only (no literal characters): Windows PowerShell 5.1 misreads non-ASCII in a file without a BOM.
  return [regex]::Replace($s, '[\x00-\x08\x0B\x0C\x0E-\x1F\uFFFE\uFFFF]', '')
}

# Creates <w:r><w:rPr>...</w:rPr><w:t xml:space="preserve">text</w:t></w:r> in $doc.
function New-Run($doc, [string]$text, [bool]$bold, [bool]$italic) {
  $r = $doc.CreateElement('w', 'r', $W)
  if ($bold -or $italic) {
    $rPr = $doc.CreateElement('w', 'rPr', $W)
    if ($bold) { [void]$rPr.AppendChild($doc.CreateElement('w', 'b', $W)) }
    if ($italic) { [void]$rPr.AppendChild($doc.CreateElement('w', 'i', $W)) }
    [void]$r.AppendChild($rPr)
  }
  $t = $doc.CreateElement('w', 't', $W)
  $sp = $doc.CreateAttribute('xml', 'space', 'http://www.w3.org/XML/1998/namespace')
  $sp.Value = 'preserve'
  [void]$t.Attributes.Append($sp)
  $t.InnerText = (Remove-BadXmlChars $text)
  [void]$r.AppendChild($t)
  return $r
}

# Creates a paragraph. $pPr is a node to clone (or $null); $styleId sets a style when the template has it.
function New-Para($doc, $pPr, [string]$styleId, [hashtable]$styles) {
  $p = $doc.CreateElement('w', 'p', $W)
  if ($null -ne $pPr) {
    [void]$p.AppendChild($pPr.CloneNode($true))
  } elseif ($styleId -and $styles.ContainsKey($styleId)) {
    $ppr = $doc.CreateElement('w', 'pPr', $W)
    $ps = $doc.CreateElement('w', 'pStyle', $W)
    $a = $doc.CreateAttribute('w', 'val', $W); $a.Value = $styleId; [void]$ps.Attributes.Append($a)
    [void]$ppr.AppendChild($ps); [void]$p.AppendChild($ppr)
  }
  return $p
}

# Adds runs for a line, turning **bold** spans into bold runs.
function Add-MarkedRuns($doc, $p, [string]$text) {
  foreach ($part in [regex]::Split($text, '(\*\*[^*]+\*\*)')) {
    if ($part.Length -eq 0) { continue }
    $bold = $part.StartsWith('**') -and $part.EndsWith('**') -and $part.Length -gt 4
    $t = if ($bold) { $part.Substring(2, $part.Length - 4) } else { $part }
    [void]$p.AppendChild((New-Run $doc $t $bold $false))
  }
}

# Reads a zip entry as UTF-8 text, or $null when it is absent.
function Read-Entry($zip, [string]$name) {
  $e = $zip.GetEntry($name)
  if ($null -eq $e) { return $null }
  $rd = New-Object System.IO.StreamReader($e.Open(), [System.Text.Encoding]::UTF8)
  try { return $rd.ReadToEnd() } finally { $rd.Dispose() }
}

# Loads XML without resolving any external entity.
function Read-Xml([string]$text) {
  $d = New-Object System.Xml.XmlDocument
  $d.XmlResolver = $null
  $d.PreserveWhitespace = $true
  $d.LoadXml($text)
  return $d
}

# ---- Inputs and a free base name ----
$templateFull = (Resolve-Path -LiteralPath $Template).Path
$contentFull = (Resolve-Path -LiteralPath $Content).Path
if ($BaseName -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,80}$') { throw "BaseName must be a plain file name (letters, digits, space, dot, dash, underscore): $BaseName" }
$dir = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetFullPath($OutDir)).FullName
$name = $BaseName; $n = 1
while ((Test-Path -LiteralPath (Join-Path $dir "$name.docx")) -or (Test-Path -LiteralPath (Join-Path $dir "$name.pdf")) -or (Test-Path -LiteralPath (Join-Path $dir "$name.txt"))) {
  $n++; $name = "$BaseName-$n"
}
$docxPath = Join-Path $dir "$name.docx"
$txtPath = Join-Path $dir "$name.txt"
$pdfPath = Join-Path $dir "$name.pdf"
$tmpPath = Join-Path $dir ("~handsup-" + [guid]::NewGuid().ToString('N') + '.docx')

try {
  # ---- Build the letter in a temporary copy ----
  [System.IO.File]::Copy($templateFull, $tmpPath, $false)
  $zip = [System.IO.Compression.ZipFile]::Open($tmpPath, [System.IO.Compression.ZipArchiveMode]::Update)
  try {
    $docText = Read-Entry $zip 'word/document.xml'
    if ($null -eq $docText) { throw "The letterhead is not a Word document: $templateFull" }
    $doc = Read-Xml $docText
    $ns = New-Object System.Xml.XmlNamespaceManager($doc.NameTable); $ns.AddNamespace('w', $W)

    # Styles the template really defines (so a missing style never produces a broken reference).
    $styles = @{}
    $stylesText = Read-Entry $zip 'word/styles.xml'
    if ($null -ne $stylesText) {
      $sd = Read-Xml $stylesText
      $sns = New-Object System.Xml.XmlNamespaceManager($sd.NameTable); $sns.AddNamespace('w', $W)
      foreach ($s in $sd.SelectNodes('//w:style/@w:styleId', $sns)) { $styles[$s.Value] = $true }
    }

    $body = $doc.SelectSingleNode('/w:document/w:body', $ns)
    if ($null -eq $body) { throw 'Unexpected letterhead layout: no document body.' }
    # The body's own (last, direct child) section properties hold the header and footer links: keep them.
    $sect = $body.SelectSingleNode('w:sectPr', $ns)
    if ($null -eq $sect) { throw 'Unexpected letterhead layout: no body-level section properties (header/footer).' }

    # The template's own bullet: the properties of its first list paragraph whose numbering format really is
    # a bullet (a numbered list is never used for bullets).
    $bulletPPr = $null
    $numText = Read-Entry $zip 'word/numbering.xml'
    if ($null -ne $numText) {
      $nd = Read-Xml $numText
      $nns = New-Object System.Xml.XmlNamespaceManager($nd.NameTable); $nns.AddNamespace('w', $W)
      foreach ($bp in $body.SelectNodes('.//w:p[w:pPr/w:numPr/w:numId]', $ns)) {
        $numId = $bp.SelectSingleNode('w:pPr/w:numPr/w:numId/@w:val', $ns)
        $ilvlNode = $bp.SelectSingleNode('w:pPr/w:numPr/w:ilvl/@w:val', $ns)
        $ilvl = if ($null -ne $ilvlNode) { $ilvlNode.Value } else { '0' }
        if ($null -eq $numId -or $numId.Value -notmatch '^[0-9]+$' -or $ilvl -notmatch '^[0-9]+$') { continue }
        $abs = $nd.SelectSingleNode("//w:num[@w:numId='$($numId.Value)']/w:abstractNumId/@w:val", $nns)
        if ($null -eq $abs -or $abs.Value -notmatch '^[0-9]+$') { continue }
        $fmt = $nd.SelectSingleNode("//w:abstractNum[@w:abstractNumId='$($abs.Value)']/w:lvl[@w:ilvl='$ilvl']/w:numFmt/@w:val", $nns)
        if ($null -ne $fmt -and $fmt.Value -eq 'bullet') { $bulletPPr = $bp.SelectSingleNode('w:pPr', $ns); break }
      }
    }
    if ($null -eq $bulletPPr) { Write-Output 'Note: this letterhead has no bullet style; bullets are written as plain lines starting with a dash.' }
    else { $bulletPPr = $bulletPPr.CloneNode($true) }

    # Remove every body child except the section properties.
    foreach ($child in @($body.ChildNodes)) { if (-not [object]::ReferenceEquals($child, $sect)) { [void]$body.RemoveChild($child) } }

    $count = 0; $lineNo = 0
    foreach ($raw in [System.IO.File]::ReadAllLines($contentFull, [System.Text.Encoding]::UTF8)) {
      $lineNo++
      $line = $raw.TrimEnd()
      if ($line.Trim().Length -eq 0) { continue }
      if ($raw -match '^>\s?(.*)$' -or $raw -match '^\|\s?(.*)$') {
        # Exact lines ('>' quoted rule, '|' literal): taken from the raw line, nothing trimmed or removed.
        # A character Word cannot hold stops the letter instead of being dropped silently.
        $exact = $Matches[1]
        if ((Remove-BadXmlChars $exact) -ne $exact) { throw "Line ${lineNo}: this exact line holds a character Word cannot store. Fix that line in the draft and run again." }
        if ($raw.StartsWith('>')) {
          # Quoted rule: indented and italic.
          $p = $doc.CreateElement('w', 'p', $W)
          $ppr = $doc.CreateElement('w', 'pPr', $W); $ind = $doc.CreateElement('w', 'ind', $W)
          $a = $doc.CreateAttribute('w', 'left', $W); $a.Value = '567'; [void]$ind.Attributes.Append($a)
          [void]$ppr.AppendChild($ind); [void]$p.AppendChild($ppr)
          [void]$p.AppendChild((New-Run $doc $exact $false $true))
        } else {
          $p = New-Para $doc $null '' $styles; [void]$p.AppendChild((New-Run $doc $exact $false $false))
        }
      } elseif ($line -match '^label:\s*(.*)$') {
        $p = New-Para $doc $null 'Label' $styles; Add-MarkedRuns $doc $p $Matches[1]
      } elseif ($line -match '^title:\s*(.*)$') {
        $p = New-Para $doc $null 'Title' $styles; Add-MarkedRuns $doc $p $Matches[1]
      } elseif ($line -match '^##\s+(.*)$') {
        $p = New-Para $doc $null 'Heading2' $styles; Add-MarkedRuns $doc $p $Matches[1]
      } elseif ($line -match '^#\s+(.*)$') {
        $p = New-Para $doc $null 'Heading1' $styles; Add-MarkedRuns $doc $p $Matches[1]
      } elseif ($line -match '^-\s+(.*)$') {
        if ($null -ne $bulletPPr) { $p = New-Para $doc $bulletPPr '' $styles; Add-MarkedRuns $doc $p $Matches[1] }
        else { $p = New-Para $doc $null '' $styles; Add-MarkedRuns $doc $p ('- ' + $Matches[1]) }
      } else {
        $p = New-Para $doc $null '' $styles; Add-MarkedRuns $doc $p $line
      }
      [void]$body.InsertBefore($p, $sect); $count++
    }
    if ($count -eq 0) { throw "The content file is empty: $contentFull" }

    # Replace the document part with the new XML.
    $zip.GetEntry('word/document.xml').Delete()
    $newEntry = $zip.CreateEntry('word/document.xml')
    $sw = New-Object System.IO.StreamWriter($newEntry.Open(), (New-Object System.Text.UTF8Encoding($false)))
    try { $sw.Write($doc.OuterXml) } finally { $sw.Dispose() }
  } finally { $zip.Dispose() }

  # Check the finished package opens and its document part parses, then put it in place (fails if the name was taken meanwhile).
  $check = [System.IO.Compression.ZipFile]::OpenRead($tmpPath)
  try { [void](Read-Xml (Read-Entry $check 'word/document.xml')) } finally { $check.Dispose() }
  [System.IO.File]::Move($tmpPath, $docxPath)
  # The text copy belongs with the letter: if it cannot be written, the letter is taken back out too.
  try { [System.IO.File]::Copy($contentFull, $txtPath, $false) }
  catch { Remove-Item -LiteralPath $docxPath -Force -ErrorAction SilentlyContinue; throw }
} catch {
  if (Test-Path -LiteralPath $tmpPath) { Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue }
  throw
}

Write-Output "Letter: $docxPath"
Write-Output "Text: $txtPath"

if ($Pdf) {
  # Save a PDF through Word. wdFormatPDF = 17. Only reported when the file really exists afterwards.
  # Word writes to a unique temporary name; the PDF is then moved to its name only if that is still free.
  $word = $null; $d = $null
  $pdfTmp = Join-Path $dir ('~handsup-' + [guid]::NewGuid().ToString('N') + '.pdf')
  try {
    $word = New-Object -ComObject Word.Application
    $word.Visible = $false
    $word.DisplayAlerts = 0
    $d = $word.Documents.Open($docxPath, $false, $true)
    # Word's COM interface needs plain .NET values behind [ref]; Join-Path returns a wrapped string.
    [object]$pdfTarget = [string]$pdfTmp; [object]$pdfFormat = [int]17
    $d.SaveAs([ref]$pdfTarget, [ref]$pdfFormat)
    if (-not (Test-Path -LiteralPath $pdfTmp)) { Write-Output 'PDF not made: Word reported no error but no PDF file appeared. Open the .docx and use Save As PDF.' }
    else {
      try { [System.IO.File]::Move($pdfTmp, $pdfPath); Write-Output "PDF: $pdfPath" }
      catch { Write-Output "PDF not made: a file named $pdfPath appeared meanwhile and was left alone. Open the .docx and use Save As PDF." }
    }
  } catch {
    Write-Output "PDF not made: $($_.Exception.Message). The .docx is ready; open it and use Save As PDF."
  } finally {
    if ($null -ne $d) {
      try { $d.Close([ref]$false) } catch { }
      try { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($d) } catch { }
    }
    if ($null -ne $word) {
      try { $word.Quit() } catch { }
      try { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($word) } catch { }
    }
    # A half-written or unmoved temporary PDF is never left behind.
    if (Test-Path -LiteralPath $pdfTmp) { Remove-Item -LiteralPath $pdfTmp -Force -ErrorAction SilentlyContinue }
  }
}
