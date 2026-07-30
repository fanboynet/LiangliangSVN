program security_path_hook_test;

{$mode objfpc}{$H+}
{$codepage UTF8}

uses
  Classes, SysUtils, fpjson,
  {$IFDEF UNIX}
  BaseUnix,
  {$ENDIF}
  u_common, u_svnrepo;

procedure Fail(const AMessage: string);
begin
  WriteLn('[FAIL] ', AMessage);
  Halt(1);
end;

procedure AssertTrue(const ALabel: string; const AValue: Boolean);
begin
  if not AValue then
    Fail(ALabel);
end;

procedure ExpectPathReject(const ALabel, ARoot, AKey, APath: string);
begin
  try
    ResolveManagedChildDirectory(ARoot, AKey, APath, False);
    Fail(ALabel + '：本应拒绝却通过了校验');
  except
    on E: Exception do
      { 收到异常即说明安全边界生效，测试不依赖具体中文提示。 }
      Exit;
  end;
end;

procedure ExpectHookReject(const ALabel, ARepoPath, AContent: string;
  const AMaxBytes: Integer);
var
  Obj: TJSONObject;
begin
  Obj := nil;
  try
    try
      Obj := SvnWriteHook(ARepoPath, 'pre-commit', AContent, AMaxBytes);
      Fail(ALabel + '：本应拒绝却写入成功');
    except
      on E: Exception do
        Exit;
    end;
  finally
    Obj.Free;
  end;
end;

procedure ExpectTemplateReject(const ALabel, ARepoPath, ATemplate,
  AParam: string);
begin
  try
    SvnApplyHookTemplate(ARepoPath, ATemplate, AParam);
    Fail(ALabel + '：本应拒绝却写入成功');
  except
    on E: Exception do
      { 模板参数校验必须在 Hook 文件写入前拒绝危险内容。 }
      Exit;
  end;
end;

var
  TestBase, RepoRoot, RepoPath, OutsidePath, LinkPath, RootPath,
  HookText: string;
  HookResult: TJSONObject;
begin
  TestBase := IncludeTrailingPathDelimiter(GetTempDir(False)) +
    'llsvn-security-' + FormatDateTime('yyyymmddhhnnsszzz', Now) + '-' +
    IntToStr(GetTickCount64);
  RepoRoot := IncludeTrailingPathDelimiter(TestBase) + 'repos';
  RepoPath := IncludeTrailingPathDelimiter(RepoRoot) + 'project-a';
  OutsidePath := IncludeTrailingPathDelimiter(TestBase) + 'outside';
  LinkPath := IncludeTrailingPathDelimiter(RepoRoot) + 'linked-repo';

  ForceDirectories(RepoRoot);
  ForceDirectories(OutsidePath);
  AssertTrue('空请求路径应解析为直属仓库路径',
    ResolveManagedChildDirectory(RepoRoot, 'project-a', '', False) =
      ExpandFileName(RepoPath));
  AssertTrue('明确的直属仓库路径应通过',
    ResolveManagedChildDirectory(RepoRoot, 'project-a', RepoPath, False) =
      ExpandFileName(RepoPath));

  ExpectPathReject('相似前缀目录不能越界', RepoRoot, 'project-a',
    RepoRoot + '-outside' + DirectorySeparator + 'project-a');
  ExpectPathReject('父目录跳转不能越界', RepoRoot, 'project-a',
    IncludeTrailingPathDelimiter(RepoRoot) + '..' + DirectorySeparator + 'outside');
  ExpectPathReject('双点不能作为目录标识', RepoRoot, '..', '');

  {$IFDEF WINDOWS}
  RootPath := ExtractFileDrive(GetCurrentDir) + DirectorySeparator;
  {$ELSE}
  RootPath := '/';
  {$ENDIF}
  ExpectPathReject('文件系统根目录不能作为受管根路径', RootPath,
    'project-a', '');

  ForceDirectories(RepoPath);
  ForceDirectories(IncludeTrailingPathDelimiter(RepoPath) + 'db');
  ForceDirectories(IncludeTrailingPathDelimiter(RepoPath) + 'conf');
  ForceDirectories(IncludeTrailingPathDelimiter(RepoPath) + 'hooks');
  WriteTextFileUtf8(IncludeTrailingPathDelimiter(RepoPath) + 'format', '5' + #10);
  AssertTrue('已存在的普通直属目录应通过',
    ResolveManagedChildDirectory(RepoRoot, 'project-a', RepoPath, True) =
      ExpandFileName(RepoPath));

  {$IFDEF UNIX}
  if fpSymlink(PChar(OutsidePath), PChar(LinkPath)) <> 0 then
    Fail('无法创建符号链接测试夹具');
  ExpectPathReject('直属符号链接不能逃逸', RepoRoot, 'linked-repo', LinkPath);
  {$ENDIF}

  HookResult := SvnWriteHook(RepoPath, 'pre-commit',
    '#!/bin/sh' + #13#10 + 'exit 0' + #13#10, 4096);
  HookResult.Free;
  HookText := ReadTextFileUtf8(
    IncludeTrailingPathDelimiter(RepoPath) + 'hooks' + DirectorySeparator +
    'pre-commit');
  AssertTrue('Hook 应统一为 LF 换行', Pos(#13, HookText) = 0);
  AssertTrue('Hook 应保留有效 shebang', Copy(HookText, 1, 9) = '#!/bin/sh');

  ExpectHookReject('无 shebang Hook', RepoPath, 'echo unsafe' + #10, 4096);
  ExpectHookReject('含 NUL Hook', RepoPath,
    '#!/bin/sh' + #10 + 'echo ' + #0 + 'unsafe' + #10, 4096);
  ExpectHookReject('超限 Hook', RepoPath,
    '#!/bin/sh' + #10 + StringOfChar('x', 5000) + #10, 4096);

  { repo_admin 可以应用结构化模板，因此模板参数本身不能成为原始 Hook
    编辑权限的旁路。$()、反引号和通配符都必须被扩展名白名单拒绝。 }
  ExpectTemplateReject('命令替换不能进入扩展名模板', RepoPath,
    'block-extensions', 'zip,$(touch-pwned)');
  ExpectTemplateReject('反引号不能进入扩展名模板', RepoPath,
    'block-extensions', 'zip,`id`');
  ExpectTemplateReject('通配符不能进入扩展名模板', RepoPath,
    'block-extensions', 'zip,*');

  HookResult := nil;
  SvnApplyHookTemplate(RepoPath, 'block-extensions', '.zip;EXE,tar-gz');
  HookText := ReadTextFileUtf8(
    IncludeTrailingPathDelimiter(RepoPath) + 'hooks' + DirectorySeparator +
    'pre-commit');
  AssertTrue('安全扩展名应规范化后写入模板',
    Pos('BLOCK_EXT="zip,exe,tar-gz"', HookText) > 0);

  WriteLn('[PASS] security_path_hook_test');
end.
