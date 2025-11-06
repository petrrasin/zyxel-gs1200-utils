<#
.SYNOPSIS
    Extracts VLAN configuration from a lowend network switch Zyxel GS1200-8 via WebUI interface and returns structured JSON.

.DESCRIPTION
    The script logs into the switch's web interface, downloads VLAN data from a JS file,
    parses PVIDs and VLAN membership (tagged/untagged/non-member), and returns JSON with details.
    Supports various switch models (use -ReverseBits for MSB=port1).

.PARAMETER SwitchAddress
    IP address or hostnmae of the switch (mandatory).

.PARAMETER Target
    Name of the stored credential in CredentialManager (mandatory).

.PARAMETER DataPath
    Path to the JS file on the switch (default: '/VLAN_1Q_List_data.js' for Zyxel).

.PARAMETER ReverseBits
    Switch: If the switch model uses MSB=port1 (default: LSB=port1).

.PARAMETER SaveRaw
    Switch: Saves the raw JS response to a file for debugging.

.PARAMETER TimeoutSec
    Timeout for HTTP requests (default: 10s).

.PARAMETER RawOut
    Name of the raw output file (default: 'vlan_data.js').

.EXAMPLE
    .\Fetch-Vlan-Config.ps1 -SwitchAddress 192.168.1.2 -Target "MySwitchCred"

.NOTES
    - Requirements: PowerShell 5.1+, CredentialManager module (Install-Module CredentialManager).
    - Switch Model: Tested on Zyxel GS1200-8
    - Output: JSON with {Switch, Ports, PVIDs, VLANs[]}.

.AUTHOR
    petr.rasin@gmail.com - Version 1.3 (2025-11-05)
#>

#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$SwitchAddress,

    [Parameter(Mandatory = $true)]
    [String]$Target,

    [string]$DataPath = '/VLAN_1Q_List_data.js',

    [int]$TimeoutSec = 10,

    # If your model uses MSB=port1, set -ReverseBits. Default: LSB=port1.
    [switch]$ReverseBits,

    # Save raw JS response (for troubleshooting)
    [switch]$SaveRaw,
    [string]$RawOut = 'vlan_data.js'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-Info($msg) { Write-Information "[INFO]  $msg" }
function Write-Warn($msg) { Write-Warning"[WARNING]  $msg" }
function Write-Fail($msg) { throw "[ERROR] $msg" }

# -----------------------------
# Credential handling
# -----------------------------
try {
    Import-Module -Name CredentialManager -ErrorAction Stop
}
catch {
    Write-Fail "Module 'CredentialManager' is required. Install-Module CredentialManager"
}

$cred = Get-StoredCredential -Target $Target
if (-not $cred) { Write-Fail "Stored credential not found (Target='$Target')." }


# -----------------------------
# Password obfuscation helpers
# -----------------------------
function Convert-CodeToChar {
    param([int]$Code)
    return [char]$Code
}
function Convert-CharToCode {
    param([char]$Char)
    return [int][char]$Char
}
function Get-RandomChar {
    $chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789'.ToCharArray()
    return ($chars | Get-Random)
}
function Protect-AdminPassword {
    param([PSCredential]$Credential)

    if ($Credential -is [System.Management.Automation.PSCredential]) {
        $Plain = $Credential.GetNetworkCredential().Password
    }
    else {
        $Plain = $Credential.Password
    }
    if ([string]::IsNullOrWhiteSpace($Plain)) {
        Write-Fail 'Empty password retrieved from Credential Manager.'
    }

    $len = $Plain.Length
    $out = New-Object System.Collections.Generic.List[char]
    for ($i = 0; $i -lt $len; $i++) {
        $ch = $Plain[$i]
        $charCode = Convert-CharToCode -Char $ch
        $newCharCode = $charCode - $len
        if ($newCharCode -lt 0) { $newCharCode += 256 }
        $newChar = Convert-CodeToChar -Code $newCharCode
        $out.Add((Get-RandomChar))
        $out.Add($newChar)
    }
    $out.Add((Get-RandomChar))
    return -join $out
}

# -----------------------------
# HTTP helpers
# -----------------------------
function Connect-Switch {
    param([string]$IP, [PSCredential]$Credential, [int]$TimeoutSec)
    $enc = Protect-AdminPassword -Credential $Credential
    $body = @{ password = $enc }
    $session = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $loginUri = "http://$IP/login.cgi"
    Invoke-WebRequest -Uri $loginUri -Method Post -Body $body `
        -ContentType 'application/x-www-form-urlencoded' `
        -WebSession $session -TimeoutSec $TimeoutSec | Out-Null

    # validate token cookie
    $cookies = $session.Cookies.GetCookies("http://$IP")
    $token = $cookies | Where-Object { $_.Name -eq 'token' -and $_.Value -match '^[A-Za-z0-9]{16}$' }
    if (-not $token) { Write-Fail "Login seems unsuccessful (missing valid 'token' cookie)." }
    return $session
}
function Disconnect-Switch {
    param([string]$IP, [Microsoft.PowerShell.Commands.WebRequestSession]$Session, [int]$TimeoutSec)
    try {
        Invoke-WebRequest -Uri "http://$IP/logout.html" -WebSession $Session -TimeoutSec $TimeoutSec | Out-Null
    }
    catch {
        Write-Warn "Logout failed (continuing): $($_.Exception.Message)"
    }
}
function Get-Vlan {
    param([string]$IP, [string]$Path, [Microsoft.PowerShell.Commands.WebRequestSession]$Session, [switch]$SaveRaw, [string]$RawOut, [int]$TimeoutSec)
    $uri = "http://$IP$Path"
    $content = (Invoke-WebRequest -Uri $uri -WebSession $Session -TimeoutSec $TimeoutSec).Content
    if ($SaveRaw) {
        $content | Out-File -FilePath $RawOut -Encoding UTF8 -Force
    }
    return $content
}

