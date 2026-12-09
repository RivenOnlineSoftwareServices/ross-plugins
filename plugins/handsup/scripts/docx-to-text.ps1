<#
.SYNOPSIS
  Reads a Word (.docx) file and writes its text as simple Markdown, so Claude can read and quote it.

.DESCRIPTION
  Purpose: HandsUp Phase 0 keeps a scheme's rules as Word files in its synced SharePoint folder. Claude Code
  cannot read .docx directly, so this turns one into Markdown with headings kept, which the setup and start
  skills store in the workspace's rules/ folder.
  Works on Windows PowerShell 5.1 and PowerShell 7; needs nothing installed.

  Request field "Path" (see below):
  The .docx file to read.

  Request field "Out" (see below):
  Optional. Where to write the Markdown (UTF-8). Without it the Markdown is written to the console.
  An existing file is only replaced with -Replace (used for the plugin's own copies in rules\).

  Request field "Replace" (see below):
  Allow -Out to replace an existing file. The new text is written to a temporary file first and then swapped in.

.OUTPUTS
  A SEARCH AID, not an exact copy: automatic clause numbers are not shown, and tracked changes appear as if
  accepted. Always confirm a clause's number and exact words in the source document before quoting it.
  Markdown text: "# " for Title/Heading 1, "## " for Heading 2, "### " for Heading 3, "- " for list items,
  plain lines for everything else. Empty paragraphs are dropped. Side effect: writes -Out when given.
#>
$Path = ''; $Out = ''; $Replace = $false
$ErrorActionPreference = 'Stop'
# The command line carries no inputs (text typed into a command can break out of
# its quotes): with no parameters the inputs come from the request file Claude
# wrote with the Write tool (see Read-HandsUpRequest in handsup-find.ps1).
. (Join-Path $PSScriptRoot 'handsup-find.ps1')
function Stop-Request([string]$why) { Write-Output "REQUEST ERROR: $why"; exit 2 }
if ($true) {
  $req = Read-HandsUpRequest 'docx-to-text'
  if (-not $req.Ok) { Stop-Request $req.Error }
  $Path = [string]$req.Data.path; $Out = [string]$req.Data.out; $Replace = ($req.Data.replace -eq $true)
  if (-not (Test-RequestPath $Path)) { Stop-Request 'path must be a full path to a .docx' }
  if ($Out -and -not (Test-RequestPath $Out)) { Stop-Request 'out must be a full path' }
}
Add-Type -AssemblyName System.IO.Compression.FileSystem

# Open the .docx (a zip) read-only and load its main document part.
$full = (Resolve-Path -LiteralPath $Path).Path
$zip = [System.IO.Compression.ZipFile]::OpenRead($full)
try {
  $entry = $zip.GetEntry('word/document.xml')
  if ($null -eq $entry) { throw "Not a Word document (no word/document.xml): $full" }
  $reader = New-Object System.IO.StreamReader($entry.Open(), [System.Text.Encoding]::UTF8)
  try { $xmlText = $reader.ReadToEnd() } finally { $reader.Dispose() }
} finally { $zip.Dispose() }

# Parse with the WordprocessingML namespace. XmlResolver is null so no external entity is ever fetched.
$doc = New-Object System.Xml.XmlDocument
$doc.XmlResolver = $null
$doc.LoadXml($xmlText)
$ns = New-Object System.Xml.XmlNamespaceManager($doc.NameTable)
$ns.AddNamespace('w', 'http://schemas.openxmlformats.org/wordprocessingml/2006/main')

$lines = New-Object System.Collections.Generic.List[string]
foreach ($p in $doc.SelectNodes('//w:body//w:p', $ns)) {
  # Join the paragraph's text runs; tabs and breaks become spaces so clause text stays on one line.
  $sb = New-Object System.Text.StringBuilder
  foreach ($n in $p.SelectNodes('.//w:t | .//w:tab | .//w:br', $ns)) {
    if ($n.LocalName -eq 't') { [void]$sb.Append($n.InnerText) } else { [void]$sb.Append(' ') }
  }
  $text = $sb.ToString().Trim()
  if ($text.Length -eq 0) { continue }

  # Map the paragraph style to a Markdown prefix.
  $styleNode = $p.SelectSingleNode('w:pPr/w:pStyle/@w:val', $ns)
  $style = if ($null -ne $styleNode) { $styleNode.Value } else { '' }
  $isList = $null -ne $p.SelectSingleNode('w:pPr/w:numPr', $ns)
  switch -Regex ($style) {
    '^(Title|Heading1)$' { $lines.Add('# ' + $text); break }
    '^Heading2$'         { $lines.Add('## ' + $text); break }
    '^Heading[3-9]$'     { $lines.Add('### ' + $text); break }
    default {
      if ($isList -or $style -eq 'ListParagraph') { $lines.Add('- ' + $text) } else { $lines.Add($text) }
    }
  }
}

$md = ($lines -join "`n") + "`n"
if ($Out) {
  $outFull = [System.IO.Path]::GetFullPath($Out)
  if ((Test-Path -LiteralPath $outFull) -and -not $Replace) { throw "Refusing to overwrite an existing file (use -Replace for the plugin's own copies): $outFull" }
  [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($outFull))
  # UTF-8 without a byte-order mark, written to a temporary file and then swapped in.
  $tmp = $outFull + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
  try {
    [System.IO.File]::WriteAllText($tmp, $md, (New-Object System.Text.UTF8Encoding($false)))
    # Without -Replace only File.Move is used, which fails if the file appeared meanwhile (never overwrites).
    if ($Replace -and (Test-Path -LiteralPath $outFull)) { [System.IO.File]::Replace($tmp, $outFull, [NullString]::Value) } else { [System.IO.File]::Move($tmp, $outFull) }
  } finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue } }
  Write-Output "Wrote $($lines.Count) paragraphs to $outFull"
} else {
  Write-Output $md
}
