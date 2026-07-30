unit u_initializer;

{$mode objfpc}{$H+}
{$codepage UTF8}

interface

uses
  Classes, SysUtils, Process, fpjson, jsonparser, IniFiles,
  {$IFDEF UNIX}
  BaseUnix,
  {$ENDIF}
  u_common, u_config, u_crypto, u_command;

type
  { 初始化器使用明确的异常类型，让 HTTP 层可以区分非法参数、权限策略和任务冲突。 }
  EInitializerValidation = class(Exception);
  EInitializerForbidden = class(Exception);
  EInitializerConflict = class(Exception);

  { TSystemInitializer 负责新服务器环境检测、安装脚本生成和受控执行。
    所有脚本参数先经过枚举、路径、端口和账号格式校验，接口不接受任意命令。 }
  TSystemInitializer = class
  private
    FConfig: TAppConfig;
    FProcess: TProcess;
    FPreviewId: string;
    FPreviewScriptPath: string;
    FPreviewScript: string;
    FPreviewOptionsJson: string;
    FTaskPlanId: string;
    FTaskStatus: string;
    FTaskStartedAt: string;
    FTaskFinishedAt: string;
    FTaskLogPath: string;
    FTaskStatusPath: string;
    FTaskExitCode: Integer;

    function DetectPlatformCode(out ADistroId, ADistroName, AVersion,
      APackageManager: string): string;
    function NormalizeOptions(AOptions: TJSONObject): TJSONObject;
    function BuildLinuxScript(AOptions: TJSONObject): string;
    function BuildWindowsScript(AOptions: TJSONObject): string;
    function BuildWarnings(AOptions: TJSONObject): TJSONArray;
    function BuildRecommendedConfig(AOptions: TJSONObject): TJSONObject;
    function LoadPreviewOptions: TJSONObject;
    function ReadLogTail(out ATruncated: Boolean): string;
    procedure UpdateProcessState;
    procedure ResetPreviewFiles(const AExtension: string);
  public
    constructor Create(AConfig: TAppConfig);
    destructor Destroy; override;

    function DetectEnvironment: TJSONObject;
    function BuildPreview(AOptions: TJSONObject): TJSONObject;
    function StartInstall(const APlanId: string): TJSONObject;
    function GetStatus: TJSONObject;
    function ApplyRecommendedConfig(const APlanId: string): TJSONObject;
  end;

implementation

function LinesAsLf(ALines: TStrings): string;
var
  I: Integer;
begin
  { Bash 脚本即使在 Windows 开发机生成，也必须固定使用 LF，避免上传 Linux 后出现 ^M。 }
  Result := '';
  for I := 0 to ALines.Count - 1 do
    Result := Result + ALines[I] + #10;
end;

function BashQuote(const AValue: string): string;
var
  I: Integer;
begin
  { 使用单引号包裹 Bash 参数，值中的单引号按标准方式拆分重组。 }
  Result := #39;
  for I := 1 to Length(AValue) do
  begin
    if AValue[I] = #39 then
      Result := Result + #39 + '"' + #39 + '"' + #39
    else
      Result := Result + AValue[I];
  end;
  Result := Result + #39;
end;

function PowerShellQuote(const AValue: string): string;
var
  I: Integer;
begin
  { PowerShell 单引号字符串通过连续两个单引号表示一个字面单引号。 }
  Result := #39;
  for I := 1 to Length(AValue) do
  begin
    if AValue[I] = #39 then
      Result := Result + #39 + #39
    else
      Result := Result + AValue[I];
  end;
  Result := Result + #39;
end;