# -----------------------------
# Parsing helpers
# -----------------------------
function Get-PortsFromMask {
    param(
        [string]$Hex,
        [int]$PortCount,
        [bool]$Reverse = $false
    )
    # Is valid hex value
    if (-not [regex]::IsMatch($Hex, '^0x[0-9A-Fa-f]+$')) {
        Write-Fail "Invalid hex mask: '$Hex'. Expected format: 0x[0-9A-Fa-f]+"
    }
    try {
        $mask = [Convert]::ToInt64($Hex, 16)
    }
    catch {
        Write-Fail "Failed to parse hex mask '$Hex': $($_.Exception.Message)"
    }
    if ($mask -ge [Math]::Pow(2, $PortCount)) {
        Write-Warn "Mask '$Hex' exceeds $PortCount bits - truncating."
    }
    $ports = @()
    for ($i = 0; $i -lt $PortCount; $i++) {
        $bitIndex = if ($Reverse) { ($PortCount - 1 - $i) } else { $i }
        if ( ($mask -band (1L -shl $bitIndex)) -ne 0 ) {
            $ports += ($i + 1)
        }
    }
    return $ports
}

function Get-VlanParsed {
    param([string]$Js)
    $result = [ordered]@{}

    if ($Js -match 'port_nums\s*=\s*(\d+)\s*;') {
        $result.PortCount = [int]$matches[1]
    }

    if ($Js -match 'pvids\s*=\s*\[([^\]]*)\]') {
        $nums = $matches[1] -split '\s*,\s*' |
        ForEach-Object { ($_ -replace '[^\d]', '').Trim() } |
        Where-Object { $_ -ne '' } |
        ForEach-Object {
            $num = 0
            if ([int]::TryParse($_, [ref]$num)) { $num } else { $null }
        } |
        Where-Object { $_ -ne $null }  # Only valid
        $result.PvidsArray = $nums
    }

    # qvlans = [ ['VID','0xMember','0xTag'], ... ]
    $rows = @()
    $m = [regex]::Matches($Js, '\[\s*''?(\d+)''?\s*,\s*''?0x([0-9A-Fa-f]+)''?\s*,\s*''?0x([0-9A-Fa-f]+)''?\s*\]')
    foreach ($r in $m) {
        $rows += [PSCustomObject]@{
            Vlan   = [int]$r.Groups[1].Value
            Member = '0x' + $r.Groups[2].Value
            Tag    = '0x' + $r.Groups[3].Value
        }
    }

    if ($rows.Count -eq 0) {
        Write-Warn 'No VLAN rows found.'
    }

    $result.QVlans = $rows
    return $result
}

# -----------------------------
# Main
# -----------------------------
Write-Info "Logging in to $SwitchAddress ..."
$session = Connect-Switch -IP $SwitchAddress -Credential $cred  -TimeoutSec $TimeoutSec

try {
    Write-Info "Downloading $DataPath ..."
    $js = Get-Vlan -IP $SwitchAddress -Path $DataPath -Session $session -SaveRaw $SaveRaw -RawOut $RawOut -TimeoutSec $TimeoutSec

    if (-not $js -or ($js -notmatch 'qvlans')) {
        Write-Fail "Downloaded content does not contain 'qvlans' (login failed or wrong path '$DataPath')."
    }

    $parsed = Get-VlanParsed -Js $js

    $portCount = if ($parsed.Contains('PortCount') -and $parsed.PortCount) { $parsed.PortCount }
    elseif ($parsed.Contains('PvidsArray') -and $parsed.PvidsArray) { $parsed.PvidsArray.Count }
    else { Write-Fail "Invalid or missing 'port_nums' or 'pvids'."; 0 }
    if ($portCount -le 0) { Write-Fail "Invalid port count: $portCount" }

    # Build PVIDs map (P1..Pn) and keep it ordered
    $pvidsOrdered = [ordered]@{}
    for ($i = 1; $i -le $portCount; $i++) {
        $pvidsOrdered["P$i"] = $parsed.PvidsArray[$i - 1]
    }

    # Build VLANs list (Member/Tag masks -> memberPorts/tagPorts; untag = member - tag)
    $vlanList = @()
    foreach ($v in $parsed.QVlans) {
        $memberPorts = Get-PortsFromMask -Hex $v.Member -PortCount $portCount -Reverse:$ReverseBits.IsPresent
        $tagPorts = Get-PortsFromMask -Hex $v.Tag    -PortCount $portCount -Reverse:$ReverseBits.IsPresent

        $portsState = @{}
        for ($p = 1; $p -le $portCount; $p++) {
            if ($memberPorts -contains $p) {
                if ($tagPorts -contains $p) {
                    $portsState["P$p"] = 'tag'
                }
                else {
                    $portsState["P$p"] = 'untag'
                }
            }
            else {
                $portsState["P$p"] = 'non-member'
            }
        }

        # sort P1..Pn ASC
        $sortedPortsState = [ordered]@{}
        foreach ($key in ($portsState.Keys | Sort-Object { [int]($_ -replace '\D', '') })) {
            $sortedPortsState[$key] = $portsState[$key]
        }

        $vlanList += [PSCustomObject]@{
            Vlan  = $v.Vlan
            Ports = $sortedPortsState
        }
    }

    # Final result
    $result = [PSCustomObject]@{
        Switch = $SwitchAddress
        Ports  = $portCount
        PVIDs  = $pvidsOrdered
        VLANs  = $vlanList
    }

    $result | ConvertTo-Json -Depth 6
}
finally {
    Disconnect-Switch -IP $SwitchAddress -Session $session -TimeoutSec $TimeoutSec
}

