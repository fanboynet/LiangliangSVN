unit u_fileops;

{$mode objfpc}{$H+}
{$codepage UTF8}

interface

uses
  Classes, SysUtils, u_common, u_command, u_crypto;

type
  { 记录配置文件安全应用后的结果，便于 API 返回和审计记录。 }
  TApplyConfigResult = record
    AuthzBackupPath: string;
    PasswdBackupPath: string;
    Message: string;
  end;

function ApplyGeneratedSvnConfig(
  const AAuthzPath, AAuthzContent, APasswdPath, APasswdContent,
  ABackupDir, ASvnAuthzBin: string;
  const AEnableAuthzValidate: Boolean): TApplyConfigResult;

implementation

function TimeSuffix: string;
begin
  { 临时文件和备份文件名使用系统安全随机数，避免可预测名称被提前占用。 }
  Result := FormatDateTime('yyyymmddhhnnsszzz', Now) + '-' +
    GenerateSecureToken(8);
end;

procedure CopyFileSimple(const ASource, ATarget: string);
var
  InStream, OutStream: TFileStream;
begin
  EnsureDirExists(ExtractFileDir(ATarget));
  InStream := TFileStream.Create(ASource, fmOpenRead or fmShareDenyNone);
  try
    OutStream := TFileStream.Create(ATarget, fmCreate);
    try
      OutStream.CopyFrom(InStream, 0);
    finally
      OutStream.Free;
    end;
  finally
    InStream.Free;
  end;
end;

function MakeTempPath(const ATarget: string): string;
begin
  Result := ATarget + '.tmp.' + TimeSuffix;
end;

function BackupExistingFile(const ATarget, ABackupDir: string): string;
begin
  Result := '';
  if not FileExists(ATarget) then
    Exit;

  EnsureDirExists(ABackupDir);
  Result := IncludeTrailingPathDelimiter(ABackupDir) +
    ExtractFileName(ATarget) + '.' + TimeSuffix + '.bak';
  CopyFileSimple(ATarget, Result);
end;

procedure RestoreBackup(const ATarget, ABackupPath: string);
begin
  if ABackupPath = '' then
    Exit;
  if not FileExists(ABackupPath) then
    Exit;
  CopyFileSimple(ABackupPath, ATarget);
end;

procedure ReplaceWithTemp(const ATempPath, ATargetPath: string);
begin
  EnsureDirExists(ExtractFileDir(ATargetPath));
  if FileExists(ATargetPath) and (not DeleteFile(ATargetPath)) then
    raise Exception.Create('无法删除旧配置文件：' + ATargetPath);
  if not RenameFile(ATempPath, ATargetPath) then
    raise Exception.Create('无法替换配置文件：' + ATargetPath);
end;

procedure ValidateAuthzIfNeeded(const ATempAuthzPath, ASvnAuthzBin: string; const AEnableAuthzValidate: Boolean);
var
  R: TCommandResult;
begin
  if not AEnableAuthzValidate then
    Exit;
  if not CommandExists(ASvnAuthzBin) then
    raise Exception.Create('已启用 authz 校验，但找不到 svnauthz：' + ASvnAuthzBin);

  R := RunCommand(ASvnAuthzBin, ['validate', ATempAuthzPath]);
  if R.ExitCode <> 0 then
    raise Exception.Create('svnauthz validate 失败：' + Trim(R.OutputText + ' ' + R.ErrorText));
end;

function ApplyGeneratedSvnConfig(
  const AAuthzPath, AAuthzContent, APasswdPath, APasswdContent,
  ABackupDir, ASvnAuthzBin: string;
  const AEnableAuthzValidate: Boolean): TApplyConfigResult;
var
  AuthzTemp, PasswdTemp: string;
begin
  Result.AuthzBackupPath := '';
  Result.PasswdBackupPath := '';
  Result.Message := '';
  AuthzTemp := MakeTempPath(AAuthzPath);
  PasswdTemp := MakeTempPath(APasswdPath);

  try
    { 先写临时文件并完成校验，校验失败时不触碰当前线上配置。 }
    WriteTextFileUtf8(AuthzTemp, AAuthzContent);
    WriteTextFileUtf8(PasswdTemp, APasswdContent);
    ValidateAuthzIfNeeded(AuthzTemp, ASvnAuthzBin, AEnableAuthzValidate);

    Result.AuthzBackupPath := BackupExistingFile(AAuthzPath, ABackupDir);
    Result.PasswdBackupPath := BackupExistingFile(APasswdPath, ABackupDir);

    try
      ReplaceWithTemp(AuthzTemp, AAuthzPath);
      try
        ReplaceWithTemp(PasswdTemp, APasswdPath);
      except
        on E: Exception do
        begin
          RestoreBackup(AAuthzPath, Result.AuthzBackupPath);
          RestoreBackup(APasswdPath, Result.PasswdBackupPath);
          raise;
        end;
      end;
    except
      on E: Exception do
      begin
        RestoreBackup(AAuthzPath, Result.AuthzBackupPath);
        RestoreBackup(APasswdPath, Result.PasswdBackupPath);
        raise;
      end;
    end;

    Result.Message := '已安全写入配置文件。authz=' + AAuthzPath + ' passwd=' + APasswdPath;
  finally
    if FileExists(AuthzTemp) then
      DeleteFile(AuthzTemp);
    if FileExists(PasswdTemp) then
      DeleteFile(PasswdTemp);
  end;
end;

end.
