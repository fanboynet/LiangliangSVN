unit u_command;

{$mode objfpc}{$H+}
{$codepage UTF8}

interface

uses
  Classes, SysUtils, Process, Pipes,
  {$IFDEF UNIX}
  BaseUnix,
  {$ENDIF}
  u_common;

type
  { 外部命令执行结果。
    统一封装 exit code 和输出，避免各业务模块直接拼接 shell 命令。 }
  TCommandResult = record
    ExitCode: Integer;
    OutputText: string;
    ErrorText: string;
  end;

  { 外部命令原始字节结果。
    仓库文件内容可能是 GBK/UTF-8/二进制，不能在命令层统一按 UTF-8 标记。 }
  TCommandRawResult = record
    ExitCode: Integer;
    OutputRaw: RawByteString;
    ErrorRaw: RawByteString;
  end;

function RunCommand(const AExe: string; const AArgs: array of string): TCommandResult;
function RunCommandWithInput(const AExe: string; const AArgs: array of string;
  const AInput: RawByteString): TCommandResult;
function RunCommandRaw(const AExe: string; const AArgs: array of string): TCommandRawResult;
function ResolveCommand(const AExe: string): string;
function CommandExists(const AExe: string): Boolean;

implementation

function HasPathPart(const AExe: string): Boolean;
begin
  Result := (Pos('/', AExe) > 0) or (Pos('\', AExe) > 0) or (ExtractFileDrive(AExe) <> '');
end;

function IsExecutableFile(const APath: string): Boolean;
begin
  Result := FileExists(APath);
  {$IFDEF UNIX}
  if Result then
    Result := fpAccess(PChar(APath), X_OK) = 0;
  {$ENDIF}
end;

function ResolveCommand(const AExe: string): string;
var
  Paths, Exts: TStringList;
  I, J: Integer;
  Candidate, ExeName, PathText, ExtText: string;
begin
  Result := '';
  ExeName := Trim(AExe);
  if ExeName = '' then
    Exit;

  { 配置里既允许写 /usr/bin/svnadmin，也允许只写 svnadmin。
    后者需要沿 PATH 查找，避免系统检查通过但业务调用误报“找不到命令”。 }
  if HasPathPart(ExeName) then
  begin
    if IsExecutableFile(ExeName) then
      Result := ExpandFileName(ExeName);
    Exit;
  end;

  Paths := TStringList.Create;
  Exts := TStringList.Create;
  try
    Paths.StrictDelimiter := True;
    Paths.Delimiter := PathSeparator;
    Paths.DelimitedText := GetEnvironmentVariable('PATH');

    {$IFDEF WINDOWS}
    ExtText := GetEnvironmentVariable('PATHEXT');
    if ExtText = '' then
      ExtText := '.COM;.EXE;.BAT;.CMD';
    Exts.StrictDelimiter := True;
    Exts.Delimiter := ';';
    Exts.DelimitedText := ExtText;
    if ExtractFileExt(ExeName) <> '' then
      Exts.Insert(0, '');
    {$ELSE}
    Exts.Add('');
    {$ENDIF}

    for I := 0 to Paths.Count - 1 do
    begin
      PathText := Trim(Paths[I]);
      if PathText = '' then
        Continue;
      for J := 0 to Exts.Count - 1 do
      begin
        Candidate := IncludeTrailingPathDelimiter(PathText) + ExeName + Exts[J];
        if IsExecutableFile(Candidate) then
          Exit(Candidate);
      end;
    end;
  finally
    Exts.Free;
    Paths.Free;
  end;
end;

function CommandExists(const AExe: string): Boolean;
begin
  Result := ResolveCommand(AExe) <> '';
end;

function ReadPipeRaw(APipe: TInputPipeStream): RawByteString;
var
  Buffer: array[0..4095] of Byte;
  ReadSize: LongInt;
  Chunk: RawByteString;
begin
  Result := '';
  while APipe.NumBytesAvailable > 0 do
  begin
    ReadSize := APipe.Read(Buffer, SizeOf(Buffer));
    if ReadSize <= 0 then
      Break;
    SetString(Chunk, PAnsiChar(@Buffer[0]), ReadSize);
    Result := Result + Chunk;
  end;
end;

function ReadPipeText(APipe: TInputPipeStream): string;
begin
  Result := Utf8RawToString(ReadPipeRaw(APipe));
end;

function RunCommand(const AExe: string; const AArgs: array of string): TCommandResult;
var
  P: TProcess;
  I: Integer;
  ExePath: string;
begin
  Result.ExitCode := 0;
  Result.OutputText := '';
  Result.ErrorText := '';
  ExePath := ResolveCommand(AExe);
  if ExePath = '' then
    ExePath := AExe;

  P := TProcess.Create(nil);
  try
    P.Executable := ExePath;
    for I := Low(AArgs) to High(AArgs) do
      P.Parameters.Add(AArgs[I]);

    { 只执行固定程序和参数数组，不经过 shell，避免命令注入。 }
    P.Options := [poUsePipes];
    P.Execute;
    while P.Running do
    begin
      Result.OutputText := Result.OutputText + ReadPipeText(P.Output);
      Result.ErrorText := Result.ErrorText + ReadPipeText(P.Stderr);
      Sleep(20);
    end;
    Result.OutputText := Result.OutputText + ReadPipeText(P.Output);
    Result.ErrorText := Result.ErrorText + ReadPipeText(P.Stderr);
    Result.ExitCode := P.ExitStatus;
  finally
    P.Free;
  end;
end;

function RunCommandWithInput(const AExe: string; const AArgs: array of string;
  const AInput: RawByteString): TCommandResult;
var
  P: TProcess;
  I: Integer;
  ExePath: string;
begin
  Result.ExitCode := 0;
  Result.OutputText := '';
  Result.ErrorText := '';
  ExePath := ResolveCommand(AExe);
  if ExePath = '' then
    ExePath := AExe;

  P := TProcess.Create(nil);
  try
    P.Executable := ExePath;
    for I := Low(AArgs) to High(AArgs) do
      P.Parameters.Add(AArgs[I]);

    { 密码等敏感输入只能通过子进程标准输入传递，不能放入命令行参数。
      Linux 的 /proc 和进程列表可能被其他本机用户读取命令行参数。 }
    P.Options := [poUsePipes];
    P.Execute;
    if Length(AInput) > 0 then
      P.Input.WriteBuffer(AInput[1], Length(AInput));
    P.CloseInput;

    while P.Running do
    begin
      Result.OutputText := Result.OutputText + ReadPipeText(P.Output);
      Result.ErrorText := Result.ErrorText + ReadPipeText(P.Stderr);
      Sleep(20);
    end;
    Result.OutputText := Result.OutputText + ReadPipeText(P.Output);
    Result.ErrorText := Result.ErrorText + ReadPipeText(P.Stderr);
    Result.ExitCode := P.ExitStatus;
  finally
    P.Free;
  end;
end;

function RunCommandRaw(const AExe: string; const AArgs: array of string): TCommandRawResult;
var
  P: TProcess;
  I: Integer;
  ExePath: string;
begin
  Result.ExitCode := 0;
  Result.OutputRaw := '';
  Result.ErrorRaw := '';
  ExePath := ResolveCommand(AExe);
  if ExePath = '' then
    ExePath := AExe;

  P := TProcess.Create(nil);
  try
    P.Executable := ExePath;
    for I := Low(AArgs) to High(AArgs) do
      P.Parameters.Add(AArgs[I]);

    { 和文本命令一样不经过 shell；区别只是保留 stdout/stderr 的原始字节。 }
    P.Options := [poUsePipes];
    P.Execute;
    while P.Running do
    begin
      Result.OutputRaw := Result.OutputRaw + ReadPipeRaw(P.Output);
      Result.ErrorRaw := Result.ErrorRaw + ReadPipeRaw(P.Stderr);
      Sleep(20);
    end;
    Result.OutputRaw := Result.OutputRaw + ReadPipeRaw(P.Output);
    Result.ErrorRaw := Result.ErrorRaw + ReadPipeRaw(P.Stderr);
    Result.ExitCode := P.ExitStatus;
  finally
    P.Free;
  end;
end;

end.
