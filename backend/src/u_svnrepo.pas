unit u_svnrepo;

{$mode objfpc}{$H+}
{$codepage UTF8}

interface

uses
  Classes, SysUtils, fpjson,
  {$IFDEF UNIX}
  BaseUnix,
  {$ENDIF}
  u_command, u_common;

{ SVN 仓库浏览服务。
  第一版浏览能力通过 svnlook 调用本地仓库，避免直接解析 SVN 仓库内部文件格式。 }

function SvnYoungest(const ASvnLookBin, ARepoPath: string): TJSONObject;
function SvnTree(const ASvnLookBin, ARepoPath, APath, ARevision: string): TJSONObject;
function SvnCat(const ASvnLookBin, ARepoPath, APath, ARevision: string; const AMaxTextBytes: Integer): TJSONObject;
function SvnCatRaw(const ASvnLookBin, ARepoPath, APath, ARevision: string): string;
function SvnCatRawBytes(const ASvnLookBin, ARepoPath, APath, ARevision: string): RawByteString;
function SvnRevisionInfo(const ASvnLookBin, ARepoPath, ARevision: string): TJSONObject;
function SvnPathHistory(const ASvnLookBin, ARepoPath, APath, ARevision: string; const ALimit: Integer): TJSONObject;
function SvnSearch(const ASvnLookBin, ARepoPath, APath, ARevision, AKeyword: string; const ALimit: Integer): TJSONObject;
function SvnContentSearch(const ASvnLookBin, ARepoPath, APath, ARevision, AKeyword: string;
  const ALimit, AMaxScanFiles, AMaxFileBytes: Integer): TJSONObject;
function SvnLog(const ASvnLookBin, ARepoPath, ARevision: string): TJSONObject;
function SvnChanged(const ASvnLookBin, ARepoPath, ARevision: string): TJSONObject;
function SvnDiff(const ASvnLookBin, ARepoPath, ARevision: string; const AMaxTextBytes: Integer): TJSONObject;
function SvnPathDiff(const ASvnLookBin, ARepoPath, APath, ARevision: string; const AMaxTextBytes: Integer): TJSONObject;
function SvnBlame(const ASvnBin, ARepoPath, APath, ARevision: string; const AMaxLines: Integer): TJSONObject;
function SvnCreateRepository(const ASvnAdminBin, ARepoRoot, ARepoKey, ARepoPath: string): string;
function SvnFixRepositoryPermissions(const ARepoPath, AOwner, AGroup, AChmodSpec: string): string;
function SvnBackupRepository(const ASvnAdminBin, ARepoRoot, ARepoPath,
  ABackupRoot, ARepoKey: string): TJSONObject;
function SvnRestoreBackup(const ASvnAdminBin, ARepoRoot, ABackupRoot,
  ABackupPath, ARepoKey: string): string;
function SvnListBackups(const ABackupRoot: string): TJSONArray;
function SvnApplyHookTemplate(const ARepoPath, ATemplate, AParam: string): string;
function SvnHookStatus(const ARepoPath: string): TJSONObject;
function SvnReadHook(const ARepoPath, AHookName: string; const AMaxBytes: Integer): TJSONObject;
function SvnWriteHook(const ARepoPath, AHookName, AContent: string;
  const AMaxBytes: Integer): TJSONObject;
function SvnDisableHook(const ARepoPath, AHookName: string): TJSONObject;
function SvnDeleteHook(const ARepoPath, AHookName: string): TJSONObject;

implementation

const
  CP_GBK = 936;

type
  TDecodedSvnText = record
    Text: string;
    Encoding: string;
  end;

procedure EnsureRepositoryPathSafe(const ARepoPath: string);
begin
  if not DirectoryExists(ARepoPath) then
    raise Exception.Create('仓库路径不存在：' + ARepoPath);
  if PathEntryIsSymbolicLink(ARepoPath) then
    raise Exception.Create('仓库路径不能是符号链接：' + ARepoPath);
  { SVN 的关键目录也不能被替换为指向仓库外的符号链接。 }
  if (not FileExists(IncludeTrailingPathDelimiter(ARepoPath) + 'format')) or
     PathEntryIsSymbolicLink(IncludeTrailingPathDelimiter(ARepoPath) + 'format') or
     (not DirectoryExists(IncludeTrailingPathDelimiter(ARepoPath) + 'db')) or
     PathEntryIsSymbolicLink(IncludeTrailingPathDelimiter(ARepoPath) + 'db') or
     (not DirectoryExists(IncludeTrailingPathDelimiter(ARepoPath) + 'conf')) or
     PathEntryIsSymbolicLink(IncludeTrailingPathDelimiter(ARepoPath) + 'conf') then
    raise Exception.Create('仓库结构不完整或包含不安全的关键符号链接：' + ARepoPath);
end;

procedure EnsureSvnLookReady(const ASvnLookBin, ARepoPath: string);
begin
  if not CommandExists(ASvnLookBin) then
    raise Exception.Create('找不到 SVN 命令：' + ASvnLookBin);
  EnsureRepositoryPathSafe(ARepoPath);
end;

procedure EnsureCommandOk(const AResult: TCommandResult; const AAction: string);
begin
  if AResult.ExitCode <> 0 then
    raise Exception.Create(AAction + ' 失败：' + Trim(AResult.OutputText + ' ' + AResult.ErrorText));
end;

function RevisionArgs(const ARevision: string): TStringList;
begin
  Result := TStringList.Create;
  if (ARevision <> '') and (UpperCase(ARevision) <> 'HEAD') then
  begin
    Result.Add('-r');
    Result.Add(ARevision);
  end;
end;

function RunSvnLook(const ASvnLookBin: string; AArgs: TStringList): TCommandResult;
var
  Args: array of string;
  I: Integer;
begin
  SetLength(Args, AArgs.Count);
  for I := 0 to AArgs.Count - 1 do
    Args[I] := AArgs[I];
  Result := RunCommand(ASvnLookBin, Args);
end;

function RunSvnLookRaw(const ASvnLookBin: string; AArgs: TStringList): TCommandRawResult;
var
  Args: array of string;
  I: Integer;
begin
  SetLength(Args, AArgs.Count);
  for I := 0 to AArgs.Count - 1 do
    Args[I] := AArgs[I];
  Result := RunCommandRaw(ASvnLookBin, Args);
end;

function IsUtf8Continuation(const B: Byte): Boolean;
begin
  Result := (B and $C0) = $80;
end;

function IsValidUtf8Raw(const AValue: RawByteString): Boolean;
var
  I, L: Integer;
  B1, B2, B3, B4: Byte;
begin
  { 用严格 UTF-8 校验区分 UTF-8 文件和常见 GBK 文件。
    ASCII 是合法 UTF-8；GBK 中文字节通常无法通过这里。 }
  Result := False;
  I := 1;
  L := Length(AValue);
  while I <= L do
  begin
    B1 := Ord(AValue[I]);
    if B1 < $80 then
    begin
      Inc(I);
      Continue;
    end;

    if (B1 >= $C2) and (B1 <= $DF) then
    begin
      if I + 1 > L then Exit;
      B2 := Ord(AValue[I + 1]);
      if not IsUtf8Continuation(B2) then Exit;
      Inc(I, 2);
      Continue;
    end;

    if (B1 >= $E0) and (B1 <= $EF) then
    begin
      if I + 2 > L then Exit;
      B2 := Ord(AValue[I + 1]);
      B3 := Ord(AValue[I + 2]);
      if not IsUtf8Continuation(B3) then Exit;
      if B1 = $E0 then
      begin
        if not ((B2 >= $A0) and (B2 <= $BF)) then Exit;
      end
      else if B1 = $ED then
      begin
        if not ((B2 >= $80) and (B2 <= $9F)) then Exit;
      end
      else if not IsUtf8Continuation(B2) then
        Exit;
      Inc(I, 3);
      Continue;
    end;

    if (B1 >= $F0) and (B1 <= $F4) then
    begin
      if I + 3 > L then Exit;
      B2 := Ord(AValue[I + 1]);
      B3 := Ord(AValue[I + 2]);
      B4 := Ord(AValue[I + 3]);
      if (not IsUtf8Continuation(B3)) or (not IsUtf8Continuation(B4)) then Exit;
      if B1 = $F0 then
      begin
        if not ((B2 >= $90) and (B2 <= $BF)) then Exit;
      end
      else if B1 = $F4 then
      begin
        if not ((B2 >= $80) and (B2 <= $8F)) then Exit;
      end
      else if not IsUtf8Continuation(B2) then
        Exit;
      Inc(I, 4);
      Continue;
    end;

    Exit;
  end;
  Result := True;
