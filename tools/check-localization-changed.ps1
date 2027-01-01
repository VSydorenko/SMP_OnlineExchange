#Requires -Version 7
<#
Перевірка двох мов (ru, uk) у файлах розширення, яких немає в тегу бази або вміст яких від нього відрізняється.
Тексти замороженої 3.5 у незмінених файлах не перевіряються.

Команд дві. Перша — check-localization.ps1 поруч: незмінна копія скрипта скіла v8storagekit:1c-localization;
з її знахідок лишаються лише знахідки у змінених файлах. Друга ловить у тих самих файлах те, чого копія не бачить
(SMP_V8StorageKit#334): багатомовний рядок у тегу з атрибутами без однієї з мов, порожній <Synonym/>, порожній
<v8:content/>.

  pwsh -NoProfile -File tools/check-localization-changed.ps1             перевірка
  pwsh -NoProfile -File tools/check-localization-changed.ps1 -SelfTest   той самий шлях на підставних файлах з вадами

Код виходу 1, якщо є знахідки, а також якщо перевірка не може ручатися за результат.
#>
param(
    [string]$Base = 'base/3.5',
    [switch]$SelfTest
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
# До першого виклику git: типове кодування консолі Windows (cp866) псує кириличні шляхи, перетин переліків
# порожніє, і перевірка зеленіє.
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$RepoRoot = Split-Path -Parent $PSScriptRoot
$Root = $SelfTest ? 'tools/localization-fixtures/Приклади' : 'СМП_ОнлайнОбменДанными/cfe/src'
$RequiredLangs = 'ru', 'uk'

function Stop-Check([string]$Message) {
    Write-Host "ПОМИЛКА: $Message"
    exit 1
}

# Перелік шляхів від кореня репозиторію з виводу git із ключем -z.
function Get-GitPaths([string[]]$GitArgs) {
    $out = & git -C $RepoRoot @GitArgs
    if ($LASTEXITCODE -ne 0) { Stop-Check "git $($GitArgs -join ' ') завершився з кодом $LASTEXITCODE" }
    ($out -join "`n").Split([char]0, [StringSplitOptions]::RemoveEmptyEntries)
}

function New-PathSet($Paths) {
    , [System.Collections.Generic.HashSet[string]]::new([string[]]@($Paths | Where-Object { $_ }), [StringComparer]::Ordinal)
}

# Файли кореня, яких немає в тегу бази або які від нього відрізняються; вилучені не входять.
function Get-ChangedFiles {
    $null = & git -C $RepoRoot rev-parse --verify --quiet "refs/tags/$Base^{commit}"
    if ($LASTEXITCODE -ne 0) { Stop-Check "немає тега бази $Base" }

    $diff = 'diff', '--no-renames', '--no-relative', '--name-only', '-z'
    $changed = New-PathSet (Get-GitPaths ($diff + "refs/tags/$Base" + '--' + $Root))
    $changed.UnionWith([string[]]@(Get-GitPaths @('ls-files', '-o', '--exclude-standard', '-z', '--', $Root)))
    $changed.ExceptWith([string[]]@(Get-GitPaths ($diff + '--diff-filter=D' + "refs/tags/$Base" + '--' + $Root)))

    foreach ($path in $changed) {
        if (-not (Test-Path -LiteralPath (Join-Path $RepoRoot $path) -PathType Leaf)) {
            Stop-Check "змінений файл не знайдено на диску: $path"
        }
    }
    if ($changed.Count -eq 0) { Stop-Check "у $Root немає змінених файлів: перевіряти нема чого" }
    , $changed
}

function Assert-Languages {
    $dir = Join-Path $RepoRoot $Root 'Languages'
    $codes = @(
        if (Test-Path -LiteralPath $dir -PathType Container) {
            Get-ChildItem -LiteralPath $dir -File -Filter '*.xml' | ForEach-Object {
                [regex]::Match([System.IO.File]::ReadAllText($_.FullName), '<LanguageCode>(\w+)</LanguageCode>').Groups[1].Value
            }
        }
    )
    foreach ($lang in $RequiredLangs) {
        if ($codes -cnotcontains $lang) { Stop-Check "у $Root немає мови $lang" }
    }
}

# Перша команда: копія скрипта скіла по всьому кореню, далі відбір знахідок за зміненими файлами.
function Get-CopyFindings($Changed) {
    Push-Location -LiteralPath $RepoRoot
    try {
        $out = @(& pwsh -NoProfile -File (Join-Path $PSScriptRoot 'check-localization.ps1') $Root)
        $code = $LASTEXITCODE
    } finally {
        Pop-Location
    }

    $found = @($out | ForEach-Object {
            if ($_ -match '^(?<path>.+?):(?<line>\d+): (?<text>.*)$') {
                [pscustomobject]@{ Path = $Matches.path.Replace('\', '/'); Line = [int]$Matches.line; Text = $Matches.text }
            }
        })
    $total = if ($out.Count -and $out[-1] -match '^Знахідок: (\d+)$') { [int]$Matches[1] } else { $null }
    if ($null -eq $total -or $total -ne $found.Count -or $code -ne [int]($total -gt 0)) {
        $out | Select-Object -Last 10 | Write-Host
        Stop-Check "копія скрипта скіла впала або її вивід не розібрано (код $code, підсумок $total, рядків $($found.Count))"
    }

    $rootFull = Join-Path $RepoRoot $Root
    $rootFiles = New-PathSet (Get-ChildItem -LiteralPath $rootFull -Recurse -File | ForEach-Object {
            "$Root/" + [System.IO.Path]::GetRelativePath($rootFull, $_.FullName).Replace('\', '/')
        })
    foreach ($finding in $found) {
        if (-not $rootFiles.Contains($finding.Path)) { Stop-Check "шлях знахідки не зіставлено з файлом кореня: $($finding.Path)" }
        if ($Changed.Contains($finding.Path)) { $finding }
    }
}

# Друга команда: те, чого копія не бачить (SMP_V8StorageKit#334). <xr:Synonym/> стандартних реквізитів — не вада.
function Get-ExtraFindings($Changed) {
    $attributed = [regex]::new('<([\w:]+)\s[^<>]*(?<!/)>\s*((?:<v8:item>.*?</v8:item>\s*)+)</\1>', 'Singleline')
    $empty = @(
        @{ Regex = [regex]::new('<Synonym\s*/>|<Synonym>\s*</Synonym>'); Text = 'порожній <Synonym/>' }
        @{ Regex = [regex]::new('<v8:content\s*/>|<v8:content></v8:content>'); Text = 'порожній <v8:content/>' }
    )
    foreach ($path in $Changed) {
        if ($path -notlike '*.xml') { continue }
        $text = [System.IO.File]::ReadAllText((Join-Path $RepoRoot $path))
        $hits = @(
            foreach ($m in $attributed.Matches($text)) {
                $langs = @([regex]::Matches($m.Groups[2].Value, '<v8:lang>(\w+)</v8:lang>') | ForEach-Object { $_.Groups[1].Value })
                $missing = @($RequiredLangs | Where-Object { $langs -cnotcontains $_ })
                if ($missing) {
                    @{ Index = $m.Index; Text = "<$($m.Groups[1].Value)> з атрибутами без мов ['$($missing -join "', '")']" }
                }
            }
            foreach ($rule in $empty) {
                foreach ($m in $rule.Regex.Matches($text)) { @{ Index = $m.Index; Text = $rule.Text } }
            }
        )
        foreach ($hit in $hits) {
            [pscustomobject]@{ Path = $path; Line = $text.Substring(0, $hit.Index).Split("`n").Count; Text = $hit.Text }
        }
    }
}

$changed = Get-ChangedFiles
Assert-Languages
$findings = @(
    Get-CopyFindings $changed
    Get-ExtraFindings $changed
) | Sort-Object Path, Line
$findings = @($findings)

foreach ($f in $findings) { Write-Output "$($f.Path):$($f.Line): $($f.Text)" }
Write-Output "$Root — змінених файлів: $($changed.Count), знахідок: $($findings.Count)"

if (-not $SelfTest) { exit [int]($findings.Count -gt 0) }

# Самоперевірка: рівно по знахідці на кожну ваду; на файлі без вад і на решті знахідок немає.
$expected = [ordered]@{
    'СинонимБезUk.xml'       = "<Synonym> без мов ['uk']"
    'ПустойСиноним.xml'      = 'порожній <Synonym/>'
    'ЗаголовокСАтрибутом.xml' = "<Title> з атрибутами без мов ['uk']"
    'НСтрБезUk.bsl'          = "НСтр без мов ['uk']"
    'Form.xml'               = 'команда форми ПроверитьКод без заголовка'
    'ФразаВнеНСтр.bsl'       = 'текст поза НСтр:'
}
$failed = $false
foreach ($name in $expected.Keys) {
    $own = @($findings | Where-Object Path -CEQ "$Root/$name")
    if ($own.Count -ne 1 -or -not $own[0].Text.StartsWith($expected[$name], [StringComparison]::Ordinal)) {
        Write-Output "САМОПЕРЕВІРКА: ${name}: чекали одну знахідку «$($expected[$name])», отримано $($own.Count)"
        $failed = $true
    }
}
if (-not $changed.Contains("$Root/БезВад.xml")) {
    Write-Output 'САМОПЕРЕВІРКА: файл без вад БезВад.xml не перевірявся'
    $failed = $true
}
if ($findings.Count -ne $expected.Count) {
    Write-Output "САМОПЕРЕВІРКА: знахідок $($findings.Count), а вад $($expected.Count)"
    $failed = $true
}
if ($failed) { exit 1 }
Write-Output "Самоперевірка пройдена: вад знайдено $($expected.Count)."
exit 0
