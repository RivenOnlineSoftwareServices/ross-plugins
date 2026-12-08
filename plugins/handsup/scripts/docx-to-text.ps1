<#
.SYNOPSIS
  Reads a Word (.docx) file and writes its text as simple Markdown, so Claude can read and quote it.

.DESCRIPTION
  Purpose: HandsUp Phase 0 keeps a scheme's rules as Word files in its synced SharePoint folder. Claude Code
  cannot read .docx directly, so this turns one into Markdown with headings kept, which the setup and start
  skills store in the workspace's rules/ folder.
  Works on Windows PowerShell 5.1 and PowerShell 7; needs nothing installed.

.PARAMETER Path
  The .docx file to read.

.PARAMETER Out
  Optional. Where to write the Markdown (UTF-8). Without it the Markdown is written to the console.

.OUTPUTS
  Markdown text: "# " for Title/Heading 1, "## " for Heading 2, "### " for Heading 3, "- " for list items,
  plain lines for everything else. Empty paragraphs are dropped. Side effect: writes -Out when given.
#>
param(
  [Parameter(Mandatory = $true)][string]$Path,
  [string]$Out
)
$ErrorActionPreference = 'Stop'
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
  # UTF-8 without a byte-order mark, so Claude's Read tool sees clean text.
  [System.IO.File]::WriteAllText($Out, $md, (New-Object System.Text.UTF8Encoding($false)))
  Write-Output "Wrote $($lines.Count) paragraphs to $Out"
} else {
  Write-Output $md
}
