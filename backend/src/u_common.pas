unit u_common;

{$mode objfpc}{$H+}
{$codepage UTF8}

interface

uses
  Classes, SysUtils, fpjson;

const
  { 每次交付维护版本都更新这里。前端和系统检查会显示该版本，方便确认服务器是否已升级。 }
  APP_VERSION = 'v1.2.2';

{ 本单元放置跨模块通用函数。
  第一版尽量不引入第三方 Pascal 库；Linux 最终链接仍需要发行版的 GNU 工具链和 glibc 开发文件。 }

function AppNowText: string;
function JoinPathSafe(const ABase, AChild: string): string;
function ReadTextFileUtf8(const AFileName: string): string;
procedure WriteTextFileUtf8(const AFileName, AContent: string);
procedure EnsureDirExists(const ADir: string);
function Utf8RawToString(const AValue: RawByteString): string;
function EnsureUtf8String(const AValue: string): string;
function Base64Utf8ToString(const AValue: string): string;
function UrlEncodeUtf8(const AValue: string; const AKeepSlash: Boolean): string;

function JsonGetStr(AObj: TJSONObject; const AName, ADefault: string): string;
function JsonGetInt(AObj: TJSONObject; const AName: string; const ADefault: Integer): Integer;
function JsonGetBool(AObj: TJSONObject; const AName: string; const ADefault: Boolean): Boolean;
procedure JsonSetStr(AObj: TJSONObject; const AName, AValue: string);
procedure JsonSetInt(AObj: TJSONObject; const AName: string; const AValue: Integer);
procedure JsonSetBool(AObj: TJSONObject; const AName: string; const AValue: Boolean);
procedure JsonReplace(AObj: TJSONObject; const AName: string);

function IsSafeKey(const AValue: string; const AMinLen, AMaxLen: Integer): Boolean;
function PathEntryIsSymbolicLink(const APath: string): Boolean;
function ResolveManagedChildDirectory(const ARoot, AChildName,
  ARequestedPath: string; const AMustExist: Boolean): string;
function NormalizeSvnPath(const APath: string): string;
function BoolText(const AValue: Boolean): string;

implementation

function Base64Value(const C: Char): Integer;
begin
  if (C >= 'A') and (C <= 'Z') then
    Exit(Ord(C) - Ord('A'));
  if (C >= 'a') and (C <= 'z') then
    Exit(Ord(C) - Ord('a') + 26);
  if (C >= '0') and (C <= '9') then
    Exit(Ord(C) - Ord('0') + 52);
  if C = '+' then
    Exit(62);
  if C = '/' then
    Exit(63);
  Result := -1;
end;

function Base64Utf8ToString(const AValue: string): string;
var
  I, V, Bits: Integer;
  Buffer: LongInt;
  Raw: RawByteString;
  C: Char;
