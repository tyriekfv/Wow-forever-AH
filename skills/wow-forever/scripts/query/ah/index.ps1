# index.ps1 - Update-Index: adds names CraftAdvisor saw in game to items.json.
# items.json itself (names, class, vendor prices, required level from the Blizzard API) comes from the cloud
# collector via data\sync.ps1, which runs this after every new items.json. No network calls.
# Part of ah.ps1 (dot-sourced into its scope; see the header of ah.ps1). ASCII only.

function Update-Index {
    $idx = Get-Index
    $need = New-Object System.Collections.Generic.HashSet[int]
    foreach ($p in (Get-Latest).items.PSObject.Properties) { [void]$need.Add([int]$p.Name) }
    $ca = Find-CraftAdvisorFile $cfg.wowPath
    if ($ca) { foreach ($m in [regex]::Matches([IO.File]::ReadAllText($ca.FullName), '\[(\d+)\] = \{')) { [void]$need.Add([int]$m.Groups[1].Value) } }
    # names CraftAdvisor saw in game (own market scan names + Auctionator item names); src = game
    $added = 0
    if ($ca) {
        foreach ($m in [regex]::Matches([IO.File]::ReadAllText($ca.FullName), '\[(\d+)\] = \{([^{}]*)\}')) {
            $nm = [regex]::Match($m.Groups[2].Value, '\["name"\] = "([^"]+)"'); if (-not $nm.Success) { continue }
            $k = $m.Groups[1].Value; $cur = $idx[$k]
            if ($cur -and $cur.n) { continue }
            $vs = [regex]::Match($m.Groups[2].Value, '\["vendorSell"\] = (\d+)')
            $idx[$k] = [ordered]@{ n = $nm.Groups[1].Value; sell = if ($vs.Success) { [int]$vs.Groups[1].Value } else { $null }; src = 'game' }
            $added++
        }
    }
    $left = @($need | Where-Object { $e = $idx[[string]$_]; -not $e -or -not $e.n })
    if ($added) { $idx | ConvertTo-Json -Depth 3 -Compress | Set-Content $indexPath -Encoding UTF8 }
    Write-Output "index: $($idx.Count) known, named $added from game data; $($left.Count) still unknown (new Forever items - names appear after an in-game 'Scan market')"
}