end;

function RawToUtf8ByCodePage(const AValue: RawByteString; const ACodePage: TSystemCodePage): string;
var
  LValue: RawByteString;
begin
  LValue := AValue;
  if LValue <> '' then
  begin
    SetCodePage(LValue, ACodePage, False);
    SetCodePage(LValue, CP_UTF8, True);
  end;
  Result := string(LValue);
end;

function DecodeSvnFileText(const AValue: RawByteString): TDecodedSvnText;
var
  Work: RawByteString;
begin
  Work := AValue;
  if (Length(Work) >= 3) and
     (Ord(Work[1]) = $EF) and (Ord(Work[2]) = $BB) and (Ord(Work[3]) = $BF) then
  begin
    Delete(Work, 1, 3);
    Result.Text := Utf8RawToString(Work);
    Result.Encoding := 'UTF-8 BOM';
    Exit;
  end;

  if IsValidUtf8Raw(Work) then
  begin
    Result.Text := Utf8RawToString(Work);
    Result.Encoding := 'UTF-8';
    Exit;
  end;

  { 当前优先解决 Java/配置文件常见 GBK 中文乱码。
    如果后续遇到 Shift_JIS、Big5 等编码，可在这里继续扩展候选列表。 }
  try
    Result.Text := RawToUtf8ByCodePage(Work, CP_GBK);
    Result.Encoding := 'GBK';
  except
    Result.Text := Utf8RawToString(Work);
    Result.Encoding := 'Unknown';
  end;
end;

procedure EnsureRawCommandOk(const AResult: TCommandRawResult; const AAction: string);
var
  ErrText: TDecodedSvnText;
begin
  if AResult.ExitCode <> 0 then
  begin
    ErrText := DecodeSvnFileText(AResult.OutputRaw + RawByteString(' ') + AResult.ErrorRaw);
    raise Exception.Create(AAction + ' 失败：' + Trim(ErrText.Text));
  end;
end;

