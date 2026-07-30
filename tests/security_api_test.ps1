param(
  [string]$BaseUrl = "http://127.0.0.1:18122",
  [string]$AdminUser = "securityadmin",
  [string]$AdminPassword = $env:LLSVN_TEST_ADMIN_PASSWORD
)

$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($AdminPassword)) {
  throw "请通过 -AdminPassword 或 LLSVN_TEST_ADMIN_PASSWORD 提供隔离测试管理员密码。"
}

function Assert-True {
  param([string]$Name, [bool]$Value)
  if (-not $Value) {
    throw "[FAIL] $Name"
  }
  Write-Host "[PASS] $Name"
}

function Invoke-TestRequest {
  param(
    [string]$Method,
    [string]$Path,
    [Microsoft.PowerShell.Commands.WebRequestSession]$Session,
    $Body = $null,
    [string]$CsrfToken = ""
  )

  $Request = @{
    Uri = "$BaseUrl$Path"
    Method = $Method
    UseBasicParsing = $true
    SkipHttpErrorCheck = $true
  }
  if ($null -ne $Session) {
    $Request.WebSession = $Session
  }
  if ($null -ne $Body) {
    $Request.ContentType = "application/json; charset=utf-8"
    $Request.Body = $Body | ConvertTo-Json -Depth 100 -Compress
  }
  if ($CsrfToken -ne "") {
    $Request.Headers = @{ "X-CSRF-Token" = $CsrfToken }
  }
  Invoke-WebRequest @Request
}

function Assert-Status {
  param([string]$Name, $Response, [int]$Expected)
  Assert-True $Name ([int]$Response.StatusCode -eq $Expected)
}

function Assert-NoPasswordHash {
  param([string]$Name, [string]$Text)
  <# 检查所有平台与 Apache 历史/当前哈希前缀，不把“已脱敏”文字误报为秘密。 #>
  $Pattern = '\{SHA\}|\$apr1\$|\$llsvn[12]\$|\$2[aby]\$'
  Assert-True $Name ($Text -notmatch $Pattern)
}

<# 公开健康检查同时验证版本和浏览器安全响应头。 #>
$Health = Invoke-TestRequest -Method GET -Path "/api/health"
Assert-Status "健康检查返回 200" $Health 200
$HealthJson = $Health.Content | ConvertFrom-Json
Assert-True "健康检查报告 v1.2.2" ($HealthJson.data.version -eq "v1.2.2")
Assert-True "nosniff 响应头有效" ([string]$Health.Headers["X-Content-Type-Options"] -eq "nosniff")
Assert-True "DENY 防嵌套响应头有效" ([string]$Health.Headers["X-Frame-Options"] -eq "DENY")

<# 登录后只在 HttpOnly Cookie 中保存 Session，响应体仅返回独立 CSRF。 #>
$SuperSession = [Microsoft.PowerShell.Commands.WebRequestSession]::new()
$Login = Invoke-TestRequest -Method POST -Path "/api/login" -Session $SuperSession -Body @{
  username = $AdminUser
  password = $AdminPassword
}
Assert-Status "超级管理员登录成功" $Login 200
$LoginJson = $Login.Content | ConvertFrom-Json
$SuperCsrf = [string]$LoginJson.data.csrfToken
$SetCookie = [string]$Login.Headers["Set-Cookie"]
Assert-True "登录 Cookie 含 HttpOnly" ($SetCookie -match 'HttpOnly')
Assert-True "登录 Cookie 使用 SameSite=Strict" ($SetCookie -match 'SameSite=Strict')
Assert-True "CSRF 令牌为 256 位十六进制值" ($SuperCsrf -match '^[0-9a-f]{64}$')

<# 即使把真实 Session 值放进 URL，也不能恢复旧版 token 登录旁路。 #>
$CookieValue = $SuperSession.Cookies.GetCookies([uri]$BaseUrl)["LLSVN_SESSION"].Value
$UrlToken = Invoke-TestRequest -Method GET -Path "/api/me?token=$CookieValue"
Assert-Status "URL token 不再认证" $UrlToken 401

$NoCsrf = Invoke-TestRequest -Method POST -Path "/api/logout" -Session $SuperSession
Assert-Status "Cookie 写请求缺少 CSRF 时拒绝" $NoCsrf 403

$HookDisabled = Invoke-TestRequest -Method POST -Path "/api/repos/hooks/save" `
  -Session $SuperSession -CsrfToken $SuperCsrf -Body @{
    repoId = 0
    hook = "pre-commit"
    content = "#!/bin/sh`nexit 0`n"
  }
Assert-Status "原始 Hook 编辑默认关闭" $HookDisabled 403

<# 仓库登记必须是 repo_root/仓库标识，不能保存任意绝对路径。 #>
$OutsideRepo = Join-Path ([System.IO.Path]::GetTempPath()) "llsvn-outside-repo"
$RepoEscape = Invoke-TestRequest -Method POST -Path "/api/repos" `
  -Session $SuperSession -CsrfToken $SuperCsrf -Body @{
    repoKey = "escape-repo"
    displayName = "越界仓库"
    repoPath = $OutsideRepo
    description = "安全回归"
  }
