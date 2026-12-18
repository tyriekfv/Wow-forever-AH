# find.ps1 - ah.ps1 find <text>
# Part of ah.ps1 (dot-sourced into its scope; see the header of ah.ps1). ASCII only.

$q = ($Args2 -join ' '); if (-not $q) { throw 'Usage: ah.ps1 find <text>' }
$idx = Get-Index; if ($idx.Count -eq 0) { throw 'No item index - run: ah.ps1 index' }
$hits = @($idx.Keys | Where-Object { $idx[$_].n -like "*$q*" })
$rows = foreach ($id in $hits) { $m = Get-Mkt $id; $e = $idx[$id]
    [pscustomobject]@{ id = [int]$id; name = $e.n; class = "$($e.c)/$($e.s)"; min = if ($m) { Fmt $m.min } else { '-' }; qty = if ($m) { $m.q } else { 0 }; listings = if ($m) { $m.n } else { 0 } } }
"$($hits.Count) matches (listed first, by qty):"
$rows | Sort-Object @{ e = { $_.qty }; Descending = $true }, name | Select-Object -First $Top | Out-Rows
