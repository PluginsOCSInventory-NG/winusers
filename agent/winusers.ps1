# Function to escape XML special characters
function ConvertTo-EscapedXml {
	param([string]$text)
	if ([string]::IsNullOrEmpty($text)) { return "" }
	return [System.Security.SecurityElement]::Escape($text)
}

# Function to get Admin user status
function Get-AdminUser {
	param([string]$username, [array]$adminGroup)
	if ($null -eq $adminGroup) {
		$adminGroup = Get-LocalGroupMember -SID "S-1-5-32-544" -ErrorAction SilentlyContinue
	}
	$userType = "Local"
	
	foreach ($admin in $adminGroup) {
		$name = $admin.name -split "\\"
		if ($name[1] -eq $username) {
			$userType = "Admin"
			break
		}
	}
	
	return $userType
}

# Function to get user folder size
function Get-Size
{
	param([string]$pth)
	try {
		if (-not (Test-Path $pth)) { return "{0:n2}" -f 0 }
		$output = robocopy $pth NULL /L /S /XJ /BYTES /NFL /NDL /NJH /R:0 /W:0 2>$null
		# Matches the 3 numeric summary lines (Dirs, Files, Bytes) regardless of OS language
		$summaryLines = @($output | Select-String -Pattern ':\s+(\d+)\s+\d+\s+\d+\s+\d+\s+\d+\s+\d+')
		if ($summaryLines.Count -ge 3) {
			$bytes = [double]$summaryLines[2].Matches[0].Groups[1].Value
			return "{0:n2}" -f ($bytes / 1mb)
		}
		return "{0:n2}" -f 0
	} catch {
		return "{0:n2}" -f 0
	}
}

# Function to check if is an AD user
function Test-AdUser($username) {
	try {
		$null = Get-ADUser -Identity $username
		return "Domain"
	} catch {
		return "Unknown"
	}
}

# Function to retrieve user AD profile entry (SID and LastLogon)
function Get-AdProfileInfo
{
	param([string]$pth, [array]$profileList)
	$info = [PSCustomObject]@{ SID = ""; LastLogon = "" }
	$invariant = [System.Globalization.CultureInfo]::InvariantCulture

	foreach ($entry in $profileList) {
		if ($pth -eq $entry.ProfileImagePath) {
			$info.SID = $entry.PSChildName
			if ($null -ne $entry.LocalProfileLoadTimeHigh -and $null -ne $entry.LocalProfileLoadTimeLow) {
				$fileTime = ([int64]$entry.LocalProfileLoadTimeHigh -shl 32) -bor ([int64]$entry.LocalProfileLoadTimeLow -band 0xFFFFFFFFL)
				if ($fileTime -gt 0) {
					$info.LastLogon = [DateTime]::FromFileTime($fileTime).ToString("MM/dd/yyyy HH:mm:ss", $invariant)
				}
			}
			break
		}
	}

	# Fallback to NTUSER.DAT if registry timestamps are missing
	if ([string]::IsNullOrEmpty($info.LastLogon) -and (Test-Path $pth)) {
		$ntuser = Join-Path $pth "NTUSER.DAT"
		$ntuserItem = Get-Item $ntuser -Force -ErrorAction SilentlyContinue
		if ($null -ne $ntuserItem) {
			$info.LastLogon = $ntuserItem.LastWriteTime.ToString("MM/dd/yyyy HH:mm:ss", $invariant)
		}
	}

	return $info
}

#################################
#          Local User           #
#################################
$xml = ""
$users = Get-LocalUser | Select *
$adminGroup = @(Get-LocalGroupMember -SID "S-1-5-32-544" -ErrorAction SilentlyContinue)
$pathUsers = "C:\Users"
$allUsers = @()

$msWindow = [int64](New-TimeSpan -Days 15).TotalMilliseconds
$xPath = "*[System[(EventID=4624) and TimeCreated[timediff(@SystemTime) <= $msWindow]] and EventData[Data[@Name='LogonType']='2' or Data[@Name='LogonType']='7' or Data[@Name='LogonType']='10']]"
$logEvents = Get-WinEvent -LogName Security -FilterXPath $xPath -ErrorAction SilentlyContinue

# Count logon events per user
$logonStats = @{}
foreach ($ev in $logEvents) {
	if ($ev.Properties.Count -ge 19) {
		$targetUser = [string]$ev.Properties[5].Value
		$logonType = [int]$ev.Properties[8].Value
		if (-not $logonStats.ContainsKey($targetUser)) {
			$logonStats[$targetUser] = @{ LocalCount = 0; RemoteCount = 0; IpRemote = "" }
		}
		if ($logonType -eq 2 -or $logonType -eq 7) {
			$logonStats[$targetUser].LocalCount++
		} elseif ($logonType -eq 10) {
			$logonStats[$targetUser].RemoteCount++
			$logonStats[$targetUser].IpRemote = [string]$ev.Properties[18].Value
		}
	}
}