function EnsureLeadingSlash(const APath: string): string;
begin
  { svnlook --full-paths 输出不带开头 /，前端和权限规则统一使用 / 开头的 SVN 路径。 }
  Result := StringReplace(Trim(APath), '\', '/', [rfReplaceAll]);
  if Result = '' then
    Result := '/';
  if Result[1] <> '/' then
    Result := '/' + Result;
end;

function StripTrailingSvnSlash(const APath: string): string;
begin
  Result := APath;
  while (Length(Result) > 1) and (Result[Length(Result)] = '/') do
    Delete(Result, Length(Result), 1);
end;

function SvnPathBaseName(const APath: string): string;
var
  WorkPath: string;
  P: Integer;
begin
  { ExtractFileName 在 Windows 编译验证时按反斜杠识别路径。
    SVN 路径永远使用 /，因此这里自己取最后一段名称，保证 Linux/Windows 验证一致。 }
  WorkPath := StripTrailingSvnSlash(EnsureLeadingSlash(APath));
  if WorkPath = '/' then
    Exit('/');
  P := Length(WorkPath);
  while (P > 0) and (WorkPath[P] <> '/') do
    Dec(P);
  Result := Copy(WorkPath, P + 1, MaxInt);
end;

function IsDirectChildSvnPath(const AParentPath, AItemPath: string): Boolean;
var
  ParentPath, ItemPath, ComparePath, Rest: string;
begin
  ParentPath := StripTrailingSvnSlash(NormalizeSvnPath(AParentPath));
  ItemPath := EnsureLeadingSlash(AItemPath);
  ComparePath := StripTrailingSvnSlash(ItemPath);
  if ComparePath = ParentPath then
    Exit(False);

  if ParentPath = '/' then
  begin
    Rest := Copy(ComparePath, 2, MaxInt);
    Exit((Rest <> '') and (Pos('/', Rest) = 0));
  end;

  if Pos(ParentPath + '/', ComparePath) <> 1 then
    Exit(False);
  Rest := Copy(ComparePath, Length(ParentPath) + 2, MaxInt);
  Result := (Rest <> '') and (Pos('/', Rest) = 0);
end;

function SvnYoungest(const ASvnLookBin, ARepoPath: string): TJSONObject;
var
  Args: TStringList;
  R: TCommandResult;
begin
  EnsureSvnLookReady(ASvnLookBin, ARepoPath);
  Args := TStringList.Create;
  try
    Args.Add('youngest');
    Args.Add(ARepoPath);
    R := RunSvnLook(ASvnLookBin, Args);
    EnsureCommandOk(R, '读取最新版本号');

    Result := TJSONObject.Create;
    Result.Add('youngest', Trim(R.OutputText));
  finally
    Args.Free;
  end;
end;

function SvnTree(const ASvnLookBin, ARepoPath, APath, ARevision: string): TJSONObject;
var
  Args, Lines: TStringList;
  R: TCommandResult;
  Items: TJSONArray;
  Obj: TJSONObject;
  I: Integer;
  LineText, ItemPath, NormalizedPath: string;
  IsDir: Boolean;
begin
  EnsureSvnLookReady(ASvnLookBin, ARepoPath);
  Args := RevisionArgs(ARevision);
  Lines := TStringList.Create;
  try
    Args.Insert(0, 'tree');
    Args.Add('--full-paths');
    Args.Add('--non-recursive');
    Args.Add(ARepoPath);
    NormalizedPath := NormalizeSvnPath(APath);
    if NormalizedPath <> '/' then
      Args.Add(Copy(StripTrailingSvnSlash(NormalizedPath), 2, MaxInt));

    R := RunSvnLook(ASvnLookBin, Args);
    EnsureCommandOk(R, '读取仓库目录树');

    Lines.Text := R.OutputText;
    Items := TJSONArray.Create;
    for I := 0 to Lines.Count - 1 do
    begin
      LineText := Trim(Lines[I]);
      if LineText = '' then
        Continue;
      ItemPath := EnsureLeadingSlash(LineText);
      if not IsDirectChildSvnPath(NormalizedPath, ItemPath) then
        Continue;
      IsDir := (Length(LineText) > 0) and (LineText[Length(LineText)] = '/');
      Obj := TJSONObject.Create;
      Obj.Add('path', ItemPath);
      Obj.Add('name', SvnPathBaseName(ItemPath));
      Obj.Add('isDir', IsDir);
      if IsDir then
        Obj.Add('kind', 'dir')
      else
        Obj.Add('kind', 'file');
      Items.Add(Obj);
    end;

    Result := TJSONObject.Create;
    Result.Add('path', NormalizedPath);
    Result.Add('revision', ARevision);
    Result.Add('items', Items);
    Result.Add('raw', R.OutputText);
  finally
    Lines.Free;
    Args.Free;
  end;
end;

function IsBinaryContent(const AText: RawByteString): Boolean;
begin
  Result := Pos(#0, AText) > 0;
end;

function SvnCat(const ASvnLookBin, ARepoPath, APath, ARevision: string; const AMaxTextBytes: Integer): TJSONObject;
var
  Args: TStringList;
  R: TCommandRawResult;
  Decoded: TDecodedSvnText;
  TooLarge, IsBinary: Boolean;
begin
  EnsureSvnLookReady(ASvnLookBin, ARepoPath);
  Args := RevisionArgs(ARevision);
  try
    Args.Insert(0, 'cat');
    Args.Add(ARepoPath);
    Args.Add(Copy(NormalizeSvnPath(APath), 2, MaxInt));

    R := RunSvnLookRaw(ASvnLookBin, Args);
    EnsureRawCommandOk(R, '读取文件内容');
    TooLarge := (AMaxTextBytes > 0) and (Length(R.OutputRaw) > AMaxTextBytes);
    IsBinary := IsBinaryContent(R.OutputRaw);

    Result := TJSONObject.Create;
    Result.Add('path', NormalizeSvnPath(APath));
    Result.Add('revision', ARevision);
    Result.Add('tooLarge', TooLarge);
    Result.Add('isBinary', IsBinary);
    Result.Add('size', Length(R.OutputRaw));
    if TooLarge or IsBinary then
    begin
      Result.Add('encoding', '');
      Result.Add('content', '')
    end
    else
    begin
      Decoded := DecodeSvnFileText(R.OutputRaw);
      Result.Add('encoding', Decoded.Encoding);
      Result.Add('content', Decoded.Text);
    end;
  finally
    Args.Free;
  end;
end;

function SvnCatRaw(const ASvnLookBin, ARepoPath, APath, ARevision: string): string;
var
  Decoded: TDecodedSvnText;
begin
  Decoded := DecodeSvnFileText(SvnCatRawBytes(ASvnLookBin, ARepoPath, APath, ARevision));
  Result := Decoded.Text;
end;

function SvnCatRawBytes(const ASvnLookBin, ARepoPath, APath, ARevision: string): RawByteString;
var
  Args: TStringList;
  R: TCommandRawResult;
begin
  { 该接口用于 Web Interface 的“原始文件/下载”入口。
    这里保留 svnlook cat 输出的原始字节，避免下载时破坏 GBK 或二进制内容。 }
  EnsureSvnLookReady(ASvnLookBin, ARepoPath);
  Args := RevisionArgs(ARevision);
  try
    Args.Insert(0, 'cat');
    Args.Add(ARepoPath);
    Args.Add(Copy(NormalizeSvnPath(APath), 2, MaxInt));

    R := RunSvnLookRaw(ASvnLookBin, Args);
    EnsureRawCommandOk(R, '读取原始文件内容');
    Result := R.OutputRaw;
  finally
    Args.Free;
  end;
end;

function SvnRevisionInfo(const ASvnLookBin, ARepoPath, ARevision: string): TJSONObject;
var
  Args, Lines: TStringList;
  R: TCommandResult;
  I: Integer;
  LogText: string;
begin
  EnsureSvnLookReady(ASvnLookBin, ARepoPath);
  Args := RevisionArgs(ARevision);
  Lines := TStringList.Create;
  try
    Args.Insert(0, 'info');
    Args.Add(ARepoPath);

    R := RunSvnLook(ASvnLookBin, Args);
    EnsureCommandOk(R, '读取修订信息');
    Lines.Text := R.OutputText;

    LogText := '';
    for I := 3 to Lines.Count - 1 do
    begin
      if LogText <> '' then
        LogText := LogText + LineEnding;
      LogText := LogText + Lines[I];
    end;

    Result := TJSONObject.Create;
    Result.Add('revision', ARevision);
    Result.Add('author', '');
    Result.Add('date', '');
    Result.Add('logSize', 0);
    if Lines.Count > 0 then
      JsonSetStr(Result, 'author', Lines[0]);
    if Lines.Count > 1 then
      JsonSetStr(Result, 'date', Lines[1]);
    if Lines.Count > 2 then
      JsonSetInt(Result, 'logSize', StrToIntDef(Trim(Lines[2]), 0));
    Result.Add('log', LogText);
    Result.Add('raw', R.OutputText);
  finally
    Lines.Free;
    Args.Free;
  end;
end;

function FirstTokenIsRevision(const ALine: string; out ARevision, ARest: string): Boolean;
var
  I: Integer;
  WorkLine: string;
begin
  Result := False;
  ARevision := '';
  ARest := '';
  WorkLine := Trim(ALine);
  if WorkLine = '' then
    Exit;

  I := 1;
  while (I <= Length(WorkLine)) and (WorkLine[I] in ['0'..'9']) do
  begin
    ARevision := ARevision + WorkLine[I];
    Inc(I);
  end;

  if ARevision = '' then
    Exit;
  ARest := Trim(Copy(WorkLine, I, MaxInt));
  Result := True;
end;

function SvnPathHistory(const ASvnLookBin, ARepoPath, APath, ARevision: string; const ALimit: Integer): TJSONObject;
var
  Args, Lines: TStringList;
  R: TCommandResult;
  Items: TJSONArray;
  Obj, InfoObj: TJSONObject;
  I, LimitValue: Integer;
  RevText, PathText, LogText: string;
begin
  EnsureSvnLookReady(ASvnLookBin, ARepoPath);
  Args := RevisionArgs(ARevision);
  Lines := TStringList.Create;
  try
    Args.Insert(0, 'history');
    Args.Add(ARepoPath);
    if NormalizeSvnPath(APath) <> '/' then
      Args.Add(Copy(NormalizeSvnPath(APath), 2, MaxInt));

    R := RunSvnLook(ASvnLookBin, Args);
    EnsureCommandOk(R, '读取路径历史');
    Lines.Text := R.OutputText;

    LimitValue := ALimit;
    if LimitValue <= 0 then
      LimitValue := 30;
    if LimitValue > 100 then
      LimitValue := 100;

    Items := TJSONArray.Create;
    for I := 0 to Lines.Count - 1 do
    begin
      if Items.Count >= LimitValue then
        Break;
      if not FirstTokenIsRevision(Lines[I], RevText, PathText) then
        Continue;

      Obj := TJSONObject.Create;
      Obj.Add('revision', RevText);
      Obj.Add('path', EnsureLeadingSlash(PathText));
      Obj.Add('author', '');
      Obj.Add('date', '');
      Obj.Add('log', '');

      { history 只给版本和路径；为了前端可读，按版本补充 svnlook info。
        限制最大条数，避免大路径历史一次查询过慢。 }
      InfoObj := SvnRevisionInfo(ASvnLookBin, ARepoPath, RevText);
      try
        JsonSetStr(Obj, 'author', JsonGetStr(InfoObj, 'author', ''));
        JsonSetStr(Obj, 'date', JsonGetStr(InfoObj, 'date', ''));
        LogText := JsonGetStr(InfoObj, 'log', '');
        JsonSetStr(Obj, 'log', LogText);
      finally
        InfoObj.Free;
      end;

      Items.Add(Obj);
    end;

    Result := TJSONObject.Create;
    Result.Add('path', NormalizeSvnPath(APath));
    Result.Add('revision', ARevision);
    Result.Add('limit', LimitValue);
    Result.Add('items', Items);
    Result.Add('raw', R.OutputText);
  finally
    Lines.Free;
    Args.Free;
  end;
end;

function SvnSearch(const ASvnLookBin, ARepoPath, APath, ARevision, AKeyword: string; const ALimit: Integer): TJSONObject;
var
  Args, Lines: TStringList;
  R: TCommandResult;
  Items: TJSONArray;
  Obj: TJSONObject;
  I, LimitValue, MatchCount: Integer;
  Keyword, LineText, ItemPath, NameText: string;
  IsDir: Boolean;
begin
  EnsureSvnLookReady(ASvnLookBin, ARepoPath);
  Keyword := LowerCase(Trim(AKeyword));
  if Length(Keyword) < 1 then
    raise Exception.Create('搜索关键字不能为空。');

  Args := RevisionArgs(ARevision);
  Lines := TStringList.Create;
  try
    Args.Insert(0, 'tree');
    Args.Add('--full-paths');
    Args.Add(ARepoPath);
    if NormalizeSvnPath(APath) <> '/' then
      Args.Add(Copy(NormalizeSvnPath(APath), 2, MaxInt));

    R := RunSvnLook(ASvnLookBin, Args);
    EnsureCommandOk(R, '搜索仓库路径');
    Lines.Text := R.OutputText;

    LimitValue := ALimit;
    if LimitValue <= 0 then
      LimitValue := 100;
    if LimitValue > 500 then
      LimitValue := 500;

    MatchCount := 0;
    Items := TJSONArray.Create;
    for I := 0 to Lines.Count - 1 do
    begin
      LineText := Trim(Lines[I]);
      if LineText = '' then
        Continue;
      ItemPath := EnsureLeadingSlash(LineText);
      NameText := SvnPathBaseName(ItemPath);
      if (Pos(Keyword, LowerCase(ItemPath)) <= 0) and
         (Pos(Keyword, LowerCase(NameText)) <= 0) then
        Continue;

      Inc(MatchCount);
      if Items.Count >= LimitValue then
        Continue;

      IsDir := (Length(LineText) > 0) and (LineText[Length(LineText)] = '/');
      Obj := TJSONObject.Create;
      Obj.Add('path', ItemPath);
      Obj.Add('name', NameText);
      Obj.Add('isDir', IsDir);
      if IsDir then
        Obj.Add('kind', 'dir')
      else
        Obj.Add('kind', 'file');
      Items.Add(Obj);
    end;

    Result := TJSONObject.Create;
    Result.Add('path', NormalizeSvnPath(APath));
    Result.Add('revision', ARevision);
    Result.Add('keyword', AKeyword);
    Result.Add('limit', LimitValue);
    Result.Add('totalMatches', MatchCount);
    Result.Add('truncated', MatchCount > Items.Count);
    Result.Add('items', Items);
  finally
    Lines.Free;
    Args.Free;
  end;
end;

function SvnFileSize(const ASvnLookBin, ARepoPath, APath, ARevision: string): Int64;
var
  Args: TStringList;
  R: TCommandResult;
begin
  { 全文搜索前先读取文件大小，避免对大文件执行 svnlook cat 后撑爆内存。 }
  EnsureSvnLookReady(ASvnLookBin, ARepoPath);
  Args := RevisionArgs(ARevision);
  try
    Args.Insert(0, 'filesize');
    Args.Add(ARepoPath);
    Args.Add(Copy(NormalizeSvnPath(APath), 2, MaxInt));

    R := RunSvnLook(ASvnLookBin, Args);
    EnsureCommandOk(R, '读取文件大小');
    Result := StrToInt64Def(Trim(R.OutputText), -1);
  finally
    Args.Free;
  end;
end;

function SvnContentSearch(const ASvnLookBin, ARepoPath, APath, ARevision, AKeyword: string;
  const ALimit, AMaxScanFiles, AMaxFileBytes: Integer): TJSONObject;
var
  Args, Lines, ContentLines: TStringList;
  R: TCommandResult;
  Items: TJSONArray;
  Obj, CatObj: TJSONObject;
  I, J, LimitValue, ScanLimit, FileBytesLimit: Integer;
  Keyword, LineText, ItemPath, NameText, ContentLine: string;
  FileSize: Int64;
  CandidateFiles, ScannedFiles, SkippedLarge, SkippedBinary: Integer;
  Truncated: Boolean;
begin
  { 第一版全文搜索以“可控扫描”为目标：
    1. 先用 svnlook tree 获取路径；
    2. 只扫描有限数量的文本文件；
    3. 单文件超过上限直接跳过；
    4. 返回命中行号和片段，不缓存文件内容。 }
  EnsureSvnLookReady(ASvnLookBin, ARepoPath);
  Keyword := LowerCase(Trim(AKeyword));
  if Length(Keyword) < 1 then
    raise Exception.Create('搜索关键字不能为空。');

  LimitValue := ALimit;
  if LimitValue <= 0 then
    LimitValue := 50;
  if LimitValue > 200 then
    LimitValue := 200;

  ScanLimit := AMaxScanFiles;
  if ScanLimit <= 0 then
    ScanLimit := 200;
  if ScanLimit > 1000 then
    ScanLimit := 1000;

  FileBytesLimit := AMaxFileBytes;
  if FileBytesLimit <= 0 then
    FileBytesLimit := 256 * 1024;
  if FileBytesLimit > 1024 * 1024 then
    FileBytesLimit := 1024 * 1024;

  Args := RevisionArgs(ARevision);
  Lines := TStringList.Create;
  ContentLines := TStringList.Create;
  try
    Args.Insert(0, 'tree');
    Args.Add('--full-paths');
    Args.Add(ARepoPath);
    if NormalizeSvnPath(APath) <> '/' then
      Args.Add(Copy(NormalizeSvnPath(APath), 2, MaxInt));

    R := RunSvnLook(ASvnLookBin, Args);
    EnsureCommandOk(R, '全文搜索仓库路径');
    Lines.Text := R.OutputText;

    Items := TJSONArray.Create;
    CandidateFiles := 0;
    ScannedFiles := 0;
    SkippedLarge := 0;
    SkippedBinary := 0;
    Truncated := False;

    for I := 0 to Lines.Count - 1 do
    begin
      LineText := Trim(Lines[I]);
      if LineText = '' then
        Continue;
      if (Length(LineText) > 0) and (LineText[Length(LineText)] = '/') then
        Continue;

      Inc(CandidateFiles);
      if ScannedFiles >= ScanLimit then
      begin
        Truncated := True;
        Continue;
      end;

      ItemPath := EnsureLeadingSlash(LineText);
      NameText := SvnPathBaseName(ItemPath);

      try
        FileSize := SvnFileSize(ASvnLookBin, ARepoPath, ItemPath, ARevision);
      except
        Continue;
      end;

      if (FileSize < 0) or (FileSize > FileBytesLimit) then
      begin
        Inc(SkippedLarge);
        Continue;
      end;

      Inc(ScannedFiles);
      CatObj := SvnCat(ASvnLookBin, ARepoPath, ItemPath, ARevision, FileBytesLimit);
      try
        if JsonGetBool(CatObj, 'tooLarge', False) then
        begin
          Inc(SkippedLarge);
          Continue;
        end;
        if JsonGetBool(CatObj, 'isBinary', False) then
        begin
          Inc(SkippedBinary);
          Continue;
        end;

        ContentLines.Text := JsonGetStr(CatObj, 'content', '');
        for J := 0 to ContentLines.Count - 1 do
        begin
          ContentLine := ContentLines[J];
          if Pos(Keyword, LowerCase(ContentLine)) <= 0 then
            Continue;

          Obj := TJSONObject.Create;
          Obj.Add('path', ItemPath);
          Obj.Add('name', NameText);
          Obj.Add('isDir', False);
          Obj.Add('kind', 'file');
          Obj.Add('lineNo', J + 1);
          Obj.Add('line', ContentLine);
          Obj.Add('size', FileSize);
          Items.Add(Obj);

          if Items.Count >= LimitValue then
          begin
            Truncated := True;
            Break;
          end;
        end;
      finally
        CatObj.Free;
      end;

      if Items.Count >= LimitValue then
        Break;
    end;

    Result := TJSONObject.Create;
    Result.Add('path', NormalizeSvnPath(APath));
    Result.Add('revision', ARevision);
    Result.Add('keyword', AKeyword);
    Result.Add('type', 'content');
    Result.Add('limit', LimitValue);
    Result.Add('maxScanFiles', ScanLimit);
    Result.Add('maxFileBytes', FileBytesLimit);
    Result.Add('candidateFiles', CandidateFiles);
    Result.Add('scannedFiles', ScannedFiles);
    Result.Add('skippedLarge', SkippedLarge);
    Result.Add('skippedBinary', SkippedBinary);
    Result.Add('totalMatches', Items.Count);
    Result.Add('truncated', Truncated);
    Result.Add('items', Items);
  finally
    ContentLines.Free;
    Lines.Free;
    Args.Free;
  end;
end;

function SvnLog(const ASvnLookBin, ARepoPath, ARevision: string): TJSONObject;
var
  Args: TStringList;
  R: TCommandResult;
begin
  EnsureSvnLookReady(ASvnLookBin, ARepoPath);
  Args := RevisionArgs(ARevision);
  try
    Args.Insert(0, 'log');
    Args.Add(ARepoPath);

    R := RunSvnLook(ASvnLookBin, Args);
    EnsureCommandOk(R, '读取提交日志');

    Result := TJSONObject.Create;
    Result.Add('revision', ARevision);
    Result.Add('log', R.OutputText);
  finally
    Args.Free;
  end;
end;

function SvnChanged(const ASvnLookBin, ARepoPath, ARevision: string): TJSONObject;
var
  Args, Lines: TStringList;
  R: TCommandResult;
  Items: TJSONArray;
  Obj: TJSONObject;
  I: Integer;
  LineText: string;
begin
  EnsureSvnLookReady(ASvnLookBin, ARepoPath);
  Args := RevisionArgs(ARevision);
  Lines := TStringList.Create;
  try
    Args.Insert(0, 'changed');
    Args.Add(ARepoPath);

    R := RunSvnLook(ASvnLookBin, Args);
    EnsureCommandOk(R, '读取变更文件');
    Lines.Text := R.OutputText;
    Items := TJSONArray.Create;
    for I := 0 to Lines.Count - 1 do
    begin
      LineText := Trim(Lines[I]);
      if LineText = '' then
        Continue;
      Obj := TJSONObject.Create;
      Obj.Add('action', Trim(Copy(LineText, 1, 4)));
      Obj.Add('path', Trim(Copy(LineText, 5, MaxInt)));
      Items.Add(Obj);
    end;

    Result := TJSONObject.Create;
    Result.Add('revision', ARevision);
    Result.Add('changed', R.OutputText);
    Result.Add('items', Items);
  finally
    Lines.Free;
    Args.Free;
  end;
end;

function SvnDiff(const ASvnLookBin, ARepoPath, ARevision: string; const AMaxTextBytes: Integer): TJSONObject;
var
  Args: TStringList;
  R: TCommandResult;
  TooLarge: Boolean;
begin
  EnsureSvnLookReady(ASvnLookBin, ARepoPath);
  Args := RevisionArgs(ARevision);
  try
    Args.Insert(0, 'diff');
    Args.Add(ARepoPath);

    R := RunSvnLook(ASvnLookBin, Args);
    EnsureCommandOk(R, '读取版本差异');
    TooLarge := (AMaxTextBytes > 0) and (Length(R.OutputText) > AMaxTextBytes);

    Result := TJSONObject.Create;
    Result.Add('revision', ARevision);
    Result.Add('tooLarge', TooLarge);
    Result.Add('size', Length(R.OutputText));
    if TooLarge then
      Result.Add('diff', '')
    else
      Result.Add('diff', R.OutputText);
  finally
    Args.Free;
  end;
end;

function DiffHeaderPath(const ALine: string): string;
const
  HeaderCount = 5;
  Headers: array[0..HeaderCount - 1] of string = (
    'Modified: ', 'Added: ', 'Deleted: ', 'Copied: ', 'Index: '
  );
var
  I: Integer;
begin
  Result := '';
  for I := Low(Headers) to High(Headers) do
  begin
    if Pos(Headers[I], ALine) = 1 then
      Exit(Trim(Copy(ALine, Length(Headers[I]) + 1, MaxInt)));
  end;
end;

function DiffPathMatches(const ASectionPath, ATargetPath: string): Boolean;
var
  SectionPath, TargetPath: string;
begin
  SectionPath := NormalizeSvnPath(ASectionPath);
  TargetPath := NormalizeSvnPath(ATargetPath);
  Result := (SectionPath = TargetPath) or (Pos(TargetPath + '/', SectionPath) = 1);
end;

function FilterDiffByPath(const ADiffText, ATargetPath: string): string;
var
  Lines: TStringList;
  I: Integer;
  LineText, HeaderPath: string;
  KeepSection, SeenSection: Boolean;
begin
  { svnlook diff 不支持按路径参数过滤。
    这里按 diff 段头裁剪，只返回目标路径命中的段，避免普通用户看到未授权文件名。 }
  Result := '';
  Lines := TStringList.Create;
  try
    Lines.Text := ADiffText;
    KeepSection := False;
    SeenSection := False;
    for I := 0 to Lines.Count - 1 do
    begin
      LineText := Lines[I];
      HeaderPath := DiffHeaderPath(LineText);
      if HeaderPath <> '' then
      begin
        SeenSection := True;
        KeepSection := DiffPathMatches(HeaderPath, ATargetPath);
      end;
      if KeepSection then
      begin
        if Result <> '' then
          Result := Result + LineEnding;
        Result := Result + LineText;
      end;
    end;

    { 识别不到段头时不返回全量 diff。
      管理员仍可用原全仓库 diff 按钮查看完整输出。 }
    if not SeenSection then
      Result := '';
  finally
    Lines.Free;
  end;
end;

function SvnPathDiff(const ASvnLookBin, ARepoPath, APath, ARevision: string; const AMaxTextBytes: Integer): TJSONObject;
var
  AllDiff: TJSONObject;
  DiffText: string;
  TooLarge: Boolean;
begin
  AllDiff := SvnDiff(ASvnLookBin, ARepoPath, ARevision, 0);
  try
    DiffText := FilterDiffByPath(JsonGetStr(AllDiff, 'diff', ''), APath);
    TooLarge := (AMaxTextBytes > 0) and (Length(DiffText) > AMaxTextBytes);

    Result := TJSONObject.Create;
    Result.Add('revision', ARevision);
    Result.Add('path', NormalizeSvnPath(APath));
    Result.Add('tooLarge', TooLarge);
    Result.Add('size', Length(DiffText));
    if TooLarge then
      Result.Add('diff', '')
    else
      Result.Add('diff', DiffText);
  finally
    AllDiff.Free;
  end;
end;

function UriPathEncode(const AValue: string): string;
var
  I: Integer;
  C: Byte;
begin
  { svn blame 通过 file:// URL 访问本地仓库。
    URL 路径必须按字节转义，才能兼容空格和中文路径。 }
  Result := '';
  for I := 1 to Length(AValue) do
  begin
    C := Ord(AValue[I]);
    if (AValue[I] in ['A'..'Z']) or (AValue[I] in ['a'..'z']) or
       (AValue[I] in ['0'..'9']) or (AValue[I] in ['-', '_', '.', '~', '/', ':']) then
      Result := Result + AValue[I]
    else
      Result := Result + '%' + IntToHex(C, 2);
  end;
end;

function SvnFileUrl(const ARepoPath, APath: string): string;
var
  LocalPath, RepoPath, RelPath: string;
begin
  RepoPath := StringReplace(ExpandFileName(ARepoPath), '\', '/', [rfReplaceAll]);
  while (Length(RepoPath) > 1) and (RepoPath[Length(RepoPath)] = '/') do
    Delete(RepoPath, Length(RepoPath), 1);

  RelPath := Copy(NormalizeSvnPath(APath), 2, MaxInt);
  if RelPath <> '' then
    LocalPath := RepoPath + '/' + RelPath
  else
    LocalPath := RepoPath;

  {$IFDEF WINDOWS}
  Result := 'file:///' + UriPathEncode(LocalPath);
  {$ELSE}
  Result := 'file://' + UriPathEncode(LocalPath);
  {$ENDIF}
end;

function ParseBlameLine(const ALine: string; out ARevision, AAuthor, AContent: string): Boolean;
var
  I, StartPos: Integer;
begin
  Result := False;
  ARevision := '';
  AAuthor := '';
  AContent := '';

  I := 1;
  while (I <= Length(ALine)) and (ALine[I] <= ' ') do
    Inc(I);
  StartPos := I;
  while (I <= Length(ALine)) and (ALine[I] > ' ') do
    Inc(I);
  ARevision := Copy(ALine, StartPos, I - StartPos);
  if ARevision = '' then
    Exit;

  while (I <= Length(ALine)) and (ALine[I] <= ' ') do
    Inc(I);
  StartPos := I;
  while (I <= Length(ALine)) and (ALine[I] > ' ') do
    Inc(I);
  AAuthor := Copy(ALine, StartPos, I - StartPos);

  while (I <= Length(ALine)) and (ALine[I] <= ' ') do
    Inc(I);
  AContent := Copy(ALine, I, MaxInt);
  Result := True;
end;

function SvnBlame(const ASvnBin, ARepoPath, APath, ARevision: string; const AMaxLines: Integer): TJSONObject;
var
  Args, Lines: TStringList;
  R: TCommandResult;
  Items: TJSONArray;
  Obj: TJSONObject;
  I, MaxLinesValue: Integer;
  RevText, AuthorText, ContentText, TargetUrl: string;
begin
  { svnlook 没有 blame 子命令，因此这里使用官方 svn 客户端读取 file:// 仓库。
    该接口只用于已通过权限校验的单个文件，并限制返回行数，避免超大文件拖慢页面。 }
  if not CommandExists(ASvnBin) then
    raise Exception.Create('找不到 svn 命令：' + ASvnBin);
  EnsureRepositoryPathSafe(ARepoPath);

  MaxLinesValue := AMaxLines;
  if MaxLinesValue <= 0 then
    MaxLinesValue := 2000;
  if MaxLinesValue > 10000 then
    MaxLinesValue := 10000;

  TargetUrl := SvnFileUrl(ARepoPath, APath);
  Args := TStringList.Create;
  Lines := TStringList.Create;
  try
    Args.Add('blame');
    Args.Add('--non-interactive');
    if (ARevision <> '') and (UpperCase(ARevision) <> 'HEAD') then
    begin
      Args.Add('-r');
      Args.Add(ARevision);
    end;
    Args.Add(TargetUrl);

    R := RunSvnLook(ASvnBin, Args);
    EnsureCommandOk(R, '读取文件 Blame');
    Lines.Text := R.OutputText;

    Items := TJSONArray.Create;
    for I := 0 to Lines.Count - 1 do
    begin
      if I >= MaxLinesValue then
        Break;
      if not ParseBlameLine(Lines[I], RevText, AuthorText, ContentText) then
        Continue;

      Obj := TJSONObject.Create;
      Obj.Add('lineNo', I + 1);
      Obj.Add('revision', RevText);
      Obj.Add('author', AuthorText);
      Obj.Add('content', ContentText);
      Items.Add(Obj);
    end;

    Result := TJSONObject.Create;
    Result.Add('path', NormalizeSvnPath(APath));
    Result.Add('revision', ARevision);
    Result.Add('maxLines', MaxLinesValue);
    Result.Add('lineCount', Lines.Count);
    Result.Add('truncated', Lines.Count > MaxLinesValue);
    Result.Add('items', Items);
  finally
    Lines.Free;
    Args.Free;
  end;
end;

function SvnCreateRepository(const ASvnAdminBin, ARepoRoot, ARepoKey, ARepoPath: string): string;
var
  TargetPath: string;
  Args: TStringList;
  R: TCommandResult;
begin
  if not CommandExists(ASvnAdminBin) then
    raise Exception.Create('找不到 svnadmin 命令：' + ASvnAdminBin);
  if not IsSafeKey(ARepoKey, 2, 100) then
    raise Exception.Create('仓库标识只能包含字母、数字、点、下划线和短横线，长度 2-100。');
  if not DirectoryExists(ARepoRoot) then
    raise Exception.Create('仓库根目录不存在：' + ARepoRoot);

  TargetPath := ResolveManagedChildDirectory(ARepoRoot, ARepoKey,
    ARepoPath, False);
  if DirectoryExists(TargetPath) then
    raise Exception.Create('目标仓库目录已经存在：' + TargetPath);

  Args := TStringList.Create;
  try
    Args.Add('create');
    Args.Add(TargetPath);
    R := RunSvnLook(ASvnAdminBin, Args);
    EnsureCommandOk(R, '创建 SVN 仓库');
  finally
    Args.Free;
  end;

  { 创建完成后再次验证目录项和标准仓库结构，避免异常命令或并发替换。 }
  TargetPath := ResolveManagedChildDirectory(ARepoRoot, ARepoKey,
    TargetPath, True);
  EnsureSvnLookReady(ASvnAdminBin, TargetPath);
  Result := TargetPath;
end;

function SvnFixRepositoryPermissions(const ARepoPath, AOwner, AGroup, AChmodSpec: string): string;
var
  OwnerText, GroupText, ChownTarget, MessageText: string;
  R: TCommandResult;
begin
  { Apache mod_dav_svn 通常以 apache 或 www-data 身份访问仓库。
    如果平台进程以 root 创建仓库，必须在创建后把属主/权限调整给 Apache 用户。 }
  Result := '';
  if not DirectoryExists(ARepoPath) then
    raise Exception.Create('仓库路径不存在，无法修正权限：' + ARepoPath);
  if PathEntryIsSymbolicLink(ARepoPath) then
    raise Exception.Create('仓库路径为符号链接，拒绝递归修改属主或权限：' + ARepoPath);

  OwnerText := Trim(AOwner);
  GroupText := Trim(AGroup);
  if (OwnerText <> '') or (GroupText <> '') then
  begin
    if not CommandExists('chown') then
      raise Exception.Create('已配置仓库属主/属组，但找不到 chown 命令。');
    if GroupText <> '' then
      ChownTarget := OwnerText + ':' + GroupText
    else
      ChownTarget := OwnerText;
    if ChownTarget = ':' then
      ChownTarget := '';
    if ChownTarget <> '' then
    begin
      R := RunCommand('chown', ['-R', ChownTarget, ARepoPath]);
      EnsureCommandOk(R, '修正 SVN 仓库属主');
      MessageText := 'chown -R ' + ChownTarget;
    end;
  end;

  if Trim(AChmodSpec) <> '' then
  begin
    if not CommandExists('chmod') then
      raise Exception.Create('已配置仓库权限模式，但找不到 chmod 命令。');
    R := RunCommand('chmod', ['-R', Trim(AChmodSpec), ARepoPath]);
    EnsureCommandOk(R, '修正 SVN 仓库权限');
    if MessageText <> '' then
      MessageText := MessageText + '；';
    MessageText := MessageText + 'chmod -R ' + Trim(AChmodSpec);
  end;

  Result := MessageText;
end;

function SvnBackupRepository(const ASvnAdminBin, ARepoRoot, ARepoPath,
  ABackupRoot, ARepoKey: string): TJSONObject;
var
  SourcePath, TargetPath, BackupName: string;
  Args: TStringList;
  R: TCommandResult;
begin
  if not CommandExists(ASvnAdminBin) then
    raise Exception.Create('找不到 svnadmin 命令：' + ASvnAdminBin);
  if not IsSafeKey(ARepoKey, 2, 100) then
    raise Exception.Create('仓库标识不合法。');
  SourcePath := ResolveManagedChildDirectory(ARepoRoot, ARepoKey,
    ARepoPath, True);
  EnsureSvnLookReady(ASvnAdminBin, SourcePath);

  EnsureDirExists(ABackupRoot);
  BackupName := ARepoKey + '-' + FormatDateTime('yyyymmddhhnnsszzz', Now);
  TargetPath := ResolveManagedChildDirectory(ABackupRoot, BackupName, '', False);
  if DirectoryExists(TargetPath) then
    raise Exception.Create('同名备份目录已经存在，请稍后重试：' + TargetPath);

  Args := TStringList.Create;
  try
    Args.Add('hotcopy');
    Args.Add(SourcePath);
    Args.Add(TargetPath);
    R := RunSvnLook(ASvnAdminBin, Args);
    EnsureCommandOk(R, '备份 SVN 仓库');
  finally
    Args.Free;
  end;

  TargetPath := ResolveManagedChildDirectory(ABackupRoot, BackupName,
    TargetPath, True);
  EnsureSvnLookReady(ASvnAdminBin, TargetPath);

  Result := TJSONObject.Create;
  Result.Add('backupPath', TargetPath);
  Result.Add('repoKey', ARepoKey);
  Result.Add('createdAt', AppNowText);
end;

function SvnRestoreBackup(const ASvnAdminBin, ARepoRoot, ABackupRoot,
  ABackupPath, ARepoKey: string): string;
var
  BackupName, SourcePath, TargetPath: string;
  Args: TStringList;
  R: TCommandResult;
begin
  if not CommandExists(ASvnAdminBin) then
    raise Exception.Create('找不到 svnadmin 命令：' + ASvnAdminBin);
  if not IsSafeKey(ARepoKey, 2, 100) then
    raise Exception.Create('仓库标识只能包含字母、数字、点、下划线和短横线，长度 2-100。');

  BackupName := ExtractFileName(ExcludeTrailingPathDelimiter(
    ExpandFileName(ABackupPath)));
  if not IsSafeKey(BackupName, 1, 255) then
    raise Exception.Create('备份目录名称不合法。');
  { 恢复源只能是 repo_backup_dir 下列表返回的直属目录，不能提交任意本机路径。 }
  SourcePath := ResolveManagedChildDirectory(ABackupRoot, BackupName,
    ABackupPath, True);
  EnsureSvnLookReady(ASvnAdminBin, SourcePath);

  TargetPath := ResolveManagedChildDirectory(ARepoRoot, ARepoKey, '', False);
  if DirectoryExists(TargetPath) then
    raise Exception.Create('恢复目标已经存在：' + TargetPath);

  Args := TStringList.Create;
  try
    Args.Add('hotcopy');
    Args.Add(SourcePath);
    Args.Add(TargetPath);
    R := RunSvnLook(ASvnAdminBin, Args);
    EnsureCommandOk(R, '恢复 SVN 仓库');
  finally
    Args.Free;
  end;

  TargetPath := ResolveManagedChildDirectory(ARepoRoot, ARepoKey,
    TargetPath, True);
  EnsureSvnLookReady(ASvnAdminBin, TargetPath);
  Result := TargetPath;
end;

function SvnListBackups(const ABackupRoot: string): TJSONArray;
var
  SR: TSearchRec;
  Obj: TJSONObject;
  SafePath: string;
begin
  Result := TJSONArray.Create;
  if not DirectoryExists(ABackupRoot) then
    Exit;

  if FindFirst(IncludeTrailingPathDelimiter(ABackupRoot) + '*', faDirectory, SR) = 0 then
  begin
    try
      repeat
        if (SR.Name = '.') or (SR.Name = '..') then
          Continue;
        if (SR.Attr and faDirectory) = 0 then
          Continue;
        if (SR.Attr and faSymLink) <> 0 then
          Continue;
        if not IsSafeKey(SR.Name, 1, 255) then
          Continue;
        try
          { 列表只返回根目录直属、非符号链接且结构完整的 hotcopy。 }
          SafePath := ResolveManagedChildDirectory(ABackupRoot,
            SR.Name, IncludeTrailingPathDelimiter(ABackupRoot) + SR.Name, True);
          EnsureRepositoryPathSafe(SafePath);
        except
          Continue;
        end;
        Obj := TJSONObject.Create;
        Obj.Add('name', SR.Name);
        Obj.Add('path', SafePath);
        Obj.Add('modifiedAt', FormatDateTime('yyyy"-"mm"-"dd"T"hh":"nn":"ss', FileDateToDateTime(SR.Time)));
        Result.Add(Obj);
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  end;
end;

function SafeShellValue(const AValue: string): string;
begin
  if (Pos('''', AValue) > 0) or (Pos(#0, AValue) > 0) or
     (Pos(#10, AValue) > 0) or (Pos(#13, AValue) > 0) then
    raise Exception.Create('Hook 参数包含非法字符。');
  Result := AValue;
end;

function NormalizeBlockedExtensionList(const AValue: string): string;
var
  Parts: TStringList;
  I, J: Integer;
  Item: string;
begin
  Result := '';
  Parts := TStringList.Create;
  try
    { 扩展名会进入可执行 Hook，必须使用正向字符白名单。
      仅拒绝引号或换行仍挡不住双引号中的 $()、反引号和变量展开。 }
    ExtractStrings([',', ';', ' ', #9], [], PChar(Trim(AValue)), Parts);
    if (Parts.Count < 1) or (Parts.Count > 50) then
      raise Exception.Create('禁止扩展名必须填写 1 到 50 项。');

    for I := 0 to Parts.Count - 1 do
    begin
      Item := Trim(Parts[I]);
      while (Item <> '') and (Item[1] = '.') do
        Delete(Item, 1, 1);
      if (Length(Item) < 1) or (Length(Item) > 32) then
        raise Exception.Create('每个禁止扩展名长度必须为 1 到 32 个字符。');
      for J := 1 to Length(Item) do
        if not (Item[J] in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-', '+']) then
          raise Exception.Create('禁止扩展名只能包含字母、数字、下划线、短横线和加号。');

      if Result <> '' then
        Result := Result + ',';
      Result := Result + LowerCase(Item);
    end;
  finally
    Parts.Free;
  end;
end;

function NormalizeHookName(const AHookName: string): string;
begin
  Result := LowerCase(Trim(AHookName));
  if (Result <> 'pre-commit') and (Result <> 'post-commit') then
    raise Exception.Create('当前仅支持管理 pre-commit 和 post-commit Hook。');
end;

function HookFilePath(const ARepoPath, AHookName: string): string;
var
  HookDir: string;
begin
  EnsureRepositoryPathSafe(ARepoPath);
  HookDir := IncludeTrailingPathDelimiter(ARepoPath) + 'hooks';
  if not DirectoryExists(HookDir) then
    raise Exception.Create('仓库 hooks 目录不存在：' + HookDir);
  if PathEntryIsSymbolicLink(HookDir) then
    raise Exception.Create('仓库 hooks 目录不能是符号链接：' + HookDir);

  Result := IncludeTrailingPathDelimiter(HookDir) + NormalizeHookName(AHookName);
  { 已存在的 Hook 本身也不能是符号链接，否则写入会覆盖仓库外文件。 }
  if PathEntryIsSymbolicLink(Result) then
    raise Exception.Create('Hook 文件不能是符号链接：' + Result);
end;

function HookExecutable(const AHookPath: string): Boolean;
begin
  {$IFDEF UNIX}
  Result := fpAccess(PChar(AHookPath), X_OK) = 0;
  {$ELSE}
  { Windows 开发环境没有 Unix 执行位；本地验证时只判断文件存在。 }
  Result := FileExists(AHookPath);
  {$ENDIF}
end;

function HookShebangOk(const AHookPath: string): Boolean;
var
  Stream: TFileStream;
  Prefix: array[0..1] of AnsiChar;
begin
  Result := False;
  if not FileExists(AHookPath) then
    Exit;
  Stream := TFileStream.Create(AHookPath, fmOpenRead or fmShareDenyNone);
  try
    if Stream.Read(Prefix[0], SizeOf(Prefix)) <> SizeOf(Prefix) then
      Exit;
    Result := (Prefix[0] = '#') and (Prefix[1] = '!');
  finally
    Stream.Free;
  end;
end;

function BuildOneHookStatus(const ARepoPath, AHookName: string): TJSONObject;
var
  HookPath, HookDir: string;
  SR: TSearchRec;
  Disabled: TJSONArray;
  Item: TJSONObject;

  procedure CollectBackups(const APattern: string);
  begin
    if DirectoryExists(HookDir) and
       (FindFirst(IncludeTrailingPathDelimiter(HookDir) + APattern, faAnyFile, SR) = 0) then
    begin
      try
        repeat
          if (SR.Attr and faDirectory) <> 0 then
            Continue;
          if (SR.Attr and faSymLink) <> 0 then
            Continue;
          Item := TJSONObject.Create;
          Item.Add('name', SR.Name);
          Item.Add('path', IncludeTrailingPathDelimiter(HookDir) + SR.Name);
          Item.Add('size', SR.Size);
          Item.Add('modifiedAt', FormatDateTime('yyyy"-"mm"-"dd"T"hh":"nn":"ss', FileDateToDateTime(SR.Time)));
          Disabled.Add(Item);
        until FindNext(SR) <> 0;
      finally
        FindClose(SR);
      end;
    end;
  end;
begin
  HookPath := HookFilePath(ARepoPath, AHookName);
  HookDir := ExtractFileDir(HookPath);

  Result := TJSONObject.Create;
  Result.Add('name', NormalizeHookName(AHookName));
  Result.Add('path', HookPath);
  Result.Add('exists', FileExists(HookPath));
  Result.Add('executable', FileExists(HookPath) and HookExecutable(HookPath));
  Result.Add('shebangOk', FileExists(HookPath) and HookShebangOk(HookPath));

  if FileExists(HookPath) and (FindFirst(HookPath, faAnyFile, SR) = 0) then
  begin
    try
      Result.Add('size', SR.Size);
      Result.Add('modifiedAt', FormatDateTime('yyyy"-"mm"-"dd"T"hh":"nn":"ss', FileDateToDateTime(SR.Time)));
    finally
      FindClose(SR);
    end;
  end
  else
  begin
    Result.Add('size', 0);
    Result.Add('modifiedAt', '');
  end;

  Disabled := TJSONArray.Create;
  CollectBackups(NormalizeHookName(AHookName) + '.disabled.*');
  CollectBackups(NormalizeHookName(AHookName) + '.deleted.*');
  Result.Add('disabledBackups', Disabled);
end;

function SvnHookStatus(const ARepoPath: string): TJSONObject;
var
  Items: TJSONArray;
begin
  if not DirectoryExists(ARepoPath) then
    raise Exception.Create('仓库路径不存在：' + ARepoPath);

  Items := TJSONArray.Create;
  Items.Add(BuildOneHookStatus(ARepoPath, 'pre-commit'));
  Items.Add(BuildOneHookStatus(ARepoPath, 'post-commit'));

  Result := TJSONObject.Create;
  Result.Add('repoPath', ARepoPath);
  Result.Add('hooksDir', IncludeTrailingPathDelimiter(ARepoPath) + 'hooks');
  Result.Add('hooks', Items);
end;

function SvnReadHook(const ARepoPath, AHookName: string; const AMaxBytes: Integer): TJSONObject;
var
  HookPath: string;
  SizeValue: Int64;
  SR: TSearchRec;
begin
  if not DirectoryExists(ARepoPath) then
    raise Exception.Create('仓库路径不存在：' + ARepoPath);
  HookPath := HookFilePath(ARepoPath, AHookName);
  if not FileExists(HookPath) then
    raise Exception.Create('Hook 文件不存在：' + HookPath);

  SizeValue := 0;
  if FindFirst(HookPath, faAnyFile, SR) = 0 then
  begin
    try
      SizeValue := SR.Size;
    finally
      FindClose(SR);
    end;
  end;

  Result := TJSONObject.Create;
  Result.Add('name', NormalizeHookName(AHookName));
  Result.Add('path', HookPath);
  Result.Add('size', SizeValue);
  Result.Add('tooLarge', SizeValue > AMaxBytes);
  if SizeValue <= AMaxBytes then
    Result.Add('content', ReadTextFileUtf8(HookPath))
  else
    Result.Add('content', '');
end;

function NormalizeAndValidateHookContent(const AContent: string;
  const AMaxBytes: Integer): string;
var
  I, LineStart, NewLinePos, EffectiveMaxBytes: Integer;
  Shebang: string;
  Raw: RawByteString;
begin
  EffectiveMaxBytes := AMaxBytes;
  if (EffectiveMaxBytes < 1024) or (EffectiveMaxBytes > 1024 * 1024) then
    EffectiveMaxBytes := 256 * 1024;

  if Pos(#0, AContent) > 0 then
    raise Exception.Create('Hook 内容不能包含 NUL 字节。');

  { Linux Hook 统一使用 LF，避免 Windows CRLF 或单独 CR 导致解释器路径异常。 }
  Result := StringReplace(AContent, #13#10, #10, [rfReplaceAll]);
  Result := StringReplace(Result, #13, #10, [rfReplaceAll]);
  if Result = '' then
    raise Exception.Create('Hook 内容不能为空。');

  NewLinePos := Pos(#10, Result);
  if NewLinePos > 0 then
    Shebang := Copy(Result, 1, NewLinePos - 1)
  else
    Shebang := Result;
  if (Length(Shebang) < 3) or (Copy(Shebang, 1, 2) <> '#!') or
     (Shebang[3] <> '/') then
    raise Exception.Create('Hook 第一行必须是使用绝对解释器路径的 shebang，例如 #!/usr/bin/env bash。');
  if Length(Shebang) > 255 then
    raise Exception.Create('Hook shebang 超过 255 字符。');

  LineStart := 1;
  for I := 1 to Length(Result) do
  begin
    if Result[I] <> #10 then
      Continue;
    if I - LineStart > 16384 then
      raise Exception.Create('Hook 单行内容不能超过 16384 字符。');
    LineStart := I + 1;
  end;
  if Length(Result) - LineStart + 1 > 16384 then
    raise Exception.Create('Hook 单行内容不能超过 16384 字符。');

  if Result[Length(Result)] <> #10 then
    Result := Result + #10;
  Raw := RawByteString(EnsureUtf8String(Result));
  if Length(Raw) > EffectiveMaxBytes then
    raise Exception.Create('Hook 内容超过允许上限：' +
      IntToStr(EffectiveMaxBytes) + ' 字节。');
end;

function SvnWriteHook(const ARepoPath, AHookName, AContent: string;
  const AMaxBytes: Integer): TJSONObject;
var
  HookPath, SafeContent: string;
  SizeValue: Int64;
  SR: TSearchRec;
begin
  if not DirectoryExists(ARepoPath) then
    raise Exception.Create('仓库路径不存在：' + ARepoPath);

  HookPath := HookFilePath(ARepoPath, AHookName);
  SafeContent := NormalizeAndValidateHookContent(AContent, AMaxBytes);
  WriteTextFileUtf8(HookPath, SafeContent);

  {$IFDEF UNIX}
  { Hook 文件必须保持可执行权限，否则 SVN 服务端不会调用该脚本。 }
  fpchmod(HookPath, &755);
  {$ENDIF}

  SizeValue := 0;
  if FindFirst(HookPath, faAnyFile, SR) = 0 then
  begin
    try
      SizeValue := SR.Size;
    finally
      FindClose(SR);
    end;
  end;

  Result := TJSONObject.Create;
  Result.Add('name', NormalizeHookName(AHookName));
  Result.Add('path', HookPath);
  Result.Add('size', SizeValue);
  Result.Add('updatedAt', AppNowText);
end;

function SvnDisableHook(const ARepoPath, AHookName: string): TJSONObject;
var
  HookPath, DisabledPath: string;
begin
  if not DirectoryExists(ARepoPath) then
    raise Exception.Create('仓库路径不存在：' + ARepoPath);
  HookPath := HookFilePath(ARepoPath, AHookName);
  if not FileExists(HookPath) then
    raise Exception.Create('Hook 文件不存在：' + HookPath);

  DisabledPath := HookPath + '.disabled.' + FormatDateTime('yyyymmddhhnnss', Now);
  if not RenameFile(HookPath, DisabledPath) then
    raise Exception.Create('禁用 Hook 失败，无法重命名文件：' + HookPath);

  Result := TJSONObject.Create;
  Result.Add('name', NormalizeHookName(AHookName));
  Result.Add('oldPath', HookPath);
  Result.Add('disabledPath', DisabledPath);
end;

function SvnDeleteHook(const ARepoPath, AHookName: string): TJSONObject;
var
  HookPath, DeletedPath: string;
begin
  if not DirectoryExists(ARepoPath) then
    raise Exception.Create('仓库路径不存在：' + ARepoPath);
  HookPath := HookFilePath(ARepoPath, AHookName);
  if not FileExists(HookPath) then
    raise Exception.Create('Hook 文件不存在：' + HookPath);

  { 删除活动 Hook 时保留 .deleted 备份，避免误删生产脚本后无法恢复。}
  DeletedPath := HookPath + '.deleted.' + FormatDateTime('yyyymmddhhnnss', Now);
  if not RenameFile(HookPath, DeletedPath) then
    raise Exception.Create('删除 Hook 失败，无法重命名文件：' + HookPath);

  Result := TJSONObject.Create;
  Result.Add('name', NormalizeHookName(AHookName));
  Result.Add('oldPath', HookPath);
  Result.Add('deletedBackupPath', DeletedPath);
end;

function SvnApplyHookTemplate(const ARepoPath, ATemplate, AParam: string): string;
var
  HookPath, Content: string;
  WriteResult: TJSONObject;
begin
  if not DirectoryExists(ARepoPath) then
    raise Exception.Create('仓库路径不存在：' + ARepoPath);

  if ATemplate = 'require-log' then
  begin
    HookPath := HookFilePath(ARepoPath, 'pre-commit');
    Content :=
      '#!/usr/bin/env bash' + LineEnding +
      'REPOS="$1"' + LineEnding +
      'TXN="$2"' + LineEnding +
      'LOG_MSG="$(svnlook log -t "$TXN" "$REPOS")"' + LineEnding +
      'if [ -z "$(echo "$LOG_MSG" | tr -d ''[:space:]'')" ]; then' + LineEnding +
      '  echo "提交备注不能为空" >&2' + LineEnding +
      '  exit 1' + LineEnding +
      'fi' + LineEnding +
      'exit 0' + LineEnding;
  end
  else if ATemplate = 'max-size' then
  begin
    HookPath := HookFilePath(ARepoPath, 'pre-commit');
    Content :=
      '#!/usr/bin/env bash' + LineEnding +
      'REPOS="$1"' + LineEnding +
      'TXN="$2"' + LineEnding +
      'MAX_BYTES=' + IntToStr(StrToIntDef(AParam, 10485760)) + LineEnding +
      'svnlook changed -t "$TXN" "$REPOS" | while read action path; do' + LineEnding +
      '  case "$action" in A*|U*)' + LineEnding +
      '    size=$(svnlook cat -t "$TXN" "$REPOS" "$path" | wc -c)' + LineEnding +
      '    if [ "$size" -gt "$MAX_BYTES" ]; then' + LineEnding +
      '      echo "文件超过大小限制: $path ($size bytes)" >&2' + LineEnding +
      '      exit 1' + LineEnding +
      '    fi' + LineEnding +
      '  ;; esac' + LineEnding +
      'done' + LineEnding +
      'exit 0' + LineEnding;
  end
  else if ATemplate = 'block-extensions' then
  begin
    HookPath := HookFilePath(ARepoPath, 'pre-commit');
    Content :=
      '#!/usr/bin/env bash' + LineEnding +
      'REPOS="$1"' + LineEnding +
      'TXN="$2"' + LineEnding +
      'BLOCK_EXT="' + NormalizeBlockedExtensionList(AParam) + '"' + LineEnding +
      'svnlook changed -t "$TXN" "$REPOS" | while read action path; do' + LineEnding +
      '  for ext in $(echo "$BLOCK_EXT" | tr "," " "); do' + LineEnding +
      '    case "$path" in *.$ext)' + LineEnding +
      '      echo "禁止提交该扩展名文件: $path" >&2' + LineEnding +
      '      exit 1' + LineEnding +
      '    ;; esac' + LineEnding +
      '  done' + LineEnding +
      'done' + LineEnding +
      'exit 0' + LineEnding;
  end
  else if ATemplate = 'webhook' then
  begin
    HookPath := HookFilePath(ARepoPath, 'post-commit');
    Content :=
      '#!/usr/bin/env bash' + LineEnding +
      'REPOS="$1"' + LineEnding +
      'REV="$2"' + LineEnding +
      'URL=''' + SafeShellValue(AParam) + '''' + LineEnding +
      'AUTHOR="$(svnlook author -r "$REV" "$REPOS")"' + LineEnding +
      'LOG_MSG="$(svnlook log -r "$REV" "$REPOS")"' + LineEnding +
      'curl -sS -X POST "$URL" -H "Content-Type: application/json" ' +
      '-d "{\"revision\":\"$REV\",\"author\":\"$AUTHOR\",\"message\":\"$LOG_MSG\"}" >/dev/null 2>&1 || true' + LineEnding +
      'exit 0' + LineEnding;
  end
  else
    raise Exception.Create('未知 Hook 模板：' + ATemplate);

  WriteResult := SvnWriteHook(ARepoPath, ExtractFileName(HookPath), Content,
    256 * 1024);
  try
    Result := JsonGetStr(WriteResult, 'path', HookPath);
  finally
    WriteResult.Free;
  end;
end;

end.