function StripIniQuotes(const AValue: string): string;
begin
  Result := Trim(AValue);
  if (Length(Result) >= 2) and
     (((Result[1] = '"') and (Result[Length(Result)] = '"')) or
      ((Result[1] = #39) and (Result[Length(Result)] = #39))) then
    Result := Copy(Result, 2, Length(Result) - 2);
end;

function IsAllowedEnum(const AValue: string; const AValues: array of string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := Low(AValues) to High(AValues) do
    if AValue = AValues[I] then
      Exit(True);
end;

function HasParentPathSegment(const APath: string): Boolean;
var
  Normalized: string;
begin
  Normalized := StringReplace(APath, '\', '/', [rfReplaceAll]);
  Result := (Normalized = '..') or (Pos('/../', Normalized) > 0) or
    (Copy(Normalized, 1, 3) = '../') or
    (Copy(Normalized, Length(Normalized) - 2, 3) = '/..');
end;

function IsSafeLinuxPath(const APath: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if (Length(APath) < 2) or (Length(APath) > 512) or (APath[1] <> '/') or
     HasParentPathSegment(APath) then
    Exit;
  for I := 1 to Length(APath) do
    if not (APath[I] in ['a'..'z', 'A'..'Z', '0'..'9', '/', '.', '_', '-']) then
      Exit;
  Result := True;
end;

function IsSafeWindowsPath(const APath: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if (Length(APath) < 3) or (Length(APath) > 512) or
     not (APath[1] in ['a'..'z', 'A'..'Z']) or (APath[2] <> ':') or
     not (APath[3] in ['\', '/']) or HasParentPathSegment(APath) then
    Exit;
  for I := 1 to Length(APath) do
    if not (APath[I] in ['a'..'z', 'A'..'Z', '0'..'9', '\', '/', ':',
      ' ', '.', '_', '-', '(', ')']) then
      Exit;
  Result := True;
end;

function IsSafeHostName(const AValue: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if (Length(AValue) < 1) or (Length(AValue) > 253) or
     (AValue[1] in ['.', '-']) or
     (AValue[Length(AValue)] in ['.', '-']) then
    Exit;
  for I := 1 to Length(AValue) do
    if not (AValue[I] in ['a'..'z', 'A'..'Z', '0'..'9', '.', '-']) then
      Exit;
  Result := True;
end;

function IsIpv4Address(const AValue: string): Boolean;
var
  Parts: TStringList;
  I, NumberValue: Integer;
begin
  Result := False;
  Parts := TStringList.Create;
  try
    Parts.StrictDelimiter := True;
    Parts.Delimiter := '.';
    Parts.DelimitedText := AValue;
    if Parts.Count <> 4 then
      Exit;
    for I := 0 to Parts.Count - 1 do
    begin
      if (Parts[I] = '') or not TryStrToInt(Parts[I], NumberValue) or
         (NumberValue < 0) or (NumberValue > 255) then
        Exit;
    end;
    Result := True;
  finally
    Parts.Free;
  end;
end;

function IsSafeUrlPath(const AValue: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if (Length(AValue) < 2) or (Length(AValue) > 80) or
     (AValue[1] <> '/') or HasParentPathSegment(AValue) then
    Exit;
  for I := 1 to Length(AValue) do
    if not (AValue[I] in ['a'..'z', 'A'..'Z', '0'..'9', '/', '_', '-']) then
      Exit;
  Result := True;
end;

function IsSafeSystemAccount(const AValue: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if (Length(AValue) < 1) or (Length(AValue) > 32) or
     not (AValue[1] in ['a'..'z', 'A'..'Z', '_']) then
    Exit;
  for I := 1 to Length(AValue) do
    if not (AValue[I] in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-']) then
      Exit;
  Result := True;
end;

function CommandStatus(const ACommand: string): TJSONObject;
var
  Path: string;
begin
  Path := ResolveCommand(ACommand);
  Result := TJSONObject.Create;
  Result.Add('exists', Path <> '');
  Result.Add('path', Path);
end;

function PlatformLabel(const APlatform: string): string;
begin
  if APlatform = 'debian' then
    Result := 'Debian / Ubuntu'
  else if APlatform = 'rhel' then
    Result := 'RHEL / CentOS / Rocky / Alma'
  else if APlatform = 'suse' then
    Result := 'openSUSE / SLES'
  else if APlatform = 'windows' then
    Result := 'Windows（实验性）'
  else
    Result := '未知平台';
end;

constructor TSystemInitializer.Create(AConfig: TAppConfig);
begin
  inherited Create;
  FConfig := AConfig;
  FProcess := nil;
  FTaskStatus := 'idle';
  FTaskExitCode := -1;
end;

destructor TSystemInitializer.Destroy;
begin
  { 服务退出时只关闭进程句柄，不主动终止 apt/dnf/rpm 等系统包管理器，
    避免包数据库在中途被破坏。脚本自身仍会继续并写入日志。 }
  FProcess.Free;
  inherited Destroy;
end;

function TSystemInitializer.DetectPlatformCode(out ADistroId, ADistroName,
  AVersion, APackageManager: string): string;
var
  Lines: TStringList;
  I, P: Integer;
  Key, Value, IdLike: string;
begin
  ADistroId := '';
  ADistroName := '';
  AVersion := '';
  APackageManager := '';

  {$IFDEF WINDOWS}
  ADistroId := 'windows';
  ADistroName := 'Microsoft Windows';
  AVersion := GetEnvironmentVariable('OS');
  if CommandExists('choco.exe') then
    APackageManager := 'choco'
  else
    APackageManager := '未检测到 Chocolatey';
  Exit('windows');
  {$ENDIF}

  Result := '';
  IdLike := '';
  Lines := TStringList.Create;
  try
    if FileExists('/etc/os-release') then
      Lines.LoadFromFile('/etc/os-release');
    for I := 0 to Lines.Count - 1 do
    begin
      P := Pos('=', Lines[I]);
      if P <= 1 then
        Continue;
      Key := Trim(Copy(Lines[I], 1, P - 1));
      Value := StripIniQuotes(Copy(Lines[I], P + 1, MaxInt));
      if Key = 'ID' then
        ADistroId := LowerCase(Value)
      else if Key = 'ID_LIKE' then
        IdLike := LowerCase(Value)
      else if Key = 'PRETTY_NAME' then
        ADistroName := Value
      else if Key = 'VERSION_ID' then
        AVersion := Value;
    end;
  finally
    Lines.Free;
  end;

  if (ADistroId = 'debian') or (ADistroId = 'ubuntu') or
     (ADistroId = 'linuxmint') or (Pos('debian', IdLike) > 0) then
  begin
    Result := 'debian';
    APackageManager := 'apt';
  end
  else if (ADistroId = 'rhel') or (ADistroId = 'centos') or
          (ADistroId = 'rocky') or (ADistroId = 'almalinux') or
          (ADistroId = 'fedora') or (Pos('rhel', IdLike) > 0) or
          (Pos('fedora', IdLike) > 0) then
  begin
    Result := 'rhel';
    if CommandExists('dnf') then
      APackageManager := 'dnf'
    else
      APackageManager := 'yum';
  end
  else if (ADistroId = 'opensuse') or (ADistroId = 'opensuse-leap') or
          (ADistroId = 'sles') or (Pos('suse', IdLike) > 0) then
  begin
    Result := 'suse';
    APackageManager := 'zypper';
  end;
end;

function TSystemInitializer.DetectEnvironment: TJSONObject;
var
  DistroId, DistroName, DistroVersion, PackageManager, Platform: string;
  Commands, Current, SupportItem: TJSONObject;
  Supported: TJSONArray;
begin
  Platform := DetectPlatformCode(DistroId, DistroName, DistroVersion, PackageManager);
  Result := TJSONObject.Create;
  {$IFDEF WINDOWS}
  Result.Add('compiledTarget', 'windows');
  Result.Add('privilegeKnown', False);
  Result.Add('isAdministrator', False);
  Result.Add('privilegeMessage', '执行 PowerShell 脚本时检查管理员权限');
  {$ELSE}
  Result.Add('compiledTarget', 'linux');
  Result.Add('privilegeKnown', True);
  Result.Add('isAdministrator', fpGetEUID = 0);
  if fpGetEUID = 0 then
    Result.Add('privilegeMessage', '当前服务进程为 root')
  else
    Result.Add('privilegeMessage', '当前服务进程不是 root，只能生成脚本');
  {$ENDIF}
  Result.Add('distroId', DistroId);
  Result.Add('distroName', DistroName);
  Result.Add('distroVersion', DistroVersion);
  Result.Add('suggestedPlatform', Platform);
  Result.Add('packageManager', PackageManager);
  Result.Add('executionEnabled', FConfig.InitializerEnableExecute);
  Result.Add('scriptDir', FConfig.InitializerScriptDir);

  Commands := TJSONObject.Create;
  Commands.Add('svn', CommandStatus('svn'));
  Commands.Add('svnadmin', CommandStatus('svnadmin'));
  Commands.Add('svnserve', CommandStatus('svnserve'));
  Commands.Add('apache', CommandStatus('apache2ctl'));
  Commands.Add('httpd', CommandStatus('httpd'));
  Commands.Add('openssl', CommandStatus('openssl'));
  Commands.Add('systemctl', CommandStatus('systemctl'));
  Result.Add('commands', Commands);

  Current := TJSONObject.Create;
  Current.Add('repoRoot', FConfig.RepoRoot);
  Current.Add('authzPath', FConfig.AuthzOutputPath);
  Current.Add('passwdPath', FConfig.PasswdOutputPath);
  Current.Add('publicBaseUrl', FConfig.SvnPublicBaseUrl);
  Result.Add('currentConfig', Current);

  Supported := TJSONArray.Create;
  SupportItem := TJSONObject.Create;
  SupportItem.Add('code', 'debian');
  SupportItem.Add('label', PlatformLabel('debian'));
  SupportItem.Add('maturity', 'supported');
  Supported.Add(SupportItem);
  SupportItem := TJSONObject.Create;
  SupportItem.Add('code', 'rhel');
  SupportItem.Add('label', PlatformLabel('rhel'));
  SupportItem.Add('maturity', 'supported');
  Supported.Add(SupportItem);
  SupportItem := TJSONObject.Create;
  SupportItem.Add('code', 'suse');
  SupportItem.Add('label', PlatformLabel('suse'));
  SupportItem.Add('maturity', 'supported');
  Supported.Add(SupportItem);
  SupportItem := TJSONObject.Create;
  SupportItem.Add('code', 'windows');
  SupportItem.Add('label', PlatformLabel('windows'));
  SupportItem.Add('maturity', 'experimental');
  Supported.Add(SupportItem);
  Result.Add('supportedPlatforms', Supported);
end;

function TSystemInitializer.NormalizeOptions(AOptions: TJSONObject): TJSONObject;
var
  Platform, DetectedPlatform, DistroId, DistroName, DistroVersion,
  PackageManager, Mode, ProtocolName, CertificateMode, RepoRoot,
  AuthzPath, PasswdPath, ServerName, UrlPath, InitialRepo,
  ServiceUser, ServiceGroup, CertificatePath, PrivateKeyPath,
  SvnservePasswdPath: string;
  ApachePort, SvnservePort: Integer;
  IsWindows: Boolean;
begin
  DetectedPlatform := DetectPlatformCode(DistroId, DistroName,
    DistroVersion, PackageManager);
  Platform := LowerCase(JsonGetStr(AOptions, 'platform', 'auto'));
  if Platform = 'auto' then
    Platform := DetectedPlatform;
  if not IsAllowedEnum(Platform, ['debian', 'rhel', 'suse', 'windows']) then
    raise EInitializerValidation.Create('无法自动识别操作系统，请手工选择受支持的平台。');

  Mode := LowerCase(JsonGetStr(AOptions, 'deploymentMode', 'apache_http'));
  if not IsAllowedEnum(Mode, ['tools_only', 'svnserve', 'apache_http']) then
    raise EInitializerValidation.Create('部署模式不在允许范围内。');
  if (Platform = 'windows') and (Mode = 'apache_http') then
    raise EInitializerValidation.Create('Windows 的 Apache 自动配置尚未进入稳定支持范围，请选择 SVN 工具或 svnserve。');

  IsWindows := Platform = 'windows';
  ProtocolName := LowerCase(JsonGetStr(AOptions, 'httpProtocol', 'https'));
  if not IsAllowedEnum(ProtocolName, ['http', 'https']) then
    raise EInitializerValidation.Create('HTTP 协议只能选择 http 或 https。');
  CertificateMode := LowerCase(JsonGetStr(AOptions, 'certificateMode', 'self_signed'));
  if not IsAllowedEnum(CertificateMode, ['none', 'self_signed', 'existing']) then
    raise EInitializerValidation.Create('证书模式不在允许范围内。');
  if (Mode <> 'apache_http') or (ProtocolName = 'http') then
    CertificateMode := 'none';

  if IsWindows then
    RepoRoot := JsonGetStr(AOptions, 'repoRoot', 'C:\SVN')
  else
    RepoRoot := JsonGetStr(AOptions, 'repoRoot', '/var/svn');
  RepoRoot := ExcludeTrailingPathDelimiter(Trim(RepoRoot));
  if IsWindows then
  begin
    if not IsSafeWindowsPath(RepoRoot) then
      raise EInitializerValidation.Create('Windows 仓库根目录必须是安全的绝对路径。');
  end
  else if not IsSafeLinuxPath(RepoRoot) then
    raise EInitializerValidation.Create('Linux 仓库根目录必须是仅含字母、数字、/、点、下划线或连字符的绝对路径。');

  InitialRepo := Trim(JsonGetStr(AOptions, 'initialRepoName', 'repository'));
  if not IsSafeKey(InitialRepo, 1, 64) then
    raise EInitializerValidation.Create('初始仓库名只能包含字母、数字、点、下划线和连字符。');

  ServerName := Trim(JsonGetStr(AOptions, 'serverName', 'svn.example.com'));
  if ((Mode = 'apache_http') or (Mode = 'svnserve')) and
     not IsSafeHostName(ServerName) then
    raise EInitializerValidation.Create('服务器名称格式不正确，当前版本支持域名、主机名或 IPv4 地址。');

  UrlPath := Trim(JsonGetStr(AOptions, 'apacheUrlPath', '/svn'));
  if (Mode = 'apache_http') and not IsSafeUrlPath(UrlPath) then
    raise EInitializerValidation.Create('Apache URL 路径必须以 / 开头，且只能包含字母、数字、/、下划线和连字符。');
  if (Length(UrlPath) > 1) and (UrlPath[Length(UrlPath)] = '/') then
    Delete(UrlPath, Length(UrlPath), 1);

  ApachePort := JsonGetInt(AOptions, 'apachePort', 443);
  SvnservePort := JsonGetInt(AOptions, 'svnservePort', 3690);
  if (ApachePort < 1) or (ApachePort > 65535) or
     (SvnservePort < 1) or (SvnservePort > 65535) then
    raise EInitializerValidation.Create('服务端口必须在 1 到 65535 之间。');

  if IsWindows then
  begin
    AuthzPath := JsonGetStr(AOptions, 'authzPath', 'C:\ProgramData\LiangliangSVN\authz');
    PasswdPath := JsonGetStr(AOptions, 'passwdPath', 'C:\ProgramData\LiangliangSVN\passwd');
    SvnservePasswdPath := JsonGetStr(AOptions, 'svnservePasswdPath',
      'C:\ProgramData\LiangliangSVN\svnserve-passwd');
    if not IsSafeWindowsPath(AuthzPath) or not IsSafeWindowsPath(PasswdPath) or
       not IsSafeWindowsPath(SvnservePasswdPath) then
      raise EInitializerValidation.Create('Windows 认证文件必须使用安全的绝对路径。');
  end
  else
  begin
    AuthzPath := JsonGetStr(AOptions, 'authzPath', '/etc/liangliangsvn/authz');
    PasswdPath := JsonGetStr(AOptions, 'passwdPath', '/etc/liangliangsvn/passwd');
    SvnservePasswdPath := JsonGetStr(AOptions, 'svnservePasswdPath',
      '/etc/liangliangsvn/svnserve-passwd');
    if not IsSafeLinuxPath(AuthzPath) or not IsSafeLinuxPath(PasswdPath) or
       not IsSafeLinuxPath(SvnservePasswdPath) then
      raise EInitializerValidation.Create('Linux 认证文件必须使用安全的绝对路径。');
  end;

  if Mode = 'tools_only' then
  begin
    ServiceUser := JsonGetStr(AOptions, 'serviceUser', 'root');
    ServiceGroup := JsonGetStr(AOptions, 'serviceGroup', 'root');
  end
  else if Mode = 'apache_http' then
  begin
    if Platform = 'debian' then
    begin
      ServiceUser := JsonGetStr(AOptions, 'serviceUser', 'www-data');
      ServiceGroup := JsonGetStr(AOptions, 'serviceGroup', 'www-data');
    end
    else if Platform = 'suse' then
    begin
      ServiceUser := JsonGetStr(AOptions, 'serviceUser', 'wwwrun');
      ServiceGroup := JsonGetStr(AOptions, 'serviceGroup', 'www');
    end
    else
    begin
      ServiceUser := JsonGetStr(AOptions, 'serviceUser', 'apache');
      ServiceGroup := JsonGetStr(AOptions, 'serviceGroup', 'apache');
    end;
  end
  else
  begin
    ServiceUser := JsonGetStr(AOptions, 'serviceUser', 'svn');
    ServiceGroup := JsonGetStr(AOptions, 'serviceGroup', 'svn');
  end;
  if (not IsWindows) and
     (not IsSafeSystemAccount(ServiceUser) or not IsSafeSystemAccount(ServiceGroup)) then
    raise EInitializerValidation.Create('服务用户和用户组名称格式不正确。');

  CertificatePath := Trim(JsonGetStr(AOptions, 'certificatePath',
    '/etc/liangliangsvn/tls/server.crt'));
  PrivateKeyPath := Trim(JsonGetStr(AOptions, 'privateKeyPath',
    '/etc/liangliangsvn/tls/server.key'));
  if (Mode = 'apache_http') and (ProtocolName = 'https') then
  begin
    if not IsSafeLinuxPath(CertificatePath) or not IsSafeLinuxPath(PrivateKeyPath) then
      raise EInitializerValidation.Create('证书和私钥必须使用安全的 Linux 绝对路径。');
    if CertificatePath = PrivateKeyPath then
      raise EInitializerValidation.Create('证书文件和私钥文件不能使用同一路径。');
  end;

  Result := TJSONObject.Create;
  Result.Add('platform', Platform);
  Result.Add('platformLabel', PlatformLabel(Platform));
  Result.Add('deploymentMode', Mode);
  Result.Add('httpProtocol', ProtocolName);
  Result.Add('certificateMode', CertificateMode);
  Result.Add('repoRoot', RepoRoot);
  Result.Add('createInitialRepo', JsonGetBool(AOptions, 'createInitialRepo', True));
  Result.Add('initialRepoName', InitialRepo);
  Result.Add('serverName', ServerName);
  Result.Add('apacheUrlPath', UrlPath);
  Result.Add('apachePort', ApachePort);
  Result.Add('svnservePort', SvnservePort);
  Result.Add('authzPath', AuthzPath);
  Result.Add('passwdPath', PasswdPath);
  Result.Add('svnservePasswdPath', SvnservePasswdPath);
  Result.Add('createAuthFiles', JsonGetBool(AOptions, 'createAuthFiles', True));
  Result.Add('serviceUser', ServiceUser);
  Result.Add('serviceGroup', ServiceGroup);
  Result.Add('createServiceUser', JsonGetBool(AOptions, 'createServiceUser', Mode = 'svnserve'));
  Result.Add('openFirewall', JsonGetBool(AOptions, 'openFirewall', True));
  Result.Add('configureSelinux', JsonGetBool(AOptions, 'configureSelinux', Platform = 'rhel'));
  Result.Add('enableService', JsonGetBool(AOptions, 'enableService', True));
  Result.Add('startService', JsonGetBool(AOptions, 'startService', True));
  Result.Add('updatePackageIndex', JsonGetBool(AOptions, 'updatePackageIndex', True));
  Result.Add('certificatePath', CertificatePath);
  Result.Add('privateKeyPath', PrivateKeyPath);
end;

procedure AddScriptHeader(ALines: TStrings; const ALogPath, AStatusPath: string);
begin
  ALines.Add('#!/usr/bin/env bash');
  ALines.Add('set -Eeuo pipefail');
  ALines.Add('umask 027');
  ALines.Add('');
  ALines.Add('# 本脚本由 LiangliangSVN 系统初始化页面生成。');
  ALines.Add('# 参数已在服务端校验；执行前仍应在页面中完整审阅。');
  ALines.Add('LOG_FILE=' + BashQuote(ALogPath));
  ALines.Add('STATUS_FILE=' + BashQuote(AStatusPath));
  ALines.Add('mkdir -p "$(dirname "$LOG_FILE")" "$(dirname "$STATUS_FILE")"');
  ALines.Add(': > "$LOG_FILE"');
  ALines.Add('exec >>"$LOG_FILE" 2>&1');
  ALines.Add('finish() {');
  ALines.Add('  code=$?');
  ALines.Add('  trap - EXIT');
  ALines.Add('  if [ "$code" -eq 0 ]; then');
  ALines.Add('    printf ''succeeded\n'' > "$STATUS_FILE"');
  ALines.Add('  else');
  ALines.Add('    printf ''failed:%s\n'' "$code" > "$STATUS_FILE"');
  ALines.Add('  fi');
  ALines.Add('  exit "$code"');
  ALines.Add('}');
  ALines.Add('trap finish EXIT');
  ALines.Add('printf ''running\n'' > "$STATUS_FILE"');
  ALines.Add('if [ "${EUID:-$(id -u)}" -ne 0 ]; then');
  ALines.Add('  echo "错误：系统环境安装必须以 root 身份执行。" >&2');
  ALines.Add('  exit 1');
  ALines.Add('fi');
  ALines.Add('');
end;

function TSystemInitializer.BuildLinuxScript(AOptions: TJSONObject): string;
var
  Lines: TStringList;
  Platform, Mode, ProtocolName, CertificateMode, RepoRoot, InitialRepo,
  ServiceUser, ServiceGroup, AuthzPath, PasswdPath, ServerName, UrlPath,
  CertificatePath, PrivateKeyPath, SvnservePasswdPath, ApacheService, ApacheConf,
  ApacheCtl, PackageList, Scheme, DefaultPort, SubjectAltName: string;
  ApachePort, SvnservePort: Integer;
  CreateInitialRepo, CreateAuthFiles, CreateServiceUser, OpenFirewall,
  ConfigureSelinux, EnableService, StartService, UpdatePackageIndex: Boolean;
begin
  Platform := JsonGetStr(AOptions, 'platform', '');
  Mode := JsonGetStr(AOptions, 'deploymentMode', '');
  ProtocolName := JsonGetStr(AOptions, 'httpProtocol', 'https');
  CertificateMode := JsonGetStr(AOptions, 'certificateMode', 'none');
  RepoRoot := JsonGetStr(AOptions, 'repoRoot', '/var/svn');
  InitialRepo := JsonGetStr(AOptions, 'initialRepoName', 'repository');
  ServiceUser := JsonGetStr(AOptions, 'serviceUser', 'svn');
  ServiceGroup := JsonGetStr(AOptions, 'serviceGroup', 'svn');
  AuthzPath := JsonGetStr(AOptions, 'authzPath', '/etc/liangliangsvn/authz');
  PasswdPath := JsonGetStr(AOptions, 'passwdPath', '/etc/liangliangsvn/passwd');
  SvnservePasswdPath := JsonGetStr(AOptions, 'svnservePasswdPath',
    '/etc/liangliangsvn/svnserve-passwd');
  ServerName := JsonGetStr(AOptions, 'serverName', 'svn.example.com');
  UrlPath := JsonGetStr(AOptions, 'apacheUrlPath', '/svn');
  CertificatePath := JsonGetStr(AOptions, 'certificatePath', '');
  PrivateKeyPath := JsonGetStr(AOptions, 'privateKeyPath', '');
  ApachePort := JsonGetInt(AOptions, 'apachePort', 443);
  SvnservePort := JsonGetInt(AOptions, 'svnservePort', 3690);
  CreateInitialRepo := JsonGetBool(AOptions, 'createInitialRepo', True);
  CreateAuthFiles := JsonGetBool(AOptions, 'createAuthFiles', True);
  CreateServiceUser := JsonGetBool(AOptions, 'createServiceUser', True);
  OpenFirewall := JsonGetBool(AOptions, 'openFirewall', True);
  ConfigureSelinux := JsonGetBool(AOptions, 'configureSelinux', False);
  EnableService := JsonGetBool(AOptions, 'enableService', True);
  StartService := JsonGetBool(AOptions, 'startService', True);
  UpdatePackageIndex := JsonGetBool(AOptions, 'updatePackageIndex', True);
  if IsIpv4Address(ServerName) then
    SubjectAltName := 'IP:' + ServerName
  else
    SubjectAltName := 'DNS:' + ServerName;

  Lines := TStringList.Create;
  try
    AddScriptHeader(Lines, FTaskLogPath, FTaskStatusPath);
    Lines.Add('REPO_ROOT=' + BashQuote(RepoRoot));
    Lines.Add('INITIAL_REPO=' + BashQuote(InitialRepo));
    Lines.Add('SERVICE_USER=' + BashQuote(ServiceUser));
    Lines.Add('SERVICE_GROUP=' + BashQuote(ServiceGroup));
    Lines.Add('AUTHZ_PATH=' + BashQuote(AuthzPath));
    Lines.Add('PASSWD_PATH=' + BashQuote(PasswdPath));
    Lines.Add('SVNSERVE_PASSWD_PATH=' + BashQuote(SvnservePasswdPath));
    Lines.Add('echo "[1/8] 安装 Subversion 和所选服务组件"');

    if Platform = 'debian' then
    begin
      { 即使不安装 Apache 服务，平台创建/重置 SVN 密码也需要 htpasswd。 }
      PackageList := 'subversion apache2-utils';
      if Mode = 'apache_http' then
        PackageList := PackageList + ' apache2 libapache2-mod-svn';
      if (Mode = 'apache_http') and (ProtocolName = 'https') then
        PackageList := PackageList + ' openssl';
      Lines.Add('export DEBIAN_FRONTEND=noninteractive');
      if UpdatePackageIndex then
        Lines.Add('apt-get update');
      Lines.Add('apt-get install -y ' + PackageList);
    end
    else if Platform = 'rhel' then
    begin
      PackageList := 'subversion httpd-tools';
      if Mode = 'apache_http' then
        PackageList := PackageList + ' httpd mod_dav_svn';
      if (Mode = 'apache_http') and (ProtocolName = 'https') then
        PackageList := PackageList + ' mod_ssl openssl';
      if ConfigureSelinux and (Mode = 'apache_http') then
        PackageList := PackageList + ' policycoreutils-python-utils';
      Lines.Add('PKG_MANAGER="dnf"');
      Lines.Add('command -v dnf >/dev/null 2>&1 || PKG_MANAGER="yum"');
      if UpdatePackageIndex then
        Lines.Add('"$PKG_MANAGER" makecache');
      Lines.Add('"$PKG_MANAGER" install -y ' + PackageList);
    end
    else
    begin
      PackageList := 'subversion apache2-utils';
      if Mode = 'apache_http' then
        PackageList := PackageList + ' apache2 apache2-mod_dav_svn';
      if (Mode = 'apache_http') and (ProtocolName = 'https') then
        PackageList := PackageList + ' openssl';
      if UpdatePackageIndex then
        Lines.Add('zypper --non-interactive refresh');
      Lines.Add('zypper --non-interactive install ' + PackageList);
    end;

    Lines.Add('echo "[2/8] 创建服务账号和仓库根目录"');
    if CreateServiceUser and (Mode = 'svnserve') then
    begin
      Lines.Add('if ! getent group "$SERVICE_GROUP" >/dev/null 2>&1; then');
      Lines.Add('  groupadd --system "$SERVICE_GROUP"');
      Lines.Add('fi');
      Lines.Add('if ! id -u "$SERVICE_USER" >/dev/null 2>&1; then');
      Lines.Add('  NOLOGIN="$(command -v nologin || true)"');
      Lines.Add('  [ -n "$NOLOGIN" ] || NOLOGIN="/sbin/nologin"');
      Lines.Add('  useradd --system --gid "$SERVICE_GROUP" --home-dir "$REPO_ROOT" --shell "$NOLOGIN" "$SERVICE_USER"');
      Lines.Add('fi');
    end;
    Lines.Add('install -d -m 0770 -o "$SERVICE_USER" -g "$SERVICE_GROUP" "$REPO_ROOT"');

    Lines.Add('echo "[3/8] 创建初始 SVN 仓库"');
    if CreateInitialRepo then
    begin
      Lines.Add('REPO_PATH="$REPO_ROOT/$INITIAL_REPO"');
      Lines.Add('if [ -e "$REPO_PATH" ]; then');
      Lines.Add('  if [ ! -f "$REPO_PATH/format" ] || [ ! -d "$REPO_PATH/db" ]; then');
      Lines.Add('    echo "错误：初始仓库路径已存在，但不是有效 SVN 仓库：$REPO_PATH" >&2');
      Lines.Add('    exit 1');
      Lines.Add('  fi');
      Lines.Add('  echo "保留已存在的 SVN 仓库：$REPO_PATH"');
      Lines.Add('else');
      Lines.Add('  svnadmin create "$REPO_PATH"');
      Lines.Add('fi');
      Lines.Add('chown -R "$SERVICE_USER:$SERVICE_GROUP" "$REPO_PATH"');
      Lines.Add('chmod -R ug+rwX,o-rwx "$REPO_PATH"');
    end
    else
      Lines.Add('echo "未选择创建初始仓库。"');

    Lines.Add('echo "[4/8] 准备认证和权限文件"');
    if CreateAuthFiles then
    begin
      Lines.Add('install -d -m 0750 -o root -g "$SERVICE_GROUP" "$(dirname "$AUTHZ_PATH")" "$(dirname "$PASSWD_PATH")" "$(dirname "$SVNSERVE_PASSWD_PATH")"');
      Lines.Add('if [ ! -f "$AUTHZ_PATH" ]; then');
      Lines.Add('  printf ''[/]\n* =\n'' > "$AUTHZ_PATH"');
      Lines.Add('fi');
      if Mode = 'svnserve' then
      begin
        Lines.Add('if [ ! -f "$SVNSERVE_PASSWD_PATH" ]; then');
        Lines.Add('  printf ''[users]\n'' > "$SVNSERVE_PASSWD_PATH"');
        Lines.Add('fi');
        Lines.Add('chown root:"$SERVICE_GROUP" "$AUTHZ_PATH" "$SVNSERVE_PASSWD_PATH"');
        Lines.Add('chmod 0640 "$AUTHZ_PATH" "$SVNSERVE_PASSWD_PATH"');
      end
      else
      begin
        Lines.Add('if [ ! -f "$PASSWD_PATH" ]; then');
        Lines.Add('  : > "$PASSWD_PATH"');
        Lines.Add('fi');
        Lines.Add('chown root:"$SERVICE_GROUP" "$AUTHZ_PATH" "$PASSWD_PATH"');
        Lines.Add('chmod 0640 "$AUTHZ_PATH" "$PASSWD_PATH"');
      end;
    end
    else
      Lines.Add('echo "未选择创建认证文件。"');

    Lines.Add('echo "[5/8] 写入服务配置"');
    if Mode = 'apache_http' then
    begin
      if Platform = 'debian' then
      begin
        ApacheService := 'apache2';
        ApacheConf := '/etc/apache2/sites-available/liangliangsvn-svn.conf';
        ApacheCtl := 'apache2ctl';
      end
      else if Platform = 'rhel' then
      begin
        ApacheService := 'httpd';
        ApacheConf := '/etc/httpd/conf.d/liangliangsvn-svn.conf';
        ApacheCtl := 'httpd';
      end
      else
      begin
        ApacheService := 'apache2';
        ApacheConf := '/etc/apache2/conf.d/liangliangsvn-svn.conf';
        ApacheCtl := 'apache2ctl';
      end;

      if CertificateMode = 'self_signed' then
      begin
        Lines.Add('install -d -m 0700 ' + BashQuote(ExtractFileDir(PrivateKeyPath)));
        Lines.Add('if [ ! -f ' + BashQuote(CertificatePath) + ' ] || [ ! -f ' + BashQuote(PrivateKeyPath) + ' ]; then');
        Lines.Add('  OPENSSL_CFG="$(mktemp)"');
        Lines.Add('  cat > "$OPENSSL_CFG" <<''LLSVN_OPENSSL''');
        Lines.Add('[req]');
        Lines.Add('distinguished_name = dn');
        Lines.Add('x509_extensions = v3_req');
        Lines.Add('prompt = no');
        Lines.Add('[dn]');
        Lines.Add('CN = ' + ServerName);
        Lines.Add('[v3_req]');
        Lines.Add('subjectAltName = ' + SubjectAltName);
        Lines.Add('keyUsage = critical,digitalSignature,keyEncipherment');
        Lines.Add('extendedKeyUsage = serverAuth');
        Lines.Add('LLSVN_OPENSSL');
        Lines.Add('  openssl req -x509 -nodes -newkey rsa:3072 -days 825 -config "$OPENSSL_CFG" -keyout ' +
          BashQuote(PrivateKeyPath) + ' -out ' + BashQuote(CertificatePath));
        Lines.Add('  rm -f "$OPENSSL_CFG"');
        Lines.Add('fi');
        Lines.Add('chmod 0600 ' + BashQuote(PrivateKeyPath));
        Lines.Add('chmod 0644 ' + BashQuote(CertificatePath));
      end
      else if CertificateMode = 'existing' then
      begin
        Lines.Add('[ -f ' + BashQuote(CertificatePath) + ' ] || { echo "错误：证书文件不存在。" >&2; exit 1; }');
        Lines.Add('[ -f ' + BashQuote(PrivateKeyPath) + ' ] || { echo "错误：私钥文件不存在。" >&2; exit 1; }');
      end;

      Lines.Add('APACHE_CONF=' + BashQuote(ApacheConf));
      Lines.Add('APACHE_BACKUP=""');
      Lines.Add('if [ -f "$APACHE_CONF" ]; then');
      Lines.Add('  APACHE_BACKUP="$APACHE_CONF.bak.$(date +%Y%m%d%H%M%S)"');
      Lines.Add('  cp -a "$APACHE_CONF" "$APACHE_BACKUP"');
      Lines.Add('fi');
      Lines.Add('cat > "$APACHE_CONF" <<''LLSVN_APACHE''');
      if ((ProtocolName = 'http') and (ApachePort <> 80)) or
         ((ProtocolName = 'https') and (ApachePort <> 443)) then
        Lines.Add('Listen ' + IntToStr(ApachePort));
      Lines.Add('<VirtualHost *:' + IntToStr(ApachePort) + '>');
      Lines.Add('    ServerName ' + ServerName);
      if ProtocolName = 'https' then
      begin
        Lines.Add('    SSLEngine on');
        Lines.Add('    SSLCertificateFile ' + CertificatePath);
        Lines.Add('    SSLCertificateKeyFile ' + PrivateKeyPath);
      end;
      Lines.Add('    <Location ' + UrlPath + '>');
      Lines.Add('        DAV svn');
      Lines.Add('        SVNParentPath ' + RepoRoot);
      Lines.Add('        SVNListParentPath On');
      Lines.Add('        SVNPathAuthz On');
      Lines.Add('        AuthType Basic');
      Lines.Add('        AuthName "LiangliangSVN"');
      Lines.Add('        AuthUserFile ' + PasswdPath);
      Lines.Add('        AuthzSVNAccessFile ' + AuthzPath);
      Lines.Add('        Require valid-user');
      Lines.Add('    </Location>');
      Lines.Add('</VirtualHost>');
      Lines.Add('LLSVN_APACHE');

      if Platform = 'debian' then
      begin
        Lines.Add('a2enmod dav dav_svn authz_svn');
        if ProtocolName = 'https' then
          Lines.Add('a2enmod ssl');
        Lines.Add('a2ensite liangliangsvn-svn.conf');
      end
      else if Platform = 'suse' then
      begin
        Lines.Add('a2enmod dav dav_svn authz_svn');
        if ProtocolName = 'https' then
          Lines.Add('a2enmod ssl');
      end;
      if ApacheCtl = 'httpd' then
        Lines.Add('APACHE_TEST=(httpd -t)')
      else
        Lines.Add('APACHE_TEST=(' + ApacheCtl + ' configtest)');
      Lines.Add('if ! "${APACHE_TEST[@]}"; then');
      Lines.Add('  echo "Apache 配置语法检查失败，正在恢复原配置。" >&2');
      Lines.Add('  if [ -n "$APACHE_BACKUP" ]; then');
      Lines.Add('    cp -a "$APACHE_BACKUP" "$APACHE_CONF"');
      Lines.Add('  else');
      Lines.Add('    rm -f "$APACHE_CONF"');
      if Platform = 'debian' then
        Lines.Add('    a2dissite liangliangsvn-svn.conf >/dev/null 2>&1 || true');
      Lines.Add('  fi');
      Lines.Add('  exit 1');
      Lines.Add('fi');
    end
    else if Mode = 'svnserve' then
    begin
      Lines.Add('SVNSERVE_BIN="$(command -v svnserve)"');
      Lines.Add('[ -n "$SVNSERVE_BIN" ] || { echo "错误：找不到 svnserve。" >&2; exit 1; }');
      Lines.Add('cat > /etc/systemd/system/liangliangsvn-svnserve.service <<LLSVN_SVNSERVE');
      Lines.Add('[Unit]');
      Lines.Add('Description=LiangliangSVN svnserve');
      Lines.Add('After=network.target');
      Lines.Add('');
      Lines.Add('[Service]');
      Lines.Add('Type=simple');
      Lines.Add('User=' + ServiceUser);
      Lines.Add('Group=' + ServiceGroup);
      Lines.Add('ExecStart=$SVNSERVE_BIN --daemon --foreground --root ' + RepoRoot +
        ' --listen-port ' + IntToStr(SvnservePort));
      Lines.Add('Restart=on-failure');
      Lines.Add('NoNewPrivileges=true');
      Lines.Add('');
      Lines.Add('[Install]');
      Lines.Add('WantedBy=multi-user.target');
      Lines.Add('LLSVN_SVNSERVE');
      Lines.Add('systemctl daemon-reload');
      if CreateInitialRepo then
      begin
        Lines.Add('cat > "$REPO_ROOT/$INITIAL_REPO/conf/svnserve.conf" <<LLSVN_REPO_CONF');
        Lines.Add('[general]');
        Lines.Add('anon-access = none');
        Lines.Add('auth-access = write');
        Lines.Add('password-db = ' + SvnservePasswdPath);
        Lines.Add('authz-db = ' + AuthzPath);
        Lines.Add('realm = LiangliangSVN');
        Lines.Add('LLSVN_REPO_CONF');
        Lines.Add('chown "$SERVICE_USER:$SERVICE_GROUP" "$REPO_ROOT/$INITIAL_REPO/conf/svnserve.conf"');
        Lines.Add('chmod 0640 "$REPO_ROOT/$INITIAL_REPO/conf/svnserve.conf"');
      end;
    end
    else
      Lines.Add('echo "仅安装 SVN 工具，不写入服务配置。"');

    Lines.Add('echo "[6/8] 修正权限和 SELinux 上下文"');
    Lines.Add('chown -R "$SERVICE_USER:$SERVICE_GROUP" "$REPO_ROOT"');
    Lines.Add('chmod -R ug+rwX,o-rwx "$REPO_ROOT"');
    if ConfigureSelinux and (Mode = 'apache_http') then
    begin
      Lines.Add('if command -v getenforce >/dev/null 2>&1 && [ "$(getenforce)" != "Disabled" ]; then');
      Lines.Add('  if command -v semanage >/dev/null 2>&1; then');
      Lines.Add('    semanage fcontext -a -t httpd_sys_rw_content_t "${REPO_ROOT}(/.*)?" 2>/dev/null || \');
      Lines.Add('      semanage fcontext -m -t httpd_sys_rw_content_t "${REPO_ROOT}(/.*)?"');
      Lines.Add('    restorecon -Rv "$REPO_ROOT"');
      Lines.Add('  else');
      Lines.Add('    chcon -R -t httpd_sys_rw_content_t "$REPO_ROOT"');
      Lines.Add('  fi');
      Lines.Add('fi');
    end;

    Lines.Add('echo "[7/8] 启用服务和防火墙"');
    if Mode = 'apache_http' then
    begin
      if EnableService then
        Lines.Add('systemctl enable ' + ApacheService);
      if StartService then
        Lines.Add('systemctl restart ' + ApacheService);
    end
    else if Mode = 'svnserve' then
    begin
      if EnableService then
        Lines.Add('systemctl enable liangliangsvn-svnserve.service');
      if StartService then
        Lines.Add('systemctl restart liangliangsvn-svnserve.service');
    end;

    if OpenFirewall and (Mode <> 'tools_only') then
    begin
      if Mode = 'apache_http' then
        DefaultPort := IntToStr(ApachePort)
      else
        DefaultPort := IntToStr(SvnservePort);
      Lines.Add('if command -v firewall-cmd >/dev/null 2>&1; then');
      Lines.Add('  firewall-cmd --permanent --add-port=' + DefaultPort + '/tcp');
      Lines.Add('  firewall-cmd --reload');
      Lines.Add('elif command -v ufw >/dev/null 2>&1; then');
      Lines.Add('  ufw allow ' + DefaultPort + '/tcp');
      Lines.Add('else');
      Lines.Add('  echo "提示：未检测到 firewalld/ufw，请人工确认端口 ' + DefaultPort + '/tcp。"');
      Lines.Add('fi');
    end;

    Lines.Add('echo "[8/8] 验证安装结果"');
    Lines.Add('svn --version --quiet');
    Lines.Add('svnadmin --version --quiet');
    Lines.Add('command -v htpasswd >/dev/null 2>&1 || { echo "错误：找不到 htpasswd，无法生成 bcrypt 密码。" >&2; exit 1; }');
    if Mode = 'apache_http' then
    begin
      if ProtocolName = 'https' then
        Scheme := 'https'
      else
        Scheme := 'http';
      Lines.Add('echo "SVN HTTP 地址：' + Scheme + '://' + ServerName + ':' +
        IntToStr(ApachePort) + UrlPath + '/"');
      Lines.Add('echo "认证文件初始为空，请在 LiangliangSVN 中创建用户和权限并应用生成配置。"');
    end
    else if Mode = 'svnserve' then
    begin
      Lines.Add('svnserve --version --quiet');
      Lines.Add('echo "svnserve 地址：svn://' + ServerName + ':' + IntToStr(SvnservePort) + '/"');
      Lines.Add('echo "svnserve 使用明文 password-db，与 Apache 哈希密码格式不同，请单独配置认证账号。"');
    end;
    Lines.Add('echo "LiangliangSVN 系统环境初始化完成。"');

    Result := LinesAsLf(Lines);
  finally
    Lines.Free;
  end;
end;

function TSystemInitializer.BuildWindowsScript(AOptions: TJSONObject): string;
var
  Lines: TStringList;
  Mode, RepoRoot, InitialRepo, ServerName, AuthzPath,
  SvnservePasswdPath: string;
  SvnservePort: Integer;
  CreateInitialRepo, OpenFirewall, EnableService, StartService: Boolean;
begin
  Mode := JsonGetStr(AOptions, 'deploymentMode', 'tools_only');
  RepoRoot := JsonGetStr(AOptions, 'repoRoot', 'C:\SVN');
  InitialRepo := JsonGetStr(AOptions, 'initialRepoName', 'repository');
  ServerName := JsonGetStr(AOptions, 'serverName', 'localhost');
  AuthzPath := JsonGetStr(AOptions, 'authzPath',
    'C:\ProgramData\LiangliangSVN\authz');
  SvnservePasswdPath := JsonGetStr(AOptions, 'svnservePasswdPath',
    'C:\ProgramData\LiangliangSVN\svnserve-passwd');
  SvnservePort := JsonGetInt(AOptions, 'svnservePort', 3690);
  CreateInitialRepo := JsonGetBool(AOptions, 'createInitialRepo', True);
  OpenFirewall := JsonGetBool(AOptions, 'openFirewall', True);
  EnableService := JsonGetBool(AOptions, 'enableService', True);
  StartService := JsonGetBool(AOptions, 'startService', True);

  Lines := TStringList.Create;
  try
    Lines.Add('#Requires -Version 5.1');
    Lines.Add('$ErrorActionPreference = ''Stop''');
    Lines.Add('$LogFile = ' + PowerShellQuote(FTaskLogPath));
    Lines.Add('$StatusFile = ' + PowerShellQuote(FTaskStatusPath));
    Lines.Add('$RepoRoot = ' + PowerShellQuote(RepoRoot));
    Lines.Add('$InitialRepo = ' + PowerShellQuote(InitialRepo));
    Lines.Add('$AuthzPath = ' + PowerShellQuote(AuthzPath));
    Lines.Add('$SvnservePasswdPath = ' + PowerShellQuote(SvnservePasswdPath));
    Lines.Add('$Succeeded = $false');
    Lines.Add('$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())');
    Lines.Add('if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {');
    Lines.Add('  throw ''系统环境安装必须在管理员权限的 PowerShell 中执行。''');
    Lines.Add('}');
    Lines.Add('New-Item -ItemType Directory -Force -Path (Split-Path $LogFile), (Split-Path $StatusFile) | Out-Null');
    Lines.Add('Set-Content -LiteralPath $StatusFile -Value ''running'' -Encoding ASCII');
    Lines.Add('Start-Transcript -LiteralPath $LogFile -Force | Out-Null');
    Lines.Add('try {');
    Lines.Add('  Write-Host ''[1/5] 安装 Apache Subversion 命令行工具''');
    Lines.Add('  if (-not (Get-Command choco.exe -ErrorAction SilentlyContinue)) {');
    Lines.Add('    throw ''未检测到 Chocolatey。请先从 https://chocolatey.org/install 安装后重新执行。''');
    Lines.Add('  }');
    Lines.Add('  choco.exe install svn --yes --no-progress');
    Lines.Add('  $env:Path = [Environment]::GetEnvironmentVariable(''Path'', ''Machine'') + '';'' + [Environment]::GetEnvironmentVariable(''Path'', ''User'')');
    Lines.Add('  $SvnAdmin = (Get-Command svnadmin.exe -ErrorAction Stop).Source');
    Lines.Add('  $SvnServe = (Get-Command svnserve.exe -ErrorAction Stop).Source');
    Lines.Add('  Write-Host ''[2/5] 创建仓库根目录''');
    Lines.Add('  New-Item -ItemType Directory -Force -Path $RepoRoot | Out-Null');
    Lines.Add('  Write-Host ''[3/5] 创建初始仓库''');
    if CreateInitialRepo then
    begin
      Lines.Add('  $RepoPath = Join-Path $RepoRoot $InitialRepo');
      Lines.Add('  if (Test-Path -LiteralPath $RepoPath) {');
      Lines.Add('    if (-not (Test-Path -LiteralPath (Join-Path $RepoPath ''format''))) { throw "路径已存在但不是 SVN 仓库：$RepoPath" }');
      Lines.Add('  } else {');
      Lines.Add('    & $SvnAdmin create $RepoPath');
      Lines.Add('  }');
    end
    else
      Lines.Add('  Write-Host ''未选择创建初始仓库。''');
    Lines.Add('  Write-Host ''[4/5] 配置服务和防火墙''');
    if Mode = 'svnserve' then
    begin
      Lines.Add('  New-Item -ItemType Directory -Force -Path (Split-Path $AuthzPath), (Split-Path $SvnservePasswdPath) | Out-Null');
      Lines.Add('  if (-not (Test-Path -LiteralPath $AuthzPath)) { Set-Content -LiteralPath $AuthzPath -Value "[/]`r`n* =" -Encoding ASCII }');
      Lines.Add('  if (-not (Test-Path -LiteralPath $SvnservePasswdPath)) { Set-Content -LiteralPath $SvnservePasswdPath -Value ''[users]'' -Encoding ASCII }');
      if CreateInitialRepo then
      begin
        Lines.Add('  $RepoConf = Join-Path $RepoPath ''conf\svnserve.conf''');
        Lines.Add('  $RepoConfigText = "[general]`r`nanon-access = none`r`nauth-access = write`r`npassword-db = $SvnservePasswdPath`r`nauthz-db = $AuthzPath`r`nrealm = LiangliangSVN"');
        Lines.Add('  Set-Content -LiteralPath $RepoConf -Value $RepoConfigText -Encoding ASCII');
      end;
      Lines.Add('  $ServiceName = ''LiangliangSVN-svnserve''');
      Lines.Add('  $BinPath = ''"'' + $SvnServe + ''" --service --root "'' + $RepoRoot + ''" --listen-port ' + IntToStr(SvnservePort) + '''');
      Lines.Add('  if (Get-Service -Name $ServiceName -ErrorAction SilentlyContinue) {');
      Lines.Add('    sc.exe config $ServiceName binPath= $BinPath | Out-Null');
      Lines.Add('  } else {');
      Lines.Add('    sc.exe create $ServiceName binPath= $BinPath start= auto | Out-Null');
      Lines.Add('  }');
      if EnableService then
        Lines.Add('  Set-Service -Name $ServiceName -StartupType Automatic');
      if StartService then
        Lines.Add('  Restart-Service -Name $ServiceName -Force');
      if OpenFirewall then
      begin
        Lines.Add('  if (-not (Get-NetFirewallRule -DisplayName ''LiangliangSVN svnserve'' -ErrorAction SilentlyContinue)) {');
        Lines.Add('    New-NetFirewallRule -DisplayName ''LiangliangSVN svnserve'' -Direction Inbound -Protocol TCP -LocalPort ' +
          IntToStr(SvnservePort) + ' -Action Allow | Out-Null');
        Lines.Add('  }');
      end;
    end
    else
      Lines.Add('  Write-Host ''仅安装 SVN 工具，不创建 Windows 服务。''');
    Lines.Add('  Write-Host ''[5/5] 验证安装结果''');
    Lines.Add('  & svn.exe --version --quiet');
    Lines.Add('  & $SvnAdmin --version --quiet');
    if Mode = 'svnserve' then
      Lines.Add('  Write-Host ' + PowerShellQuote('svnserve 地址：svn://' + ServerName + ':' + IntToStr(SvnservePort) + '/'));
    Lines.Add('  $Succeeded = $true');
    Lines.Add('} finally {');
    Lines.Add('  Stop-Transcript | Out-Null');
    Lines.Add('  if ($Succeeded) {');
    Lines.Add('    Set-Content -LiteralPath $StatusFile -Value ''succeeded'' -Encoding ASCII');
    Lines.Add('  } else {');
    Lines.Add('    Set-Content -LiteralPath $StatusFile -Value ''failed'' -Encoding ASCII');
    Lines.Add('  }');
    Lines.Add('}');
    Result := LinesAsLf(Lines);
  finally
    Lines.Free;
  end;
end;

function TSystemInitializer.BuildWarnings(AOptions: TJSONObject): TJSONArray;
var
  Platform, Mode, CertificateMode, CurrentPlatform, DistroId, DistroName,
  DistroVersion, PackageManager: string;
begin
  Result := TJSONArray.Create;
  Platform := JsonGetStr(AOptions, 'platform', '');
  Mode := JsonGetStr(AOptions, 'deploymentMode', '');
  CertificateMode := JsonGetStr(AOptions, 'certificateMode', 'none');
  CurrentPlatform := DetectPlatformCode(DistroId, DistroName, DistroVersion, PackageManager);
  if not FConfig.InitializerEnableExecute then
    Result.Add('当前配置 enable_execute=0，只能生成和预览脚本，不能从页面执行。');
  if (CurrentPlatform <> '') and (CurrentPlatform <> Platform) then
    Result.Add('所选平台与当前服务器检测结果不同，页面执行会被阻止，但仍可生成脚本供其他服务器使用。');
  if Mode = 'apache_http' then
    Result.Add('Apache 配置会备份同名旧文件后写入 LiangliangSVN 专用站点，并在启动前执行配置语法检查。');
  if Mode = 'svnserve' then
    Result.Add('svnserve 的 password-db 使用明文密码，不能直接使用平台当前生成的 Apache htpasswd 哈希；本版只自动安装传输服务。');
  if CertificateMode = 'self_signed' then
    Result.Add('自签名证书不会被客户端自动信任，生产环境建议替换为受信任 CA 签发的证书。');
  if JsonGetBool(AOptions, 'openFirewall', True) then
    Result.Add('脚本会修改 firewalld/ufw 或 Windows 防火墙入站规则。');
  if JsonGetBool(AOptions, 'createInitialRepo', True) then
    Result.Add('初始仓库路径若已存在但不是有效 SVN 仓库，脚本会停止且不会覆盖目录。');
end;

function TSystemInitializer.BuildRecommendedConfig(AOptions: TJSONObject): TJSONObject;
var
  Platform, Mode, ProtocolName, ServerName, UrlPath, PublicUrl,
  ServiceUser, ServiceGroup, ReloadService: string;
  Port: Integer;
begin
  Platform := JsonGetStr(AOptions, 'platform', '');
  Mode := JsonGetStr(AOptions, 'deploymentMode', '');
  ProtocolName := JsonGetStr(AOptions, 'httpProtocol', 'https');
  ServerName := JsonGetStr(AOptions, 'serverName', '');
  UrlPath := JsonGetStr(AOptions, 'apacheUrlPath', '/svn');
  ServiceUser := JsonGetStr(AOptions, 'serviceUser', '');
  ServiceGroup := JsonGetStr(AOptions, 'serviceGroup', '');

  PublicUrl := '';
  if Mode = 'apache_http' then
  begin
    Port := JsonGetInt(AOptions, 'apachePort', 443);
    PublicUrl := ProtocolName + '://' + ServerName;
    if ((ProtocolName = 'http') and (Port <> 80)) or
       ((ProtocolName = 'https') and (Port <> 443)) then
      PublicUrl := PublicUrl + ':' + IntToStr(Port);
    PublicUrl := PublicUrl + UrlPath;
  end
  else if Mode = 'svnserve' then
  begin
    Port := JsonGetInt(AOptions, 'svnservePort', 3690);
    PublicUrl := 'svn://' + ServerName;
    if Port <> 3690 then
      PublicUrl := PublicUrl + ':' + IntToStr(Port);
  end;

  if Platform = 'rhel' then
    ReloadService := 'httpd'
  else
    ReloadService := 'apache2';

  Result := TJSONObject.Create;
  Result.Add('repoRoot', JsonGetStr(AOptions, 'repoRoot', ''));
  Result.Add('authzPath', JsonGetStr(AOptions, 'authzPath', ''));
  Result.Add('passwdPath', JsonGetStr(AOptions, 'passwdPath', ''));
  Result.Add('svnservePasswdPath', JsonGetStr(AOptions, 'svnservePasswdPath', ''));
  if Platform = 'windows' then
  begin
    Result.Add('svnBin', 'svn.exe');
    Result.Add('svnAdminBin', 'svnadmin.exe');
    Result.Add('svnLookBin', 'svnlook.exe');
    Result.Add('svnAuthzBin', 'svnauthz.exe');
    Result.Add('htpasswdBin', 'htpasswd.exe');
  end
  else
  begin
    Result.Add('svnBin', '/usr/bin/svn');
    Result.Add('svnAdminBin', '/usr/bin/svnadmin');
    Result.Add('svnLookBin', '/usr/bin/svnlook');
    Result.Add('svnAuthzBin', '/usr/bin/svnauthz');
    Result.Add('htpasswdBin', '/usr/bin/htpasswd');
  end;
  Result.Add('publicBaseUrl', PublicUrl);
  if Platform = 'windows' then
  begin
    Result.Add('repoOwner', '');
    Result.Add('repoGroup', '');
    Result.Add('repoChmod', '');
  end
  else
  begin
    Result.Add('repoOwner', ServiceUser);
    Result.Add('repoGroup', ServiceGroup);
    Result.Add('repoChmod', 'ug+rwX,o-rwx');
  end;
  Result.Add('enableAuthzValidate', Platform <> 'windows');
  Result.Add('htpasswdBcryptCost', 12);
  Result.Add('cookieSecure', True);
  Result.Add('enableRawHookEditor', False);
  Result.Add('rawHookMaxBytes', 256 * 1024);
  Result.Add('enableApacheReload', Mode = 'apache_http');
  Result.Add('apacheReloadBin', '/usr/bin/systemctl');
  Result.Add('apacheReloadArgs', 'reload ' + ReloadService);
end;

procedure TSystemInitializer.ResetPreviewFiles(const AExtension: string);
var
  Token, ScriptsDir, LogsDir: string;
begin
  Token := FormatDateTime('yyyymmddhhnnsszzz', Now) + '-' + Copy(NewSalt, 1, 8);
  FPreviewId := LowerCase(NewSalt + NewSalt);
  ScriptsDir := IncludeTrailingPathDelimiter(FConfig.InitializerScriptDir) + 'scripts';
  LogsDir := IncludeTrailingPathDelimiter(FConfig.InitializerScriptDir) + 'logs';
  EnsureDirExists(ScriptsDir);
  EnsureDirExists(LogsDir);
  FPreviewScriptPath := IncludeTrailingPathDelimiter(ScriptsDir) +
    'initialize-' + Token + AExtension;
  FTaskLogPath := IncludeTrailingPathDelimiter(LogsDir) +
    'initialize-' + Token + '.log';
  FTaskStatusPath := IncludeTrailingPathDelimiter(LogsDir) +
    'initialize-' + Token + '.status';
end;

function TSystemInitializer.BuildPreview(AOptions: TJSONObject): TJSONObject;
var
  Options: TJSONObject;
  Extension: string;
begin
  UpdateProcessState;
  if FTaskStatus = 'running' then
    raise EInitializerConflict.Create('已有初始化任务正在执行，完成前不能生成新的执行计划。');

  Options := NormalizeOptions(AOptions);
  try
    { 新预览代表新的安装计划；上一任务已结束时清空其页面状态，避免把旧退出码
      和新脚本路径组合成一条不存在的执行记录。 }
    FTaskPlanId := '';
    FTaskStatus := 'idle';
    FTaskStartedAt := '';
    FTaskFinishedAt := '';
    FTaskExitCode := -1;
    if JsonGetStr(Options, 'platform', '') = 'windows' then
      Extension := '.ps1'
    else
      Extension := '.sh';
    ResetPreviewFiles(Extension);
    if Extension = '.ps1' then
      FPreviewScript := BuildWindowsScript(Options)
    else
      FPreviewScript := BuildLinuxScript(Options);
    FPreviewOptionsJson := Options.AsJSON;
    WriteTextFileUtf8(FPreviewScriptPath, FPreviewScript);
    {$IFDEF UNIX}
    if Extension = '.sh' then
      fpChmod(PChar(FPreviewScriptPath), &700);
    {$ENDIF}

    Result := TJSONObject.Create;
    Result.Add('planId', FPreviewId);
    Result.Add('scriptPath', FPreviewScriptPath);
    Result.Add('scriptType', Copy(Extension, 2, MaxInt));
    Result.Add('script', FPreviewScript);
    Result.Add('options', GetJSON(Options.AsJSON));
    Result.Add('warnings', BuildWarnings(Options));
    Result.Add('recommendedConfig', BuildRecommendedConfig(Options));
    Result.Add('executionEnabled', FConfig.InitializerEnableExecute);
  finally
    Options.Free;
  end;
end;

function TSystemInitializer.LoadPreviewOptions: TJSONObject;
var
  Data: TJSONData;
begin
  if FPreviewOptionsJson = '' then
    raise EInitializerConflict.Create('当前没有可用的初始化脚本预览。');
  Data := GetJSON(FPreviewOptionsJson);
  if Data.JSONType <> jtObject then
  begin
    Data.Free;
    raise Exception.Create('初始化计划数据损坏。');
  end;
  Result := TJSONObject(Data);
end;

procedure TSystemInitializer.UpdateProcessState;
var
  StatusText: string;
begin
  if (FTaskStatus <> 'running') or not Assigned(FProcess) then
    Exit;
  if FProcess.Running then
    Exit;

  FTaskExitCode := FProcess.ExitStatus;
  StatusText := LowerCase(Trim(ReadTextFileUtf8(FTaskStatusPath)));
  if (FTaskExitCode = 0) and (Pos('succeeded', StatusText) = 1) then
    FTaskStatus := 'succeeded'
  else
    FTaskStatus := 'failed';
  FTaskFinishedAt := AppNowText;
  FreeAndNil(FProcess);
end;

function TSystemInitializer.ReadLogTail(out ATruncated: Boolean): string;
var
  Stream: TFileStream;
  ReadSize: Int64;
  Raw: RawByteString;
begin
  Result := '';
  ATruncated := False;
  if (FTaskLogPath = '') or not FileExists(FTaskLogPath) then
    Exit;
  Stream := TFileStream.Create(FTaskLogPath, fmOpenRead or fmShareDenyNone);
  try
    ReadSize := Stream.Size;
    if ReadSize > FConfig.InitializerMaxLogBytes then
    begin
      ReadSize := FConfig.InitializerMaxLogBytes;
      Stream.Seek(-ReadSize, soEnd);
      ATruncated := True;
    end;
    SetLength(Raw, ReadSize);
    if ReadSize > 0 then
      Stream.ReadBuffer(Pointer(Raw)^, ReadSize);
    Result := Utf8RawToString(Raw);
    if ATruncated then
      Result := '[日志过长，仅显示最后 ' + IntToStr(ReadSize) + ' 字节]' + #10 + Result;
  finally
    Stream.Free;
  end;
end;

function TSystemInitializer.StartInstall(const APlanId: string): TJSONObject;
var
  Options: TJSONObject;
  Platform, ExecutablePath: string;
begin
  UpdateProcessState;
  if FTaskStatus = 'running' then
    raise EInitializerConflict.Create('已有初始化任务正在执行。');
  if not FConfig.InitializerEnableExecute then
    raise EInitializerForbidden.Create('页面执行已关闭。请由运维在 [initializer] 设置 enable_execute=1 并重启服务。');
  if (APlanId = '') or (APlanId <> FPreviewId) then
    raise EInitializerConflict.Create('执行计划已失效，请重新生成并审阅脚本。');
  if not FileExists(FPreviewScriptPath) or
     (ReadTextFileUtf8(FPreviewScriptPath) <> FPreviewScript) then
    raise EInitializerConflict.Create('磁盘脚本与已预览内容不一致，拒绝执行。');

  Options := LoadPreviewOptions;
  try
    Platform := JsonGetStr(Options, 'platform', '');
    {$IFDEF WINDOWS}
    if Platform <> 'windows' then
      raise EInitializerForbidden.Create('Windows 服务进程不能执行 Linux Bash 初始化脚本。');
    ExecutablePath := ResolveCommand(FConfig.InitializerPowerShellBin);
    {$ELSE}
    if Platform = 'windows' then
      raise EInitializerForbidden.Create('Linux 服务进程不能执行 Windows PowerShell 初始化脚本。');
    if fpGetEUID <> 0 then
      raise EInitializerForbidden.Create('当前 LiangliangSVN 服务进程不是 root，只能生成脚本，不能执行系统安装。');
    ExecutablePath := ResolveCommand(FConfig.InitializerBashBin);
    {$ENDIF}
    if ExecutablePath = '' then
      raise Exception.Create('找不到初始化脚本解释器，请检查 initializer 配置。');

    if FileExists(FTaskLogPath) then
      DeleteFile(FTaskLogPath);
    if FileExists(FTaskStatusPath) then
      DeleteFile(FTaskStatusPath);
    FProcess := TProcess.Create(nil);
    try
      FProcess.Executable := ExecutablePath;
      {$IFDEF WINDOWS}
      FProcess.Parameters.Add('-NoProfile');
      FProcess.Parameters.Add('-NonInteractive');
      FProcess.Parameters.Add('-ExecutionPolicy');
      FProcess.Parameters.Add('Bypass');
      FProcess.Parameters.Add('-File');
      {$ENDIF}
      FProcess.Parameters.Add(FPreviewScriptPath);
      FProcess.CurrentDirectory := FConfig.AppRoot;
      FProcess.Options := [poNoConsole];
      FProcess.Execute;
    except
      FreeAndNil(FProcess);
      raise;
    end;

    FTaskPlanId := FPreviewId;
    FTaskStatus := 'running';
    FTaskStartedAt := AppNowText;
    FTaskFinishedAt := '';
    FTaskExitCode := -1;
    Result := GetStatus;
  finally
    Options.Free;
  end;
end;

function TSystemInitializer.GetStatus: TJSONObject;
var
  Truncated: Boolean;
begin
  UpdateProcessState;
  Result := TJSONObject.Create;
  Result.Add('status', FTaskStatus);
  Result.Add('planId', FTaskPlanId);
  Result.Add('startedAt', FTaskStartedAt);
  Result.Add('finishedAt', FTaskFinishedAt);
  Result.Add('exitCode', FTaskExitCode);
  if FTaskPlanId <> '' then
  begin
    Result.Add('scriptPath', FPreviewScriptPath);
    Result.Add('logPath', FTaskLogPath);
    Result.Add('log', ReadLogTail(Truncated));
  end
  else
  begin
    Truncated := False;
    Result.Add('scriptPath', '');
    Result.Add('logPath', '');
    Result.Add('log', '');
  end;
  Result.Add('logTruncated', Truncated);
  Result.Add('executionEnabled', FConfig.InitializerEnableExecute);
  Result.Add('canApplyConfig', (FTaskStatus = 'succeeded') and
    (FTaskPlanId <> '') and (FTaskPlanId = FPreviewId));
end;

function TSystemInitializer.ApplyRecommendedConfig(const APlanId: string): TJSONObject;
var
  Options, Recommended: TJSONObject;
  Ini: TIniFile;
  BackupPath, Mode, Platform: string;
begin
  UpdateProcessState;
  if (APlanId = '') or (APlanId <> FPreviewId) or (APlanId <> FTaskPlanId) then
    raise EInitializerConflict.Create('初始化计划已失效，不能应用配置。');
  if FTaskStatus <> 'succeeded' then
    raise EInitializerConflict.Create('只有安装任务成功后才能同步推荐配置。');

  Options := LoadPreviewOptions;
  Recommended := BuildRecommendedConfig(Options);
  try
    EnsureDirExists(FConfig.ConfigBackupDir);
    BackupPath := IncludeTrailingPathDelimiter(FConfig.ConfigBackupDir) +
      'app.ini.initializer.' + FormatDateTime('yyyymmddhhnnsszzz', Now) + '.bak';
    if FileExists(FConfig.ConfigFile) then
      WriteTextFileUtf8(BackupPath, ReadTextFileUtf8(FConfig.ConfigFile));

    Ini := TIniFile.Create(FConfig.ConfigFile);
    try
      Ini.WriteString('svn', 'repo_root', JsonGetStr(Recommended, 'repoRoot', ''));
      Ini.WriteString('svn', 'svn_bin', JsonGetStr(Recommended, 'svnBin', ''));
      Ini.WriteString('svn', 'svnadmin_bin', JsonGetStr(Recommended, 'svnAdminBin', ''));
      Ini.WriteString('svn', 'svnlook_bin', JsonGetStr(Recommended, 'svnLookBin', ''));
      Ini.WriteString('svn', 'svnauthz_bin', JsonGetStr(Recommended, 'svnAuthzBin', ''));
      Ini.WriteString('svn', 'htpasswd_bin', JsonGetStr(Recommended, 'htpasswdBin', ''));
      Ini.WriteInteger('svn', 'htpasswd_bcrypt_cost',
        JsonGetInt(Recommended, 'htpasswdBcryptCost', 12));
      Ini.WriteString('svn', 'authz_output_path', JsonGetStr(Recommended, 'authzPath', ''));
      Ini.WriteString('svn', 'passwd_output_path', JsonGetStr(Recommended, 'passwdPath', ''));
      Ini.WriteString('svn', 'public_base_url', JsonGetStr(Recommended, 'publicBaseUrl', ''));
      Ini.WriteString('svn', 'repo_owner', JsonGetStr(Recommended, 'repoOwner', ''));
      Ini.WriteString('svn', 'repo_group', JsonGetStr(Recommended, 'repoGroup', ''));
      Ini.WriteString('svn', 'repo_chmod', JsonGetStr(Recommended, 'repoChmod', ''));
      Ini.WriteBool('svn', 'enable_authz_validate', JsonGetBool(Recommended, 'enableAuthzValidate', True));
      Ini.WriteBool('security', 'cookie_secure',
        JsonGetBool(Recommended, 'cookieSecure', True));
      Ini.WriteBool('security', 'enable_raw_hook_editor',
        JsonGetBool(Recommended, 'enableRawHookEditor', False));
      Ini.WriteInteger('security', 'raw_hook_max_bytes',
        JsonGetInt(Recommended, 'rawHookMaxBytes', 256 * 1024));
      Ini.WriteBool('apache', 'enable_reload', JsonGetBool(Recommended, 'enableApacheReload', False));
      Ini.WriteString('apache', 'reload_bin', JsonGetStr(Recommended, 'apacheReloadBin', '/usr/bin/systemctl'));
      Ini.WriteString('apache', 'reload_args', JsonGetStr(Recommended, 'apacheReloadArgs', 'reload apache2'));
      Ini.UpdateFile;
    finally
      Ini.Free;
    end;

    { 同步当前进程内配置，使后续仓库创建和公开链接生成无需等待重启。 }
    FConfig.RepoRoot := JsonGetStr(Recommended, 'repoRoot', FConfig.RepoRoot);
    FConfig.SvnBin := JsonGetStr(Recommended, 'svnBin', FConfig.SvnBin);
    FConfig.SvnAdminBin := JsonGetStr(Recommended, 'svnAdminBin', FConfig.SvnAdminBin);
    FConfig.SvnLookBin := JsonGetStr(Recommended, 'svnLookBin', FConfig.SvnLookBin);
    FConfig.SvnAuthzBin := JsonGetStr(Recommended, 'svnAuthzBin', FConfig.SvnAuthzBin);
    FConfig.HtpasswdBin := JsonGetStr(Recommended, 'htpasswdBin', FConfig.HtpasswdBin);
    FConfig.HtpasswdBcryptCost := JsonGetInt(Recommended,
      'htpasswdBcryptCost', FConfig.HtpasswdBcryptCost);
    FConfig.AuthzOutputPath := JsonGetStr(Recommended, 'authzPath', FConfig.AuthzOutputPath);
    FConfig.PasswdOutputPath := JsonGetStr(Recommended, 'passwdPath', FConfig.PasswdOutputPath);
    FConfig.SvnPublicBaseUrl := JsonGetStr(Recommended, 'publicBaseUrl', FConfig.SvnPublicBaseUrl);
    FConfig.RepoOwner := JsonGetStr(Recommended, 'repoOwner', FConfig.RepoOwner);
    FConfig.RepoGroup := JsonGetStr(Recommended, 'repoGroup', FConfig.RepoGroup);
    FConfig.RepoChmod := JsonGetStr(Recommended, 'repoChmod', FConfig.RepoChmod);
    FConfig.EnableAuthzValidate := JsonGetBool(Recommended, 'enableAuthzValidate', FConfig.EnableAuthzValidate);
    FConfig.CookieSecure := JsonGetBool(Recommended, 'cookieSecure',
      FConfig.CookieSecure);
    FConfig.EnableRawHookEditor := JsonGetBool(Recommended,
      'enableRawHookEditor', FConfig.EnableRawHookEditor);
    FConfig.RawHookMaxBytes := JsonGetInt(Recommended, 'rawHookMaxBytes',
      FConfig.RawHookMaxBytes);
    FConfig.EnableApacheReload := JsonGetBool(Recommended, 'enableApacheReload', FConfig.EnableApacheReload);
    FConfig.ApacheReloadBin := JsonGetStr(Recommended, 'apacheReloadBin', FConfig.ApacheReloadBin);
    FConfig.ApacheReloadArgs := JsonGetStr(Recommended, 'apacheReloadArgs', FConfig.ApacheReloadArgs);

    Mode := JsonGetStr(Options, 'deploymentMode', '');
    Platform := JsonGetStr(Options, 'platform', '');
    Result := TJSONObject.Create;
    Result.Add('backupPath', BackupPath);
    Result.Add('configPath', FConfig.ConfigFile);
    Result.Add('deploymentMode', Mode);
    Result.Add('platform', Platform);
    Result.Add('recommendedConfig', GetJSON(Recommended.AsJSON));
    Result.Add('message', '推荐配置已写入 app.ini，并同步到当前服务进程。');
  finally
    Recommended.Free;
    Options.Free;
  end;
end;

end.