begin
  { 前端为规避非 UTF-8 locale 下的 HTTP body 转码问题，会把表单字符串编码成 Base64。
    这里直接还原原始 UTF-8 字节，再交给 Utf8RawToString 标记为 UTF-8。 }
  Raw := '';
  Buffer := 0;
  Bits := 0;
  for I := 1 to Length(AValue) do
  begin
    C := AValue[I];
    if C = '=' then
      Break;
    if C in [' ', #9, #10, #13] then
      Continue;
    V := Base64Value(C);
    if V < 0 then
      raise Exception.Create('非法 Base64 字符。');
    Buffer := (Buffer shl 6) or V;
    Inc(Bits, 6);
    if Bits >= 8 then
    begin
      Dec(Bits, 8);
      Raw := Raw + AnsiChar((Buffer shr Bits) and $FF);
    end;
  end;
  Result := Utf8RawToString(Raw);
end;

function Utf8RawToString(const AValue: RawByteString): string;
var
  LValue: RawByteString;
begin
  { Linux 服务常由 systemd/root 启动，环境变量可能不是 UTF-8。
    这里把“已经是 UTF-8 的字节”显式打上 UTF-8 标记，避免 FPC 按系统代码页转换成问号。 }
  LValue := AValue;
  if LValue <> '' then
    SetCodePage(LValue, CP_UTF8, False);
  Result := string(LValue);
end;

function UrlEncodeUtf8(const AValue: string; const AKeepSlash: Boolean): string;
const
  Hex: array[0..15] of Char = '0123456789ABCDEF';
var
  Raw: RawByteString;
  I: Integer;
  B: Byte;
  C: AnsiChar;
begin
  { 生成 SVN 外链和下载文件名时使用 RFC3986 风格编码。
    这里按 UTF-8 字节逐个转义，保留 / 的场景用于仓库内路径。 }
  Result := '';
  Raw := RawByteString(EnsureUtf8String(AValue));
  for I := 1 to Length(Raw) do
  begin
    C := Raw[I];
    if (C in ['A'..'Z', 'a'..'z', '0'..'9', '-', '.', '_', '~']) or
       (AKeepSlash and (C = '/')) then
      Result := Result + Char(C)
    else
    begin
      B := Ord(C);
      Result := Result + '%' + Hex[B shr 4] + Hex[B and $0F];
    end;
  end;
end;

function EnsureUtf8String(const AValue: string): string;
var
  LValue: RawByteString;
begin
  { 对即将写入 HTTP/文件/数据库的文本再做一次 UTF-8 标记。
    Convert=False 表示不改字节，只纠正运行时的代码页认知。 }
  LValue := RawByteString(AValue);
  if LValue <> '' then
    SetCodePage(LValue, CP_UTF8, False);
  Result := string(LValue);
end;

function AppNowText: string;
begin
  { 使用固定格式，便于日志、审计和 JSON 文件人工排查。 }
  Result := FormatDateTime('yyyy"-"mm"-"dd"T"hh":"nn":"ss', Now);
end;

function JoinPathSafe(const ABase, AChild: string): string;
begin
  { ExpandFileName 会把相对路径规整成绝对路径，避免脚本工作目录变化时找错文件。 }
  if AChild = '' then
    Result := ExpandFileName(ABase)
  else if ExtractFileDrive(AChild) <> '' then
    Result := ExpandFileName(AChild)
  else if (Length(AChild) > 0) and (AChild[1] in ['/', '\']) then
    Result := ExpandFileName(AChild)
  else
    Result := ExpandFileName(IncludeTrailingPathDelimiter(ABase) + AChild);
end;

function ReadTextFileUtf8(const AFileName: string): string;
var
  LStream: TFileStream;
  LBytes: TBytes;
  LRaw: RawByteString;
begin
  Result := '';
  if not FileExists(AFileName) then
    Exit;

  LStream := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyNone);
  try
    SetLength(LBytes, LStream.Size);
    if LStream.Size > 0 then
      LStream.ReadBuffer(LBytes[0], LStream.Size);
    if Length(LBytes) > 0 then
    begin
      SetString(LRaw, PAnsiChar(@LBytes[0]), Length(LBytes));
      Result := Utf8RawToString(LRaw);
    end;
  finally
    LStream.Free;
  end;
end;

procedure WriteTextFileUtf8(const AFileName, AContent: string);
var
  LStream: TFileStream;
  LDir: string;
  LRaw: RawByteString;
begin
  LDir := ExtractFileDir(AFileName);
  if LDir <> '' then
    EnsureDirExists(LDir);

  { 先写入目标文件。后续版本会升级为临时文件 + fsync + 原子替换。 }
  LStream := TFileStream.Create(AFileName, fmCreate);
  try
    if AContent <> '' then
    begin
      LRaw := RawByteString(EnsureUtf8String(AContent));
      LStream.WriteBuffer(Pointer(LRaw)^, Length(LRaw));
    end;
  finally
    LStream.Free;
  end;
end;

procedure EnsureDirExists(const ADir: string);
begin
  if (ADir <> '') and (not DirectoryExists(ADir)) then
    ForceDirectories(ADir);
end;

function JsonGetStr(AObj: TJSONObject; const AName, ADefault: string): string;
begin
  if Assigned(AObj) then
    Result := AObj.Get(AName, ADefault)
  else
    Result := ADefault;
end;

function JsonGetInt(AObj: TJSONObject; const AName: string; const ADefault: Integer): Integer;
begin
  if Assigned(AObj) then
    Result := AObj.Get(AName, ADefault)
  else
    Result := ADefault;
end;

function JsonGetBool(AObj: TJSONObject; const AName: string; const ADefault: Boolean): Boolean;
begin
  if Assigned(AObj) then
    Result := AObj.Get(AName, ADefault)
  else
    Result := ADefault;
end;

procedure JsonReplace(AObj: TJSONObject; const AName: string);
var
  LIndex: Integer;
begin
  LIndex := AObj.IndexOfName(AName);
  if LIndex >= 0 then
    AObj.Delete(LIndex);
end;

procedure JsonSetStr(AObj: TJSONObject; const AName, AValue: string);
begin
  JsonReplace(AObj, AName);
  AObj.Add(AName, AValue);
end;

procedure JsonSetInt(AObj: TJSONObject; const AName: string; const AValue: Integer);
begin
  JsonReplace(AObj, AName);
  AObj.Add(AName, AValue);
end;

procedure JsonSetBool(AObj: TJSONObject; const AName: string; const AValue: Boolean);
begin
  JsonReplace(AObj, AName);
  AObj.Add(AName, AValue);
end;

function IsSafeKey(const AValue: string; const AMinLen, AMaxLen: Integer): Boolean;
var
  I: Integer;
  C: Char;
begin
  Result := False;
  if (Length(AValue) < AMinLen) or (Length(AValue) > AMaxLen) then
    Exit;
  { 单点和双点虽然只含允许字符，但在文件系统中具有目录跳转语义。 }
  if (AValue = '.') or (AValue = '..') then
    Exit;

  for I := 1 to Length(AValue) do
  begin
    C := AValue[I];
    if not (C in ['a'..'z', 'A'..'Z', '0'..'9', '.', '_', '-']) then
      Exit;
  end;

  Result := True;
end;

function NormalizeDirectoryPath(const APath: string): string;
begin
  Result := ExpandFileName(APath);
  { 保留 Unix 根目录和 Windows 盘符根目录，其他路径统一去掉末尾分隔符，
    便于后续进行严格的父目录和相等判断。 }
  while (Length(Result) > 1) and (Result[Length(Result)] in ['/', '\']) do
  begin
    {$IFDEF WINDOWS}
    if (Length(Result) = 3) and (Result[2] = ':') then
      Break;
    {$ENDIF}
    Delete(Result, Length(Result), 1);
  end;
end;

function ManagedPathsEqual(const ALeft, ARight: string): Boolean;
begin
  {$IFDEF WINDOWS}
  { Windows 文件名默认不区分大小写。 }
  Result := SameText(ALeft, ARight);
  {$ELSE}
  { Linux 文件名区分大小写，不能用 SameText 放宽边界。 }
  Result := ALeft = ARight;
  {$ENDIF}
end;

function IsFileSystemRootPath(const APath: string): Boolean;
begin
  Result := (APath = '/') or (APath = '\');
  {$IFDEF WINDOWS}
  Result := Result or
    ((Length(APath) = 3) and (APath[2] = ':') and
     (APath[3] in ['/', '\']));
  {$ENDIF}
end;

function PathEntryIsSymbolicLink(const APath: string): Boolean;
var
  SR: TSearchRec;
begin
  Result := False;
  if Trim(APath) = '' then
    Exit;

  { FindFirst 在 Linux 上读取目录项本身的 faSymLink 标志，不会把链接目标
    当成普通目录；因此也能阻止 repo_root/repoKey 指向根目录外。 }
  if FindFirst(APath, faAnyFile or faSymLink, SR) = 0 then
  begin
    try
      Result := (SR.Attr and faSymLink) <> 0;
    finally
      FindClose(SR);
    end;
  end;
end;

function PathEntryExists(const APath: string): Boolean;
var
  SR: TSearchRec;
begin
  Result := DirectoryExists(APath) or FileExists(APath);
  if Result then
    Exit;

  { broken symlink 的目标不存在，但目录项本身仍存在，也必须纳入拒绝范围。 }
  if FindFirst(APath, faAnyFile or faSymLink, SR) = 0 then
  begin
    FindClose(SR);
    Result := True;
  end;
end;

function ResolveManagedChildDirectory(const ARoot, AChildName,
  ARequestedPath: string; const AMustExist: Boolean): string;
var
  RootPath, ExpectedPath, CandidatePath, ParentPath: string;
begin
  if Trim(ARoot) = '' then
    raise Exception.Create('受管目录根路径不能为空。');
  if not IsSafeKey(AChildName, 1, 255) then
    raise Exception.Create('受管目录名称包含非法字符或目录跳转标识：' + AChildName);

  RootPath := NormalizeDirectoryPath(ARoot);
  if IsFileSystemRootPath(RootPath) then
    raise Exception.Create('受管目录根路径不能直接配置为文件系统根目录：' + RootPath);
  if PathEntryExists(RootPath) and (not DirectoryExists(RootPath)) then
    raise Exception.Create('受管目录根路径不是目录：' + RootPath);

  ExpectedPath := NormalizeDirectoryPath(
    IncludeTrailingPathDelimiter(RootPath) + AChildName);
  if Trim(ARequestedPath) = '' then
    CandidatePath := ExpectedPath
  else
    CandidatePath := NormalizeDirectoryPath(ARequestedPath);

  { 不能只检查字符串前缀，否则 /var/svn2 会被误判为 /var/svn 的子目录。
    这里同时要求完整路径相等且父目录正好是配置根目录。 }
  ParentPath := NormalizeDirectoryPath(ExtractFileDir(CandidatePath));
  if (not ManagedPathsEqual(CandidatePath, ExpectedPath)) or
     (not ManagedPathsEqual(ParentPath, RootPath)) then
    raise Exception.Create('受管目录路径越界，必须是根目录的直属子目录：' +
      ExpectedPath);

  if PathEntryIsSymbolicLink(CandidatePath) then
    raise Exception.Create('受管目录不能是符号链接：' + CandidatePath);
  if PathEntryExists(CandidatePath) and (not DirectoryExists(CandidatePath)) then
    raise Exception.Create('受管目录路径已被非目录文件占用：' + CandidatePath);
  if AMustExist and (not DirectoryExists(CandidatePath)) then
    raise Exception.Create('受管目录不存在：' + CandidatePath);

  Result := CandidatePath;
end;

function NormalizeSvnPath(const APath: string): string;
var
  LPath: string;
begin
  LPath := Trim(StringReplace(APath, '\', '/', [rfReplaceAll]));
  if LPath = '' then
    LPath := '/';
  if LPath[1] <> '/' then
    LPath := '/' + LPath;
  while Pos('//', LPath) > 0 do
    LPath := StringReplace(LPath, '//', '/', [rfReplaceAll]);
  Result := LPath;
end;

function BoolText(const AValue: Boolean): string;
begin
  if AValue then
    Result := 'true'
  else
    Result := 'false';
end;

end.
