# What somebody shares on a computer whose account has no password is open to a room at once, as on a network at home:
# there is no password that anybody could type. Where the account has one ($Open is false), Windows asks for it and
# nothing is loosened. What was set before comes back when the last room is off.
$ErrorActionPreference = 'SilentlyContinue'; $ProgressPreference = 'SilentlyContinue'
$note = 'HKLM:\SOFTWARE\ByteConnect'
$lsa = 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa'
$server = 'HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters'
$print = 'HKLM:\SYSTEM\CurrentControlSet\Control\Print'
# Finding other computers, and sharing. Without them Windows asks as soon as somebody opens the network folder.
$groups = '@FirewallAPI.dll,-32752', '@FirewallAPI.dll,-28502'
$firewall = New-Object -ComObject HNetCfg.FwPolicy2; $private = 2
$guest = Get-LocalUser | Where-Object { $_.SID.Value -like 'S-1-5-21-*-501' } | Select-Object -First 1

function Get-Value($path, $name) { (Get-ItemProperty $path -Name $name).$name }
function Set-Value($path, $name, $value) {
  if ($null -eq $value) { Remove-ItemProperty $path -Name $name } else { Set-ItemProperty $path -Name $name -Value $value -Type DWord }
}
# Whether guests are kept out from the network. There is no other command for it.
function Edit-Right($allow) {
  # A name that nobody can guess: whoever puts a file there first could give himself rights.
  $file = Join-Path $env:TEMP "bc-right-$([guid]::NewGuid().ToString('N'))"
  secedit /export /cfg "$file.inf" /areas USER_RIGHTS /quiet | Out-Null
  $line = Get-Content "$file.inf" | Where-Object { $_ -like 'SeDenyNetworkLogonRight*' }
  $who = @(("$line" -replace '^[^=]*=', '') -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
  $names = @("*$($guest.SID.Value)", $guest.Name, '*S-1-5-32-546')
  $was = [bool]($who | Where-Object { $_ -in $names })
  if ($null -ne $allow) {
    $now = if ($allow) { @($who | Where-Object { $_ -notin $names }) } elseif ($was) { $who } else { $who + "*$($guest.SID.Value)" }
    if (($now -join ',') -ne ($who -join ',')) {
      "[Unicode]`r`nUnicode=yes`r`n[Version]`r`nsignature=`"`$CHICAGO`$`"`r`nRevision=1`r`n[Privilege Rights]`r`nSeDenyNetworkLogonRight = $($now -join ',')" | Out-File "$file.inf" -Encoding Unicode
      secedit /configure /db "$file.sdb" /cfg "$file.inf" /areas USER_RIGHTS /quiet | Out-Null
    }
  }
  Remove-Item "$file.*" -Force
  $was
}
# The part of printing that refuses guests. Only where a printer is shared.
function Set-Printing($value) {
  if ("$(Get-Value $print RpcAuthnLevelPrivacyEnabled)" -eq "$value") { return }
  Set-Value $print RpcAuthnLevelPrivacyEnabled $value
  Restart-Service Spooler -Force
}

# This computer lets guests in. orceguest takes everybody as a guest: else somebody whose account has the same name
# as the one here gets an error, because Windows takes no empty password over the network.
function Open-Server($old) {
  Enable-LocalUser $guest
  Edit-Right $true | Out-Null
  Set-Value $lsa forceguest 1
  Set-Value $lsa everyoneincludesanonymous 1
  Set-Value $server restrictnullsessaccess 0
  Set-SmbServerConfiguration -RequireSecuritySignature $false -Force
  if ($old.printer) { Set-Printing 0 }
}
function Close-Server($old) {
  if (-not $old.guest) { Disable-LocalUser $guest }
  if ($old.denied) { Edit-Right $false | Out-Null }
  Set-Value $lsa forceguest $old.force
  Set-Value $lsa everyoneincludesanonymous $old.everyone
  Set-Value $server restrictnullsessaccess $old.null
  Set-SmbServerConfiguration -RequireSecuritySignature $old.signs -Force
  if ($old.printer) { Set-Printing $old.privacy }
}

$before = Get-Value $note Sharing
if ($On) {
  $printer = [bool](Get-ChildItem "$print\Printers" | Where-Object { $_.GetValue('Share Name') })
  if (-not $before) {
    $s = Get-SmbServerConfiguration; $c = Get-SmbClientConfiguration
    $old = @{
      guest = $guest.Enabled; denied = Edit-Right $null; everyone = Get-Value $lsa everyoneincludesanonymous; force = Get-Value $lsa forceguest; null = Get-Value $server restrictnullsessaccess
      signs = $s.RequireSecuritySignature; asks = $c.RequireSecuritySignature; guests = $c.EnableInsecureGuestLogons
      printer = $printer; privacy = Get-Value $print RpcAuthnLevelPrivacyEnabled
      closed = @($groups | Where-Object { -not $firewall.IsRuleGroupEnabled($private, $_) })
    }
    New-Item $note -Force | Out-Null
    Set-ItemProperty $note -Name Sharing -Value ($old | ConvertTo-Json -Compress)
  }
  $old = Get-Value $note Sharing | ConvertFrom-Json
  # Written by a version that did not touch this one.
  if (-not $old.PSObject.Properties['force']) {
    $old | Add-Member force (Get-Value $lsa forceguest)
    Set-ItemProperty $note -Name Sharing -Value ($old | ConvertTo-Json -Compress)
  }
  if ($Open) { Open-Server $old } else { Close-Server $old }
  # So that this computer gets into the ones without a password.
  Set-SmbClientConfiguration -RequireSecuritySignature $false -EnableInsecureGuestLogons $true -Force
  # For private networks only, such as a room. In a public network nothing opens.
  foreach ($g in $groups) { if (-not $firewall.IsRuleGroupEnabled($private, $g)) { $firewall.EnableRuleGroup($private, $g, $true) } }
  # So that the computers of the room show up in the network folder and auto-setup works on Private networks.
  Get-Service LanmanServer, fdPHost, FDResPub, SSDPSRV, NcdAutoSetup | Where-Object { $_.Status -ne 'Running' } | Start-Service
  # Windows takes a new network for a public one, and needs a moment to notice it.
  for ($i = 0; $i -lt 12; $i++) {
    $room = Get-NetConnectionProfile -InterfaceAlias ByteConnectLAN
    if ($room) {
      if ($room.NetworkCategory -ne 'Private') { $room | Set-NetConnectionProfile -NetworkCategory Private }
      $prof = Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\NetworkList\Profiles' | Where-Object { (Get-ItemProperty $_.PSPath -Name ProfileName).ProfileName -eq $room.Name } | Select-Object -First 1
      if ($prof) {
        $ncd = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\NcdAutoSetup\NetworkSetting\$($prof.PSChildName)"
        New-Item $ncd -Force | Out-Null
        Set-Value $ncd AutoSetup 1
      }
      break
    }
    Start-Sleep 1
  }
} elseif ($before) {
  $old = $before | ConvertFrom-Json
  Close-Server $old
  Set-SmbClientConfiguration -RequireSecuritySignature $old.asks -EnableInsecureGuestLogons $old.guests -Force
  foreach ($g in @($old.closed)) { if ($g) { $firewall.EnableRuleGroup($private, $g, $false) } }
  Remove-ItemProperty $note -Name Sharing
}
