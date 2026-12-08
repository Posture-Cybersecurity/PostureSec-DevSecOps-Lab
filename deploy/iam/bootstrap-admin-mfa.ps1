# INC-007 — owner-run bootstrap of the posturesec-admin identity (account 955685857950).
# Run it YOURSELF in your own PowerShell. MFA codes and the secret key stay in your
# session: nothing is printed, logged or committed.
#
#   powershell -ExecutionPolicy Bypass -File deploy\iam\bootstrap-admin-mfa.ps1
#
# Uses the root profile ONE last time (posturesec-deployer) to:
#   1. create + enable the virtual MFA device "posturesec-admin" (QR shown, then deleted)
#   2. create one access key for posturesec-admin and store it in profile posturesec-admin
#   3. prove the path: posturesec-tf (role + MFA) must return the deployer role ARN
# Idempotent guards: stops if the user already has an MFA device or an access key.
$ErrorActionPreference = 'Stop'
$Root    = 'posturesec-deployer'
$Account = '955685857950'
$User    = 'posturesec-admin'
$Serial  = "arn:aws:iam::${Account}:mfa/$User"
$env:AWS_PAGER = ''

function Invoke-Aws { & aws @args; if ($LASTEXITCODE -ne 0) { throw "aws $($args[0..1] -join ' ') failed" } }

$acct = Invoke-Aws sts get-caller-identity --profile $Root --query Account --output text
if ($acct -ne $Account) { throw "Profile $Root is account $acct, expected $Account" }

if (Invoke-Aws iam list-mfa-devices --user-name $User --profile $Root --query 'MFADevices[0].SerialNumber' --output text | Where-Object { $_ -ne 'None' }) {
    Write-Host "$User already has an MFA device; skipping enrolment."
} else {
    $png = Join-Path $env:TEMP "posturesec-admin-mfa-$([guid]::NewGuid()).png"
    try {
        Invoke-Aws iam create-virtual-mfa-device --virtual-mfa-device-name $User --outfile $png --bootstrap-method QRCodePNG --profile $Root --query VirtualMFADevice.SerialNumber --output text | Out-Null
        Start-Process $png
        Write-Host "Scan the QR code with your authenticator app, then enter two CONSECUTIVE codes."
        $c1 = Read-Host 'Code 1'
        $c2 = Read-Host 'Code 2 (wait for the next one)'
        Invoke-Aws iam enable-mfa-device --user-name $User --serial-number $Serial --authentication-code1 $c1 --authentication-code2 $c2 --profile $Root
        Write-Host "MFA enabled: $Serial"
    } catch {
        # leave no unassigned device behind if enrolment failed
        & aws iam delete-virtual-mfa-device --serial-number $Serial --profile $Root   # no 2>$null: PS 5.1 would turn stderr into a terminating error here
        throw
    } finally {
        Remove-Variable c1, c2 -ErrorAction SilentlyContinue
        if (Test-Path $png) { Remove-Item $png -Force }   # the QR encodes the MFA seed
    }
}

$keys = Invoke-Aws iam list-access-keys --user-name $User --profile $Root --query 'length(AccessKeyMetadata)' --output text
if ([int]$keys -gt 0) {
    Write-Host "$User already has an access key; not creating another. Configure it with: aws configure --profile $User"
} else {
    $k = Invoke-Aws iam create-access-key --user-name $User --profile $Root --output json | ConvertFrom-Json
    & aws configure set aws_access_key_id     $k.AccessKey.AccessKeyId     --profile $User
    & aws configure set aws_secret_access_key $k.AccessKey.SecretAccessKey --profile $User
    Remove-Variable k
    Write-Host "Access key stored in profile $User (not displayed)."
}

Write-Host "`nProving the path: assume posturesec-tf-deployer-lab with MFA (enter a fresh code)."
$arn = Invoke-Aws sts get-caller-identity --profile posturesec-tf --query Arn --output text
if ($arn -notmatch ":assumed-role/posturesec-tf-deployer-lab/") { throw "Unexpected identity: $arn" }
Write-Host "OK: $arn"
Write-Host "Session cached for 1h. Tell Claude 'bootstrap done'. Root keys are NOT removed by this script."
