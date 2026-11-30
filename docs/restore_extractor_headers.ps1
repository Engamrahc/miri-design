# restore_extractor_headers.ps1 - optional, cosmetic.
# Puts the ORIGINAL MiriContentExtractor.kt back (clean "══" headers, original BOM
# and CRLF), then re-applies only the PILOT-A1 edit. Run from anywhere.

$ErrorActionPreference = 'Stop'
$kt  = 'android\app\src\main\kotlin\ph\edu\uc\miri\MiriContentExtractor.kt'
$src = "C:\Users\Charmagne\ecm\.miri_backup_20260920_201811\$kt"   # originals (NOT ...201822)
$dst = "C:\Users\Charmagne\ecm\$kt"

$bytes = [IO.File]::ReadAllBytes($src)
$bom   = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
$text  = [IO.File]::ReadAllText($src, [Text.Encoding]::UTF8)

$pattern = '(val raw = r\.text \?: continue)(\r?\n)([ \t]*)(val host = sanitiseIfUrl\(raw\))'
$insert  = '$1$2$3// PILOT-A1: a typed search in the address bar is not a URL; skip it.$2$3if (raw.contains('' '') || !raw.contains(''.'')) continue$2$3$4'
$new = [regex]::Replace($text, $pattern, $insert)
if ($new -eq $text) { throw 'PILOT-A1 anchor not found - nothing written' }

[IO.File]::WriteAllText($dst, $new, (New-Object Text.UTF8Encoding($bom)))
Write-Host "Restored original + PILOT-A1. Diff vs original (expect 2 added lines only):"
git diff --no-index -- $src $dst