Assert-Status "越界仓库路径被拒绝" $RepoEscape 500
Assert-True "越界响应说明直属目录约束" ($RepoEscape.Content -match '直属子目录|路径越界')

<# 恢复源必须来自 repo_backup_dir 的直属有效 hotcopy。 #>
$BackupEscape = Invoke-TestRequest -Method POST -Path "/api/repos/restore-backup" `
  -Session $SuperSession -CsrfToken $SuperCsrf -Body @{
    repoKey = "restore-repo"
    displayName = "恢复测试"
    backupPath = $env:WINDIR
  }
Assert-Status "任意本机备份源被拒绝" $BackupEscape 500
Assert-True "备份响应说明直属目录约束" ($BackupEscape.Content -match '直属子目录|路径越界')

<# 通过超级管理员迁移接口复制当前强哈希，只为构造低权限回归账号。
   导出本身含秘密，所以必须是 POST + CSRF + super，测试不打印其内容。 #>
$Export = Invoke-TestRequest -Method POST -Path "/api/migration/export" `
  -Session $SuperSession -CsrfToken $SuperCsrf
Assert-Status "超级管理员可安全导出迁移数据" $Export 200
$Payload = ($Export.Content | ConvertFrom-Json).data
$AdminRecord = @($Payload.data.users)[0]
$NowText = (Get-Date).ToString("yyyy-MM-ddTHH:mm:ss")
$AuditorRecord = [pscustomobject]@{
  id = 91001
  username = "security-auditor"
  displayName = "安全审计员"
  email = ""
  status = "enabled"
  role = "auditor"
  passwordHash = $AdminRecord.passwordHash
  apachePassword = "!"
  createdAt = $NowText
  updatedAt = $NowText
  lastLoginAt = ""
}
$RepoAdminRecord = [pscustomobject]@{
  id = 91002
  username = "security-repo-admin"
  displayName = "仓库管理员"
  email = ""
  status = "enabled"
  role = "repo_admin"
  passwordHash = $AdminRecord.passwordHash
  apachePassword = "!"
  createdAt = $NowText
  updatedAt = $NowText
  lastLoginAt = ""
}
$Payload.data.users = @($Payload.data.users) + @($AuditorRecord, $RepoAdminRecord)
$Import = Invoke-TestRequest -Method POST -Path "/api/migration/import" `
  -Session $SuperSession -CsrfToken $SuperCsrf -Body @{
    payload = $Payload
    replace = $true
  }
Assert-Status "安全测试账号导入成功" $Import 200

<# auditor 只能读取脱敏管理视图，不能导出迁移秘密。 #>
$AuditorSession = [Microsoft.PowerShell.Commands.WebRequestSession]::new()
$AuditorLogin = Invoke-TestRequest -Method POST -Path "/api/login" -Session $AuditorSession -Body @{
  username = "security-auditor"
  password = $AdminPassword
}
Assert-Status "审计员登录成功" $AuditorLogin 200
$AuditorCsrf = [string](($AuditorLogin.Content | ConvertFrom-Json).data.csrfToken)
$AuditorUsers = Invoke-TestRequest -Method GET -Path "/api/users" -Session $AuditorSession
Assert-Status "审计员可读取用户摘要" $AuditorUsers 200
Assert-NoPasswordHash "用户摘要不泄露密码哈希" $AuditorUsers.Content
$AuditorPreview = Invoke-TestRequest -Method GET -Path "/api/permissions/preview" -Session $AuditorSession
Assert-Status "审计员可读取脱敏权限预览" $AuditorPreview 200
Assert-NoPasswordHash "权限预览不泄露 passwd 哈希" $AuditorPreview.Content
$AuditorExport = Invoke-TestRequest -Method POST -Path "/api/migration/export" `
  -Session $AuditorSession -CsrfToken $AuditorCsrf
Assert-Status "审计员不能导出迁移秘密" $AuditorExport 403

<# repo_admin 也不能读取原始 Hook 或迁移数据。 #>
$RepoAdminSession = [Microsoft.PowerShell.Commands.WebRequestSession]::new()
$RepoAdminLogin = Invoke-TestRequest -Method POST -Path "/api/login" -Session $RepoAdminSession -Body @{
  username = "security-repo-admin"
  password = $AdminPassword
}
Assert-Status "仓库管理员登录成功" $RepoAdminLogin 200
$RepoAdminCsrf = [string](($RepoAdminLogin.Content | ConvertFrom-Json).data.csrfToken)
$RepoAdminHook = Invoke-TestRequest -Method GET -Path "/api/repos/hooks/content?repoId=0&hook=pre-commit" `
  -Session $RepoAdminSession
Assert-Status "仓库管理员不能读取原始 Hook" $RepoAdminHook 403
$RepoAdminExport = Invoke-TestRequest -Method POST -Path "/api/migration/export" `
  -Session $RepoAdminSession -CsrfToken $RepoAdminCsrf
Assert-Status "仓库管理员不能导出迁移秘密" $RepoAdminExport 403

Write-Host "[PASS] security_api_test"
