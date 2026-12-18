# history.ps1 - ah.ps1 history <item> [-Days N]
# Part of ah.ps1 (dot-sourced into its scope; see the header of ah.ps1). ASCII only.

$id = (Resolve-Item ($Args2 -join ' '))[0]
"$(Name $id) ($id) - local time"
if ($Days -gt [int]$cfg.historyHourlyDays) {
    $d = Get-ChildItem $dayDir -Filter '*.csv' -ErrorAction SilentlyContinue | Select-String -Pattern "^[^,]+,$id," | ForEach-Object { $_.Line.Split(',') }
    if ($d) { 'daily (date min medAvg qtyAvg listingsAvg):'; $d | Select-Object -Last $Days | ForEach-Object { '  {0}  {1,8}  {2,8}  {3,7}  {4,5}' -f $_[0], (Fmt $_[2]), (Fmt $_[3]), $_[4], $_[5] } }
}
$h = (Get-HourlyRows @($id) $Days)[[string]$id]
'hourly (time min p25 med qty listings):'
$h | ForEach-Object { '  {0}  {1,8}  {2,8}  {3,8}  {4,7}  {5,5}' -f (LocalT $_[0]), (Fmt $_[2]), (Fmt $_[3]), (Fmt $_[4]), $_[5], $_[6] }
