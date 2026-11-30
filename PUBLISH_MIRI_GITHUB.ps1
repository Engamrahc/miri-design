# PUBLISH_MIRI_GITHUB.ps1
# Uploads the MIRI project to an empty GitHub repository, leaving out build
# files, backups and Firebase keys. Safe to run again later: it only uploads
# what changed.
#
# Run from the project folder:
#   powershell -ExecutionPolicy Bypass -File .\PUBLISH_MIRI_GITHUB.ps1 -RepoUrl https://github.com/YOURNAME/miri-capstone.git
param(
  [Parameter(Mandatory = $true)][string]$RepoUrl,
  [string]$ProjectRoot = (Get-Location).Path,
  [string]$Message = 'MIRI capstone source code (final defense build v5.6)'
)

function Say($m, $c = 'White') { Write-Host $m -ForegroundColor $c }

if ($RepoUrl -match 'YOURNAME') {
  Write-Host "Use your real repository link, not YOURNAME. On GitHub open your repo, click the green Code button, and copy the HTTPS link." -ForegroundColor Red
  exit 1
}

if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
  Say "Git is not installed. Install it with:  winget install --id Git.Git -e" 'Red'
  Say "Then close and reopen PowerShell and run this again." 'Red'
  exit 1
}
if (-not (Test-Path (Join-Path $ProjectRoot 'pubspec.yaml'))) {
  Say "Run this inside the MIRI project folder (the one with pubspec.yaml)." 'Red'; exit 1
}
Push-Location $ProjectRoot
try {
  # 1. Leave out build output, backups, local paths and keys.
  $gi = Join-Path $ProjectRoot '.gitignore'
  $marker = '# --- MIRI publish rules ---'
  $existing = if (Test-Path $gi) { Get-Content $gi -Raw } else { '' }
  if ($existing -notmatch [regex]::Escape($marker)) {
    $rules = @(
      '', $marker,
      'build/', '.dart_tool/', '.idea/', '*.iml', '.vscode/',
      '.miri_backup*/', '.miri_backups/', 'MIRI_defense_patch*/', '*.zip', '*.apk', '*.aab',
      'android/local.properties', 'android/key.properties', '*.jks', '*.keystore',
      'android/app/google-services.json', 'ios/Runner/GoogleService-Info.plist', 'lib/firebase_options.dart',
      '.env', '*.log'
    )
    Add-Content -Path $gi -Value $rules -Encoding UTF8
    Say "OK   .gitignore updated (build files, backups and Firebase keys are left out)" 'Green'
  }
  # v2 rules: the code dump holds every file INCLUDING the Firebase keys, and
  # the .bak_ copies are old versions, not source.
  $existing = Get-Content $gi -Raw
  $marker2 = '# --- MIRI publish rules v2 ---'
  if ($existing -notmatch [regex]::Escape($marker2)) {
    Add-Content -Path $gi -Value @('', $marker2, 'code_dump*.txt', '*.bak_*', '*.bak', '.git_before_publish*/') -Encoding UTF8
    Say "OK   .gitignore: code dump and .bak files left out too" 'Green'
  }

  # 2. Name and email for the commit (asked once).
  if (-not (git config user.name))  { git config --global user.name  (Read-Host 'Your name for GitHub commits') }
  if (-not (git config user.email)) { git config --global user.email (Read-Host 'Your GitHub email') }

  # 3. Start the repository if this folder is not one yet. If an older local
  # history already contains the Firebase keys, pushing it would upload them
  # inside old commits, so that history is set aside (kept, not deleted).
  if (Test-Path (Join-Path $ProjectRoot '.git')) {
    $hasCommits = $false
    git rev-parse --verify HEAD 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) { $hasCommits = $true }
    if ($hasCommits) {
      $leak = git log --all --format=%h -- android/app/google-services.json lib/firebase_options.dart code_dump.txt 2>$null
      if ($leak) {
        $old = '.git_before_publish_' + (Get-Date -Format 'yyyyMMdd_HHmmss')
        Rename-Item -LiteralPath (Join-Path $ProjectRoot '.git') -NewName $old
        Say "Note: the old local Git history had the Firebase keys in it. It was moved to $old (nothing deleted)." 'Yellow'
      }
    }
  }
  if (-not (Test-Path (Join-Path $ProjectRoot '.git'))) {
    git init -b main | Out-Null
    Say "OK   new Git repository" 'Green'
  }
  # 4. Stage, then take the key files out again in case they were tracked
  # before the rules existed, then check before anything leaves the laptop.
  # Clear the staging area first so files staged by an earlier run that are
  # now ignored (code dump, .bak copies) drop out. Nothing on disk changes.
  git rm -r --cached --quiet --ignore-unmatch . 2>$null | Out-Null
  git -c core.safecrlf=false -c core.autocrlf=true add -A 2>$null
  foreach ($f in @('android/app/google-services.json','ios/Runner/GoogleService-Info.plist','lib/firebase_options.dart','android/local.properties','code_dump.txt')) {
    git rm --cached --quiet --ignore-unmatch -- $f 2>$null | Out-Null
  }
  $staged = git diff --cached --name-only --diff-filter=ACMR
  $bad = $staged | Where-Object { $_ -match 'google-services\.json|GoogleService-Info|firebase_options\.dart|local\.properties|code_dump|\.jks$|\.keystore$|^build/|miri_backup' }
  if ($bad) { Say "STOP  these should not be uploaded:" 'Red'; $bad | ForEach-Object { Say "      $_" 'Red' }; exit 1 }
  # Last guard: no Google API key anywhere in what will be uploaded.
  $keyFiles = git grep --cached -l -E 'AIza[0-9A-Za-z_-]{30,}' 2>$null
  if ($keyFiles) { Say "STOP  a Google API key is inside these files:" 'Red'; $keyFiles | ForEach-Object { Say "      $_" 'Red' }; Say "      Send me this list." 'Red'; exit 1 }
  $big = $staged | Where-Object { (Test-Path $_) -and ((Get-Item $_).Length -gt 50MB) }
  if ($big) { Say "STOP  files over 50 MB (GitHub refuses them):" 'Red'; $big | ForEach-Object { Say "      $_" 'Red' }; exit 1 }
  Say ("OK   {0} files ready to upload" -f @($staged).Count) 'Green'
  if (-not (Test-Path 'firmware')) { Say "Note: no firmware folder. Put MIRI_Buddy_v3_2_defense.ino in a folder named firmware to include the Buddy code." 'Yellow' }

  # 5. Commit and push.
  git commit -m $Message | Out-Null
  git branch -M main
  if (git remote | Select-String -Quiet '^origin$') { git remote set-url origin $RepoUrl } else { git remote add origin $RepoUrl }
  Say "Uploading. If a browser window asks you to sign in to GitHub, sign in and allow it." 'Cyan'
  git push -u origin main
  if ($LASTEXITCODE -ne 0) { Say "Upload failed. Copy the red text above and send it." 'Red'; exit 1 }

  $web = $RepoUrl -replace '\.git$', ''
  Say ""
  Say "DONE  Source code link for the appendix:  $web" 'Green'
} finally {
  Pop-Location
}