foreach ($user in $users) {
	if ($null -ne $user.Name) {
	
		$userType = Get-AdminUser -username $user.Name -adminGroup $adminGroup
		$path = Join-Path $pathUsers $user.Name
		if (Test-Path $path) {
			$folderCreated = (Get-Item $path).CreationTime.ToString("yyyy-MM-dd HH:mm:ss")
		} else {
			$folderCreated = $null  # Folder not found
		}
		$folderSize = Get-Size $path
		if ($user.Enabled) { $userStatus = "Enabled" } else { $userStatus = "Disabled" }
		if ($userType -eq "Local") { $userType = $user.PrincipalSource }

		$numberConnexion = 0
		$numberRemoteConnexion = 0
		$ipRemote = ""

		if ($logonStats.ContainsKey($user.Name)) {
			$numberConnexion = $logonStats[$user.Name].LocalCount
			$numberRemoteConnexion = $logonStats[$user.Name].RemoteCount
			$ipRemote = $logonStats[$user.Name].IpRemote
		}

		$xml += "<WINUSERS>`n"
		$xml += "<NAME>"+ (ConvertTo-EscapedXml $user.Name) +"</NAME>`n"
		$xml += "<TYPE>"+ $userType +"</TYPE>`n"
		$xml += "<CREATED>" + $folderCreated + "</CREATED>`n"
		$xml += "<SIZE>"+ $folderSize +"</SIZE>`n"
		$xml += "<LASTLOGON>"+ $user.LastLogon +"</LASTLOGON>`n"
		$xml += "<DESCRIPTION>"+ (ConvertTo-EscapedXml $user.Description) +"</DESCRIPTION>`n"
		$xml += "<STATUS>"+ $userStatus +"</STATUS>`n"
		$xml += "<USERMAYCHANGEPWD>"+ $user.UserMayChangePassword +"</USERMAYCHANGEPWD>`n"
		$xml += "<PASSWORDEXPIRES>"+ $user.PasswordExpires +"</PASSWORDEXPIRES>`n"
		$xml += "<SID>"+ $user.SID +"</SID>`n"
		$xml += "<USERCONNECTION>"+ $numberConnexion +"</USERCONNECTION>`n"
		$xml += "<NUMBERREMOTECONNECTION>"+ $numberRemoteConnexion +"</NUMBERREMOTECONNECTION>`n"
		$xml += "<IPREMOTE>"+ $ipRemote +"</IPREMOTE>`n"
		$xml += "</WINUSERS>`n"

		$allUsers += $user.Name
	}
}

#################################
#            AD User            #
#################################
# Get computer account type connection
$Dsregcmd = New-Object PSObject ; Dsregcmd /status | Where {$_ -match ' : '} | ForEach { $Item = $_.Trim() -split '\s:\s'; $Dsregcmd | Add-Member -MemberType NoteProperty -Name $($Item[0] -replace '[:\s]','') -Value $Item[1] -EA SilentlyContinue }

$profileListPath = @("Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\*")
$profileList = Get-ItemProperty -Path $profileListPath -ErrorAction Ignore | Select ProfileImagePath, PSChildName, LocalProfileLoadTimeHigh, LocalProfileLoadTimeLow

$tmp = Get-ChildItem -Path $pathUsers -Directory | Select "Name"
[System.Collections.ArrayList]$usersFolder = @($tmp.Name)

while ($usersFolder -contains "Public") {
	$usersFolder.Remove("Public")
}

$usersAd = $usersFolder | Where-Object {$allUsers -notcontains $_}
$hasAdCmdlet = [bool](Get-Command Get-ADUser -ErrorAction SilentlyContinue)

foreach ($userAd in $usersAd) {
	$path = Join-Path $pathUsers $userAd

	if (Test-Path $path) {
		$folderCreated = (Get-Item $path).CreationTime.ToString("yyyy-MM-dd HH:mm:ss")
	} else {
		$folderCreated = $null  # Folder not found
	}

	$adInfo = Get-AdProfileInfo $path $profileList
	$type = ""
	$folderSize = "{0:n2}" -f 0

	if ($Dsregcmd.DomainJoined -eq "YES") {
		if ($hasAdCmdlet) {
			$type = Test-AdUser -username $userAd
		} else {
			$type = "Domain"
		}
		$folderSize = Get-Size $path
	} elseif ($Dsregcmd.AzureAdJoined -eq "YES") {
		$type = "AzureAD"
		$folderSize = Get-Size $path
	}
	
	$xml += "<WINUSERS>`n"
	$xml += "<NAME>"+ (ConvertTo-EscapedXml $userAd) +"</NAME>`n"
	$xml += "<TYPE>"+ $type +"</TYPE>`n"
	$xml += "<CREATED>" + $folderCreated + "</CREATED>`n"
	$xml += "<SIZE>"+ $folderSize +"</SIZE>`n"
	$xml += "<LASTLOGON>"+ $adInfo.LastLogon +"</LASTLOGON>`n"
	$xml += "<SID>"+ $adInfo.SID +"</SID>`n"
	$xml += "</WINUSERS>`n"
}

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::WriteLine($xml)
