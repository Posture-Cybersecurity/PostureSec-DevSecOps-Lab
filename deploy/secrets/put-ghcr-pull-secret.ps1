# INC-007 — OWNER-RUN: store the GHCR image-PULL credential in posture/dev/ghcr.
#
#   Set-Location C:\Users\user\Documents\Organization\POSTURE\DevSecOps-Training\STUDENT-WORK\PostureSec-inc007-secrets-wt
#   powershell -ExecutionPolicy Bypass -File deploy\secrets\put-ghcr-pull-secret.ps1
#
# The script exists only on branch warroom/inc-007-secrets-manager-eks-integration (this
# worktree), not in the main PostureSec-DevSecOps-Lab checkout. See runbook §5.4.
#
# Use a NEW classic PAT with ONLY the read:packages scope (ideally owned by a bot
# account with read access to the org packages). Never the previously exposed token,
# never a token with repo/workflow/write:packages scope. CI keeps publishing with its
# own GITHUB_TOKEN; this credential can only pull.
# The token is read as a SecureString, written to an owner-only temp file, passed to
# the AWS CLI as file://, and the file is deleted. Nothing is echoed.
param(
    [string]$AwsProfile = 'posturesec-deployer',
    [string]$SecretId = 'posture/dev/ghcr'
)
$ErrorActionPreference = 'Stop'
$env:AWS_PAGER = ''

$acct = & aws sts get-caller-identity --profile $AwsProfile --query Account --output text
if ($acct -ne '955685857950') { throw "Profile $AwsProfile is account $acct, expected 955685857950" }

$user = Read-Host 'GitHub username that owns the read:packages token'
$sec  = Read-Host 'read:packages token (input hidden)' -AsSecureString
$bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
$tmp  = [IO.Path]::Combine($env:TEMP, "inc007-ghcr-$([guid]::NewGuid()).json")
try {
    $token = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    $json  = @{ username = $user; token = $token } | ConvertTo-Json -Compress
    [IO.File]::WriteAllText($tmp, $json)
    # owner-only ACL on the temp file
    icacls $tmp /inheritance:r /grant:r "$($env:USERNAME):(R,W,D)" | Out-Null
    & aws secretsmanager put-secret-value --secret-id $SecretId --secret-string "file://$tmp" --profile $AwsProfile --region us-east-1 --query VersionStages --output text
    if ($LASTEXITCODE -ne 0) { throw 'put-secret-value failed' }
    Write-Host "$SecretId updated (value not displayed). Force ESO to refresh:"
    Write-Host '  kubectl --context inc007-posturesec-eks annotate externalsecret ghcr-secret -n posturesec force-sync=$(Get-Date -UFormat %s) --overwrite'
} finally {
    if (Test-Path $tmp) { Remove-Item $tmp -Force }
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    Remove-Variable token, json, sec -ErrorAction SilentlyContinue
}
