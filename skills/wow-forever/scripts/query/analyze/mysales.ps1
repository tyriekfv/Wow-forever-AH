# mysales.ps1 - -MySales / -Journal: own AH activity logged by CraftAdvisor.
# Part of analyze.ps1: one function, the data comes in the context $ctx (see the header of analyze.ps1). ASCII only.

# -Journal = the events one by one instead of the per-item summary.
function Show-MySales($ctx, [int]$Days = 30, [int]$Top = 25, [bool]$Journal) {
    # own AH activity logged by CraftAdvisor:
    #   mySales = auction mails seen in the mailbox (sold / bought / expired / cancelled) - the source for sales
    #   ahLog   = live actions (posted / cancelled / bought / buyout / mailMoney / mailItem)
    $cut = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $Days * 86400
    $ev = New-Object System.Collections.Generic.List[object]
    foreach ($src in 'mySales', 'ahLog') { if (-not $ctx.db[$src]) { continue }
        foreach ($e in $ctx.db[$src].Values) { if ([double]$e['t'] -lt $cut) { continue }
            $item = if ($e['item']) { $e['item'] } elseif ($e['id']) { Name $ctx ([int]$e['id']) } else { '?' }
            $ev.Add([pscustomobject]@{ src = $src; t = [double]$e['t']; kind = [string]$e['kind']; item = $item; qty = $(if ($e['qty']) { [double]$e['qty'] } else { 1.0 })
                price = $(if ($null -ne $e['price']) { [double]$e['price'] } else { $null }); net = $e['net']; deposit = $e['deposit']; ok = $e['ok']
                char = (([string]$e['char']) -split '-')[0]; sender = $e['from']; subject = $e['subject'] }) } }
    if ($ev.Count -eq 0) { "Nothing logged in the last $Days days. CraftAdvisor 1.2+ logs AH actions live and reads auction mails when you open a mailbox; /reload or logout writes them to disk."; return }
    if ($Journal) {
        "== AH journal, last $Days days, newest first (top $Top). mail:* = auction mails (time ~ arrival), others = your actions (time exact)"
        $ev | Sort-Object t -Descending | Select-Object -First $Top | ForEach-Object { $x = $_
            $notes = @()
            if ($null -ne $x.net) { $notes += "net $(Fmt ([double]$x.net))" }
            if ($x.deposit) { $notes += "deposit $(Fmt ([double]$x.deposit))" }
            if ($x.sender -and $x.kind -like 'mail*') { $notes += "from $($x.sender)" }
            if ($x.src -eq 'ahLog' -and ($x.kind -eq 'posted' -or $x.kind -eq 'cancelled') -and -not $x.ok) { $notes += 'unconfirmed' }
            [pscustomobject][ordered]@{ time = LocalT $_.t; char = $_.char; what = $(if ($_.src -eq 'mySales') { "mail:$($_.kind)" } else { $_.kind })
                item = $(if ($_.kind -eq 'mailMoney') { "$($_.subject)" } else { $_.item }); qty = $(if ($_.kind -eq 'mailMoney') { '' } else { $_.qty })
                total = Fmt $_.price; unit = $(if ($_.price -and $_.qty -gt 0 -and $_.kind -ne 'mailMoney') { Fmt ($_.price / $_.qty) } else { '' })
                note = ($notes -join ', ') } } | Out-Rows
        return
    }
    "== My AH activity, last $Days days ($($ev.Count) events)"
    $sum = { param($g, $src, $kind, $field) ($g | Where-Object { $_.src -eq $src -and $_.kind -eq $kind } | ForEach-Object { $_.$field } | Measure-Object -Sum).Sum }
    $ev | Where-Object { $_.kind -notin 'mailMoney', 'mailItem' } | Group-Object item | ForEach-Object { $g = $_.Group
        $sq = & $sum $g 'mySales' 'sold' 'qty'; $sg = & $sum $g 'mySales' 'sold' 'price'; $sn = (& $sum $g 'mySales' 'sold' 'net')
        $bq = (& $sum $g 'ahLog' 'bought' 'qty') + (& $sum $g 'ahLog' 'buyout' 'qty'); $bs = (& $sum $g 'ahLog' 'bought' 'price') + (& $sum $g 'ahLog' 'buyout' 'price')
        if (-not $bq) { $bq = & $sum $g 'mySales' 'bought' 'qty'; $bs = & $sum $g 'mySales' 'bought' 'price' }   # older data: mail invoices only
        $lastSold = ($g | Where-Object { $_.src -eq 'mySales' -and $_.kind -eq 'sold' } | Measure-Object t -Maximum).Maximum
        [pscustomobject][ordered]@{ item = $_.Name; posted = [int](& $sum $g 'ahLog' 'posted' 'qty'); sold = [int]$sq
            'avg/unit' = $(if ($sq) { Fmt ($sg / $sq) } else { '' }); net = $(if ($sq) { Fmt $sn } else { '' })
            expired = [int](& $sum $g 'mySales' 'expired' 'qty'); cancelled = [int][Math]::Max((& $sum $g 'ahLog' 'cancelled' 'qty'), (& $sum $g 'mySales' 'cancelled' 'qty'))
            bought = [int]$bq; spent = $(if ($bq) { Fmt $bs } else { '' }); deposits = $(if (($d = & $sum $g 'ahLog' 'posted' 'deposit')) { Fmt $d } else { '' })
            'last sold' = $(if ($lastSold) { LocalT $lastSold } else { '' }) } } |
        Sort-Object @{ e = { $_.sold + $_.posted + $_.bought }; Descending = $true } | Out-Rows
    $mm = @($ev | Where-Object { $_.kind -eq 'mailMoney' }); $mi = @($ev | Where-Object { $_.kind -eq 'mailItem' })
    if ($mm -or $mi) { "  Taken from mail: $(Fmt (($mm | Measure-Object price -Sum).Sum)) gold in $($mm.Count) mail(s), $($mi.Count) item stack(s)  (-Journal for details)" }
    "  (sold/expired from auction mails; posted/cancelled/bought from live actions; avg/unit = price before the 5% cut; net = gold received)"
}
