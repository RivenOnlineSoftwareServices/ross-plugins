<#
.SYNOPSIS
  Makes a letter on the scheme's letterhead: copies the letterhead .docx and fills its body from a simple text file.

.DESCRIPTION
  Purpose: HandsUp Phase 0 letters use the scheme's own letterhead template (headers, footers, logo and styles
  untouched). Only the body is replaced. Optionally also saves a PDF through Microsoft Word, if installed.
  Works on Windows PowerShell 5.1 and PowerShell 7; needs nothing installed for the .docx.

  Content file format (UTF-8), one paragraph per line, blank lines ignored:
    label: <text>     small line above the title (style Label)
    title: <text>     the letter's title (style Title)
    # <text>          numbered section heading (style Heading1)
    ## <text>         sub-heading (style Heading2)
    - <text>          bullet point (the template's bullet)
    > <text>          a quoted rule clause (plain paragraph, indented, italic)
    anything else     body text (Normal)
  **bold** inside any line is kept as bold.

.PARAMETER Template
  The letterhead .docx (never changed).

.PARAMETER Content
  The content text file described above.

.PARAMETER Out
  The new .docx to write. Must not exist yet (nothing is overwritten).

.PARAMETER Pdf
  Also save a PDF next to -Out, using Microsoft Word. Reports and carries on if Word is not available.

.OUTPUTS
  Writes -Out (and the PDF when asked); prints the paths written.
#>
param(
  [Parameter(Mandatory = $true)][string]$Template,
  [Parameter(Mandatory = $true)][string]$Content,
  [Parameter(Mandatory = $true)][string]$Out,
  [switch]$Pdf
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

# Escapes text for an XML text node.
function ConvertTo-XmlText([string]$s) {
  return [System.Security.SecurityElement]::Escape($s)
}

# Builds the runs for one line, turning **bold** spans into bold runs.
function New-Runs([string]$text, [string]$extraRunProps) {
  $out = New-Object System.Text.StringBuilder
  $parts = [regex]::Split($text, '(\*\*[^*]+\*\*)')
  foreach ($part in $parts) {
    if ($part.Length -eq 0) { continue }
    $bold = $part.StartsWith('**') -and $part.EndsWith('**') -and $part.Length -gt 4
    $t = if ($bold) { $part.Substring(2, $part.Length - 4) } else { $part }
    $rPr = $extraRunProps + $(if ($bold) { '<w:b/>' } else { '' })
    if ($rPr.Length -gt 0) { $rPr = "<w:rPr>$rPr</w:rPr>" }
    [void]$out.Append("<w:r>$rPr<w:t xml:space=""preserve"">$(ConvertTo-XmlText $t)</w:t></w:r>")
  }
  return $out.ToString()
}

$templateFull = (Resolve-Path -LiteralPath $Template).Path
$contentFull = (Resolve-Path -LiteralPath $Content).Path
if (Test-Path -LiteralPath $Out) { throw "Refusing to overwrite an existing file: $Out" }
$outDir = Split-Path -Parent ([System.IO.Path]::GetFullPath($Out))
if (-not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Path $outDir | Out-Null }
$outFull = [System.IO.Path]::GetFullPath($Out)

# Work on a copy, never on the letterhead itself.
Copy-Item -LiteralPath $templateFull -Destination $outFull

$zip = [System.IO.Compression.ZipFile]::Open($outFull, [System.IO.Compression.ZipArchiveMode]::Update)
try {
  $entry = $zip.GetEntry('word/document.xml')
  if ($null -eq $entry) { throw "The letterhead is not a Word document: $templateFull" }
  $r = New-Object System.IO.StreamReader($entry.Open(), [System.Text.Encoding]::UTF8)
  try { $xml = $r.ReadToEnd() } finally { $r.Dispose() }

  # The body is everything between <w:body> and the final section properties (which hold the header/footer links).
  $bodyStart = $xml.IndexOf('<w:body>')
  $sectStart = $xml.LastIndexOf('<w:sectPr')
  if ($bodyStart -lt 0 -or $sectStart -lt $bodyStart) { throw 'Unexpected letterhead layout: no body or section properties found.' }
  $bodyStart += '<w:body>'.Length
  $oldBody = $xml.Substring($bodyStart, $sectStart - $bodyStart)

  # Reuse the template's own bullet paragraph properties so bullets look exactly like the letterhead's.
  $bulletPPr = '<w:pPr><w:pStyle w:val="ListParagraph"/></w:pPr>'
  $m = [regex]::Match($oldBody, '<w:pPr>(?:(?!</w:pPr>).)*<w:pStyle w:val="ListParagraph"/>(?:(?!</w:pPr>).)*</w:pPr>')
  if ($m.Success) { $bulletPPr = $m.Value }

  $paras = New-Object System.Text.StringBuilder
  foreach ($raw in [System.IO.File]::ReadAllLines($contentFull, [System.Text.Encoding]::UTF8)) {
    $line = $raw.TrimEnd()
    if ($line.Trim().Length -eq 0) { continue }
    if ($line -match '^label:\s*(.*)$') { $pPr = '<w:pPr><w:pStyle w:val="Label"/></w:pPr>'; $runs = New-Runs $Matches[1] '' }
    elseif ($line -match '^title:\s*(.*)$') { $pPr = '<w:pPr><w:pStyle w:val="Title"/></w:pPr>'; $runs = New-Runs $Matches[1] '' }
    elseif ($line -match '^##\s+(.*)$') { $pPr = '<w:pPr><w:pStyle w:val="Heading2"/></w:pPr>'; $runs = New-Runs $Matches[1] '' }
    elseif ($line -match '^#\s+(.*)$') { $pPr = '<w:pPr><w:pStyle w:val="Heading1"/></w:pPr>'; $runs = New-Runs $Matches[1] '' }
    elseif ($line -match '^-\s+(.*)$') { $pPr = $bulletPPr; $runs = New-Runs $Matches[1] '' }
    elseif ($line -match '^>\s?(.*)$') { $pPr = '<w:pPr><w:ind w:left="567"/></w:pPr>'; $runs = New-Runs $Matches[1] '<w:i/>' }
    else { $pPr = ''; $runs = New-Runs $line '' }
    [void]$paras.Append("<w:p>$pPr$runs</w:p>")
  }
  if ($paras.Length -eq 0) { throw "The content file is empty: $contentFull" }

  $newXml = $xml.Substring(0, $bodyStart) + $paras.ToString() + $xml.Substring($sectStart)

  # Check the result is well-formed XML before writing it (no external entities are resolved).
  $check = New-Object System.Xml.XmlDocument
  $check.XmlResolver = $null
  $check.LoadXml($newXml)

  # Replace the document part.
  $entry.Delete()
  $newEntry = $zip.CreateEntry('word/document.xml')
  $w = New-Object System.IO.StreamWriter($newEntry.Open(), (New-Object System.Text.UTF8Encoding($false)))
  try { $w.Write($newXml) } finally { $w.Dispose() }
} catch {
  $zip.Dispose(); $zip = $null
  Remove-Item -LiteralPath $outFull -ErrorAction SilentlyContinue
  throw
} finally { if ($null -ne $zip) { $zip.Dispose() } }

Write-Output "Letter: $outFull"

if ($Pdf) {
  # Save a PDF through Word, if it is installed. wdFormatPDF = 17.
  $pdfPath = [System.IO.Path]::ChangeExtension($outFull, '.pdf')
  $word = $null
  try {
    $word = New-Object -ComObject Word.Application
    $word.Visible = $false
    $d = $word.Documents.Open($outFull, $false, $true)
    $d.SaveAs([ref]$pdfPath, [ref]17)
    $d.Close([ref]$false)
    Write-Output "PDF: $pdfPath"
  } catch {
    Write-Output "PDF not made (Microsoft Word not available here): $($_.Exception.Message). Open the .docx and use Save As PDF."
  } finally {
    if ($null -ne $word) { $word.Quit(); [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($word) }
  }
}
