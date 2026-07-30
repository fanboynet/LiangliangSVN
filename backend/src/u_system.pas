unit u_system;

{$mode objfpc}{$H+}
{$codepage UTF8}

interface

uses
  SysUtils, fpjson, u_config, u_common, u_command, u_svnrepo, u_crypto;

{ 系统检查单元。
  运维人员可以通过 Web UI 直接查看关键命令、目录和数据库配置状态。 }

function BuildSystemStatus(AConfig: TAppConfig; ARepos: TJSONArray): TJSONObject;

implementation

function CheckFile(const APath: string): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('path', APath);
  Result.Add('exists', FileExists(APath));
end;

function CheckCommand(const APath: string): TJSONObject;
var
  ResolvedPath: string;
begin
  ResolvedPath := ResolveCommand(APath);
  Result := TJSONObject.Create;
  Result.Add('path', APath);
  Result.Add('resolvedPath', ResolvedPath);
  Result.Add('exists', ResolvedPath <> '');
end;

function FirstLine(const AText: string): string;
var
  P: Integer;
begin
  Result := Trim(AText);
  P := Pos(LineEnding, Result);
  if P > 0 then
    Result := Copy(Result, 1, P - 1);
  P := Pos(#10, Result);
  if P > 0 then
    Result := Copy(Result, 1, P - 1);
end;

function CheckCommandVersion(const APath: string): TJSONObject;
var
  R: TCommandResult;
begin
  Result := CheckCommand(APath);
  Result.Add('version', '');
  Result.Add('exitCode', -1);
  Result.Add('versionChecked', False);
  if not CommandExists(APath) then
    Exit;

  try
    R := RunCommand(APath, ['--version']);
    Result.Delete(Result.IndexOfName('exitCode'));
    Result.Add('exitCode', R.ExitCode);
    Result.Delete(Result.IndexOfName('versionChecked'));
    Result.Add('versionChecked', True);
    Result.Delete(Result.IndexOfName('version'));
    Result.Add('version', FirstLine(R.OutputText + ' ' + R.ErrorText));
  except
    on E: Exception do
    begin
      Result.Delete(Result.IndexOfName('version'));
      Result.Add('version', '检查失败：' + E.Message);
    end;
  end;
end;

function CheckDir(const APath: string): TJSONObject;
var
  TestFile: string;
  CanWrite: Boolean;
begin
  CanWrite := False;
  if DirectoryExists(APath) then
  begin
    { 可写性探测名称不可预测，避免其他本机用户预建同名符号链接。 }
    TestFile := IncludeTrailingPathDelimiter(APath) +
      '.liangliangsvn_write_test_' + GenerateSecureToken(8);
    try
      WriteTextFileUtf8(TestFile, 'ok');
      CanWrite := FileExists(TestFile);
      if FileExists(TestFile) then
        DeleteFile(TestFile);
    except
      CanWrite := False;
    end;
  end;

  Result := TJSONObject.Create;
  Result.Add('path', APath);
  Result.Add('exists', DirectoryExists(APath));
  Result.Add('writable', CanWrite);
end;

function CheckSQLiteFile(const AConfig: TAppConfig): TJSONObject;
var
  DbDir: string;
  SR: TSearchRec;
begin
  DbDir := ExtractFileDir(AConfig.SQLitePath);
  Result := TJSONObject.Create;
  Result.Add('driver', AConfig.DatabaseDriver);
  Result.Add('sqlitePath', AConfig.SQLitePath);
  Result.Add('sqliteExists', FileExists(AConfig.SQLitePath));
  Result.Add('sqliteDir', DbDir);
  Result.Add('sqliteDirExists', DirectoryExists(DbDir));
  Result.Add('legacyJsonStore', AConfig.LegacyStoreFile);
  Result.Add('mode', 'sqlite-local');
  Result.Add('futurePostgreSQL', 'planned-separate-version');

  if FileExists(AConfig.SQLitePath) and (FindFirst(AConfig.SQLitePath, faAnyFile, SR) = 0) then
  begin
    try
      Result.Add('sqliteSize', SR.Size);
      Result.Add('sqliteModifiedAt', FormatDateTime('yyyy"-"mm"-"dd"T"hh":"nn":"ss', FileDateToDateTime(SR.Time)));
    finally
      FindClose(SR);
    end;
  end
  else
  begin
    Result.Add('sqliteSize', 0);
    Result.Add('sqliteModifiedAt', '');
  end;
end;

function BuildApacheStatus(AConfig: TAppConfig): TJSONObject;
var
  DryRun: string;
begin
  DryRun := 'sudo -n ' + AConfig.ApacheReloadBin;
  if Trim(AConfig.ApacheReloadArgs) <> '' then
    DryRun := DryRun + ' ' + Trim(AConfig.ApacheReloadArgs);

  Result := TJSONObject.Create;
  Result.Add('enableReload', AConfig.EnableApacheReload);
  Result.Add('reloadBin', AConfig.ApacheReloadBin);
  Result.Add('reloadArgs', AConfig.ApacheReloadArgs);
  Result.Add('reloadCommandExists', CommandExists(AConfig.ApacheReloadBin));
  Result.Add('reloadConfigured', AConfig.EnableApacheReload and CommandExists(AConfig.ApacheReloadBin));
  Result.Add('sudoDryRunCommand', DryRun);
  Result.Add('sudoersAdvice', '生产环境建议为运行用户配置 NOPASSWD 白名单，仅允许执行上述 reload 命令。');
end;

function BuildHookChecks(ARepos: TJSONArray): TJSONArray;
var
  I: Integer;
  Repo, Status: TJSONObject;
begin
  Result := TJSONArray.Create;
  if not Assigned(ARepos) then
    Exit;

  for I := 0 to ARepos.Count - 1 do
  begin
    Repo := ARepos.Objects[I];
    try
      Status := SvnHookStatus(JsonGetStr(Repo, 'repoPath', ''));
      Status.Add('repoId', JsonGetInt(Repo, 'id', 0));
      Status.Add('repoKey', JsonGetStr(Repo, 'repoKey', ''));
      Status.Add('displayName', JsonGetStr(Repo, 'displayName', ''));
      Result.Add(Status);
    except
      on E: Exception do
      begin
        Status := TJSONObject.Create;
        Status.Add('repoId', JsonGetInt(Repo, 'id', 0));
        Status.Add('repoKey', JsonGetStr(Repo, 'repoKey', ''));
        Status.Add('displayName', JsonGetStr(Repo, 'displayName', ''));
        Status.Add('repoPath', JsonGetStr(Repo, 'repoPath', ''));
        Status.Add('error', E.Message);
        Result.Add(Status);
      end;
    end;
  end;
end;

function BuildSystemStatus(AConfig: TAppConfig; ARepos: TJSONArray): TJSONObject;
var
  Commands, Dirs, Browser, Security: TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('version', APP_VERSION);
  Result.Add('time', AppNowText);

  Result.Add('database', CheckSQLiteFile(AConfig));

  Commands := TJSONObject.Create;
  Commands.Add('svn', CheckCommandVersion(AConfig.SvnBin));
  Commands.Add('svnlook', CheckCommandVersion(AConfig.SvnLookBin));
  Commands.Add('svnadmin', CheckCommandVersion(AConfig.SvnAdminBin));
  Commands.Add('svnauthz', CheckCommandVersion(AConfig.SvnAuthzBin));
  Commands.Add('htpasswd', CheckCommandVersion(AConfig.HtpasswdBin));
  Commands.Add('apacheReload', CheckCommandVersion(AConfig.ApacheReloadBin));
  Result.Add('commands', Commands);

  Dirs := TJSONObject.Create;
  Dirs.Add('dataDir', CheckDir(AConfig.DataDir));
  Dirs.Add('webRoot', CheckDir(AConfig.WebRoot));
  Dirs.Add('repoRoot', CheckDir(AConfig.RepoRoot));
  Dirs.Add('repoBackupDir', CheckDir(AConfig.RepoBackupDir));
  Dirs.Add('configBackupDir', CheckDir(AConfig.ConfigBackupDir));
  Result.Add('directories', Dirs);

  Result.Add('apache', BuildApacheStatus(AConfig));
  Result.Add('hooks', BuildHookChecks(ARepos));

  Browser := TJSONObject.Create;
  Browser.Add('maxTextBytes', AConfig.BrowserMaxTextBytes);
  Result.Add('browser', Browser);

  Security := TJSONObject.Create;
  Security.Add('listenHost', AConfig.Host);
  Security.Add('listenPort', AConfig.Port);
  Security.Add('loopbackOnly', SameText(AConfig.Host, '127.0.0.1') or
    SameText(AConfig.Host, '::1') or SameText(AConfig.Host, 'localhost'));
  Security.Add('cookieSecure', AConfig.CookieSecure);
  Security.Add('authzValidateEnabled', AConfig.EnableAuthzValidate);
  Security.Add('rawHookEditorEnabled', AConfig.EnableRawHookEditor);
  Security.Add('rawHookMaxBytes', AConfig.RawHookMaxBytes);
  Security.Add('htpasswdBcryptCost', AConfig.HtpasswdBcryptCost);
  Result.Add('security', Security);
end;

end.
