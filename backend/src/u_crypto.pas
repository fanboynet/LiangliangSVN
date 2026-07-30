unit u_crypto;

{$mode objfpc}{$H+}
{$codepage UTF8}

interface

uses
  Classes, SysUtils;

const
  { 平台密码使用 PBKDF2-HMAC-SHA256。迭代次数会写入哈希文本，
    后续可以提高新密码的成本，而不影响已有密码校验。 }
  PLATFORM_PASSWORD_ITERATIONS = 210000;

{ 所有会话令牌、CSRF 令牌、密码 salt 和一次性标识都必须来自系统 CSPRNG。
  返回值使用小写十六进制，便于安全放入 Cookie、文件名和 SQLite 文本列。 }
function GenerateSecureToken(const AByteLength: Integer): string;
function NewSalt: string;
function GenerateSecurePassword(const ALength: Integer): string;

{ 新密码固定生成 $llsvn2$ PBKDF2 格式。
  校验函数仍兼容旧 $llsvn1$ SHA-1 格式，并通过 ANeedsUpgrade 通知登录层升级。 }
function BuildPlatformPasswordHash(const APassword: string): string;
function VerifyPlatformPassword(const APassword, AStoredHash: string): Boolean; overload;
function VerifyPlatformPassword(const APassword, AStoredHash: string;
  out ANeedsUpgrade: Boolean): Boolean; overload;
function Pbkdf2Sha256Hex(const APassword, ASalt: RawByteString;
  const AIterations: Integer): string;

{ Apache 密码不再由平台生成无盐 {SHA}。
  这里调用官方 htpasswd 的 bcrypt 模式，密码只通过 stdin 传递。 }
function BuildApacheBcryptPassword(const AHtpasswdBin, AUserName,
  APassword: string; const ACost: Integer): string;
function ApachePasswordScheme(const AStoredHash: string): string;

{ 固定长度令牌和哈希使用常量时间比较，避免明显的逐字符提前退出。 }
function SecureTextEqual(const A, B: string): Boolean;

implementation

uses
  u_command, u_common;

{$IFDEF WINDOWS}
const
  { BCryptGenRandom 使用 Windows 系统首选随机数提供程序，不需要提前创建算法句柄。 }
  BCRYPT_USE_SYSTEM_PREFERRED_RNG = $00000002;

function BCryptGenRandom(hAlgorithm: Pointer; pbBuffer: PByte;
  cbBuffer, dwFlags: Cardinal): LongInt; stdcall; external 'bcrypt.dll';
{$ENDIF}

type
  TSha1Digest = array[0..19] of Byte;
  TSha256Digest = array[0..31] of Byte;

function Rol32(const AValue: LongWord; const ABits: Byte): LongWord;
begin
  Result := (AValue shl ABits) or (AValue shr (32 - ABits));
end;

function Ror32(const AValue: LongWord; const ABits: Byte): LongWord;
begin
  Result := (AValue shr ABits) or (AValue shl (32 - ABits));
end;

function Sha1Raw(const AText: RawByteString): TSha1Digest;
var
  H0, H1, H2, H3, H4: LongWord;
  A, B, C, D, E, F, K, Temp: LongWord;
  W: array[0..79] of LongWord;
  Msg: array of Byte;
  OriginalLen, NewLen, Chunk, I, J: SizeInt;
  BitLen: QWord;
begin
  { SHA-1 只用于读取并迁移历史 $llsvn1$ 平台哈希。
    新密码和 Apache 密码均不会再进入该算法。 }
  OriginalLen := Length(AText);
  NewLen := OriginalLen + 1;
  while (NewLen mod 64) <> 56 do
    Inc(NewLen);
  SetLength(Msg, NewLen + 8);

  if OriginalLen > 0 then
    for I := 0 to OriginalLen - 1 do
      Msg[I] := Ord(AText[I + 1]);
  Msg[OriginalLen] := $80;

  BitLen := QWord(OriginalLen) * 8;
  for I := 0 to 7 do
    Msg[NewLen + I] := Byte((BitLen shr ((7 - I) * 8)) and $FF);

  H0 := $67452301;
  H1 := $EFCDAB89;
  H2 := $98BADCFE;
  H3 := $10325476;
  H4 := $C3D2E1F0;

  Chunk := 0;
  while Chunk < Length(Msg) do
  begin
    for I := 0 to 15 do
    begin
      J := Chunk + I * 4;
      W[I] := (LongWord(Msg[J]) shl 24) or
              (LongWord(Msg[J + 1]) shl 16) or
              (LongWord(Msg[J + 2]) shl 8) or
              LongWord(Msg[J + 3]);
    end;

    for I := 16 to 79 do
      W[I] := Rol32(W[I - 3] xor W[I - 8] xor W[I - 14] xor W[I - 16], 1);

    A := H0;
    B := H1;
    C := H2;
    D := H3;
    E := H4;

    for I := 0 to 79 do
    begin
      if I < 20 then
      begin
        F := (B and C) or ((not B) and D);
        K := $5A827999;
      end
      else if I < 40 then
      begin
        F := B xor C xor D;
        K := $6ED9EBA1;
      end
      else if I < 60 then
      begin
        F := (B and C) or (B and D) or (C and D);
        K := $8F1BBCDC;
      end
      else
      begin
        F := B xor C xor D;
        K := $CA62C1D6;
      end;

      Temp := Rol32(A, 5) + F + E + K + W[I];
      E := D;
      D := C;
      C := Rol32(B, 30);
      B := A;
      A := Temp;
    end;

    H0 := H0 + A;
    H1 := H1 + B;
    H2 := H2 + C;
    H3 := H3 + D;
    H4 := H4 + E;
    Inc(Chunk, 64);
  end;

  Result[0] := Byte((H0 shr 24) and $FF);
  Result[1] := Byte((H0 shr 16) and $FF);
  Result[2] := Byte((H0 shr 8) and $FF);
  Result[3] := Byte(H0 and $FF);
  Result[4] := Byte((H1 shr 24) and $FF);
  Result[5] := Byte((H1 shr 16) and $FF);
  Result[6] := Byte((H1 shr 8) and $FF);
  Result[7] := Byte(H1 and $FF);
  Result[8] := Byte((H2 shr 24) and $FF);
  Result[9] := Byte((H2 shr 16) and $FF);
  Result[10] := Byte((H2 shr 8) and $FF);
  Result[11] := Byte(H2 and $FF);
  Result[12] := Byte((H3 shr 24) and $FF);
  Result[13] := Byte((H3 shr 16) and $FF);
  Result[14] := Byte((H3 shr 8) and $FF);
  Result[15] := Byte(H3 and $FF);
  Result[16] := Byte((H4 shr 24) and $FF);
  Result[17] := Byte((H4 shr 16) and $FF);
  Result[18] := Byte((H4 shr 8) and $FF);
  Result[19] := Byte(H4 and $FF);
end;

function Sha1DigestToHex(const ADigest: TSha1Digest): string;
var
  I: Integer;
begin
  Result := '';
  for I := Low(ADigest) to High(ADigest) do
    Result := Result + LowerCase(IntToHex(ADigest[I], 2));
end;

function Sha256Raw(const AText: RawByteString): TSha256Digest;
const
  RoundConstants: array[0..63] of LongWord = (
    $428A2F98, $71374491, $B5C0FBCF, $E9B5DBA5,
    $3956C25B, $59F111F1, $923F82A4, $AB1C5ED5,
    $D807AA98, $12835B01, $243185BE, $550C7DC3,
    $72BE5D74, $80DEB1FE, $9BDC06A7, $C19BF174,
    $E49B69C1, $EFBE4786, $0FC19DC6, $240CA1CC,
    $2DE92C6F, $4A7484AA, $5CB0A9DC, $76F988DA,
    $983E5152, $A831C66D, $B00327C8, $BF597FC7,
    $C6E00BF3, $D5A79147, $06CA6351, $14292967,
    $27B70A85, $2E1B2138, $4D2C6DFC, $53380D13,
    $650A7354, $766A0ABB, $81C2C92E, $92722C85,
    $A2BFE8A1, $A81A664B, $C24B8B70, $C76C51A3,
    $D192E819, $D6990624, $F40E3585, $106AA070,
    $19A4C116, $1E376C08, $2748774C, $34B0BCB5,
    $391C0CB3, $4ED8AA4A, $5B9CCA4F, $682E6FF3,
    $748F82EE, $78A5636F, $84C87814, $8CC70208,
    $90BEFFFA, $A4506CEB, $BEF9A3F7, $C67178F2
  );
var
  H: array[0..7] of LongWord;
  W: array[0..63] of LongWord;
  Msg: array of Byte;
  A, B, C, D, E, F, G, HH, S0, S1, Ch, Maj, T1, T2: LongWord;
  OriginalLen, NewLen, Chunk, I, J: SizeInt;
  BitLen: QWord;
begin
  OriginalLen := Length(AText);
  NewLen := OriginalLen + 1;
  while (NewLen mod 64) <> 56 do
    Inc(NewLen);
  SetLength(Msg, NewLen + 8);

  if OriginalLen > 0 then
    for I := 0 to OriginalLen - 1 do
      Msg[I] := Ord(AText[I + 1]);
  Msg[OriginalLen] := $80;
  BitLen := QWord(OriginalLen) * 8;
  for I := 0 to 7 do
    Msg[NewLen + I] := Byte((BitLen shr ((7 - I) * 8)) and $FF);

  H[0] := $6A09E667;
  H[1] := $BB67AE85;
  H[2] := $3C6EF372;
  H[3] := $A54FF53A;
  H[4] := $510E527F;
  H[5] := $9B05688C;
  H[6] := $1F83D9AB;
  H[7] := $5BE0CD19;

  Chunk := 0;
  while Chunk < Length(Msg) do
  begin
    for I := 0 to 15 do
    begin
      J := Chunk + I * 4;
      W[I] := (LongWord(Msg[J]) shl 24) or
              (LongWord(Msg[J + 1]) shl 16) or
              (LongWord(Msg[J + 2]) shl 8) or
              LongWord(Msg[J + 3]);
    end;
    for I := 16 to 63 do
    begin
      S0 := Ror32(W[I - 15], 7) xor Ror32(W[I - 15], 18) xor
        (W[I - 15] shr 3);
      S1 := Ror32(W[I - 2], 17) xor Ror32(W[I - 2], 19) xor
        (W[I - 2] shr 10);
      W[I] := W[I - 16] + S0 + W[I - 7] + S1;
    end;

    A := H[0];
    B := H[1];
    C := H[2];
    D := H[3];
    E := H[4];
    F := H[5];
    G := H[6];
    HH := H[7];

    for I := 0 to 63 do
    begin
      S1 := Ror32(E, 6) xor Ror32(E, 11) xor Ror32(E, 25);
      Ch := (E and F) xor ((not E) and G);
      T1 := HH + S1 + Ch + RoundConstants[I] + W[I];
      S0 := Ror32(A, 2) xor Ror32(A, 13) xor Ror32(A, 22);
      Maj := (A and B) xor (A and C) xor (B and C);
      T2 := S0 + Maj;

      HH := G;
      G := F;
      F := E;
      E := D + T1;
      D := C;
      C := B;
      B := A;
      A := T1 + T2;
    end;

    H[0] := H[0] + A;
    H[1] := H[1] + B;
    H[2] := H[2] + C;
    H[3] := H[3] + D;
    H[4] := H[4] + E;
    H[5] := H[5] + F;
    H[6] := H[6] + G;
    H[7] := H[7] + HH;
    Inc(Chunk, 64);
  end;

  for I := 0 to 7 do
  begin
    Result[I * 4] := Byte((H[I] shr 24) and $FF);
    Result[I * 4 + 1] := Byte((H[I] shr 16) and $FF);
    Result[I * 4 + 2] := Byte((H[I] shr 8) and $FF);
    Result[I * 4 + 3] := Byte(H[I] and $FF);
  end;
end;

function Sha256DigestToHex(const ADigest: TSha256Digest): string;
var
  I: Integer;
begin
  Result := '';
  for I := Low(ADigest) to High(ADigest) do
    Result := Result + LowerCase(IntToHex(ADigest[I], 2));
end;

function Sha256DigestToRaw(const ADigest: TSha256Digest): RawByteString;
var
  I: Integer;
begin
  SetLength(Result, Length(ADigest));
  for I := Low(ADigest) to High(ADigest) do
    Result[I + 1] := AnsiChar(ADigest[I]);
end;

function HmacSha256(const AKey, AData: RawByteString): TSha256Digest;
var
  KeyBlock: array[0..63] of Byte;
  KeyDigest, InnerDigest: TSha256Digest;
  InnerData, OuterData, KeyDigestRaw: RawByteString;
  I: Integer;
begin
  FillChar(KeyBlock, SizeOf(KeyBlock), 0);
  if Length(AKey) > SizeOf(KeyBlock) then
  begin
    KeyDigest := Sha256Raw(AKey);
    KeyDigestRaw := Sha256DigestToRaw(KeyDigest);
    for I := 1 to Length(KeyDigestRaw) do
      KeyBlock[I - 1] := Ord(KeyDigestRaw[I]);
  end
  else
  begin
    for I := 1 to Length(AKey) do
      KeyBlock[I - 1] := Ord(AKey[I]);
  end;

  SetLength(InnerData, 64 + Length(AData));
  SetLength(OuterData, 64 + 32);
  for I := 0 to 63 do
  begin
    InnerData[I + 1] := AnsiChar(KeyBlock[I] xor $36);
    OuterData[I + 1] := AnsiChar(KeyBlock[I] xor $5C);
  end;
  if Length(AData) > 0 then
    Move(AData[1], InnerData[65], Length(AData));

  InnerDigest := Sha256Raw(InnerData);
  for I := 0 to 31 do
    OuterData[65 + I] := AnsiChar(InnerDigest[I]);
  Result := Sha256Raw(OuterData);
end;

function Pbkdf2Sha256Digest(const APassword, ASalt: RawByteString;
  const AIterations: Integer): TSha256Digest;
var
  U, Accumulator: TSha256Digest;
  SaltBlock, Previous: RawByteString;
  I, J: Integer;
begin
  if (AIterations < 1) or (AIterations > 2000000) then
    raise Exception.Create('PBKDF2 迭代次数必须在 1 到 2000000 之间。');

  { 当前只派生 32 字节，因此按 PBKDF2 规范计算第一个块 INT_32_BE(1)。 }
  SaltBlock := ASalt;
  SetLength(SaltBlock, Length(ASalt) + 4);
  SaltBlock[Length(SaltBlock) - 3] := #0;
  SaltBlock[Length(SaltBlock) - 2] := #0;
  SaltBlock[Length(SaltBlock) - 1] := #0;
  SaltBlock[Length(SaltBlock)] := #1;

  U := HmacSha256(APassword, SaltBlock);
  Accumulator := U;
  for I := 2 to AIterations do
  begin
    Previous := Sha256DigestToRaw(U);
    U := HmacSha256(APassword, Previous);
    for J := 0 to 31 do
      Accumulator[J] := Accumulator[J] xor U[J];
  end;
  Result := Accumulator;
end;

function Pbkdf2Sha256Hex(const APassword, ASalt: RawByteString;
  const AIterations: Integer): string;
begin
  Result := Sha256DigestToHex(
    Pbkdf2Sha256Digest(APassword, ASalt, AIterations));
end;

function SecureTextEqual(const A, B: string): Boolean;
var
  I: Integer;
  Diff: Byte;
begin
  Result := False;
  if Length(A) <> Length(B) then
    Exit;
  Diff := 0;
  for I := 1 to Length(A) do
    Diff := Diff or (Ord(A[I]) xor Ord(B[I]));
  Result := Diff = 0;
end;

procedure FillSecureRandom(var ABuffer; const ASize: Integer);
{$IFDEF UNIX}
var
  Stream: TFileStream;
{$ENDIF}
begin
  if ASize <= 0 then
    Exit;

  {$IFDEF WINDOWS}
  { Windows Vista 及以上系统通过 CNG 获取密码学安全随机字节。 }
  if BCryptGenRandom(nil, @ABuffer, Cardinal(ASize),
    BCRYPT_USE_SYSTEM_PREFERRED_RNG) <> 0 then
    raise Exception.Create('无法从 Windows CNG 获取安全随机数。');
  {$ELSE}
    {$IFDEF UNIX}
    { Linux/Unix 直接读取内核随机源，失败时必须终止，绝不降级到 Random。 }
    if not FileExists('/dev/urandom') then
      raise Exception.Create('系统缺少 /dev/urandom，无法生成安全随机数。');
    Stream := TFileStream.Create('/dev/urandom', fmOpenRead or fmShareDenyNone);
    try
      Stream.ReadBuffer(ABuffer, ASize);
    finally
      Stream.Free;
    end;
    {$ELSE}
    raise Exception.Create('当前平台没有可用的安全随机数实现。');
    {$ENDIF}
  {$ENDIF}
end;

function GenerateSecureToken(const AByteLength: Integer): string;
var
  RandomBytes: array of Byte;
  I: Integer;
begin
  if (AByteLength < 8) or (AByteLength > 1024) then
    raise Exception.Create('安全随机令牌长度必须在 8 到 1024 字节之间。');

  SetLength(RandomBytes, AByteLength);
  FillSecureRandom(RandomBytes[0], Length(RandomBytes));
  Result := '';
  for I := 0 to High(RandomBytes) do
    Result := Result + LowerCase(IntToHex(RandomBytes[I], 2));
end;

function NewSalt: string;
begin
  { 16 字节 salt 提供 128 位随机熵。 }
  Result := GenerateSecureToken(16);
end;

function GenerateSecurePassword(const ALength: Integer): string;
const
  { 去掉 0/O、1/l/I 等容易看错的字符，同时保留大小写、数字和常用符号。 }
  Alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789!@#%+=_-';
var
  RandomBytes: array[0..63] of Byte;
  I, AcceptedLimit, BatchIndex, BatchSize: Integer;
begin
  if (ALength < 16) or (ALength > 128) then
    raise Exception.Create('安全随机密码长度必须在 16 到 128 位之间。');

  Result := '';
  AcceptedLimit := 256 - (256 mod Length(Alphabet));
  while Length(Result) < ALength do
  begin
    BatchSize := ALength - Length(Result);
    if BatchSize > Length(RandomBytes) then
      BatchSize := Length(RandomBytes);
    FillSecureRandom(RandomBytes[0], BatchSize);

    { 使用拒绝采样消除 Byte 取模造成的字符概率偏差。 }
    for BatchIndex := 0 to BatchSize - 1 do
    begin
      I := RandomBytes[BatchIndex];
      if I >= AcceptedLimit then
        Continue;
      Result := Result + Alphabet[(I mod Length(Alphabet)) + 1];
      if Length(Result) >= ALength then
        Break;
    end;
  end;
end;

function BuildPlatformPasswordHash(const APassword: string): string;
var
  Salt, Digest: string;
begin
  Salt := NewSalt;
  Digest := Pbkdf2Sha256Hex(
    RawByteString(EnsureUtf8String(APassword)),
    RawByteString(Salt),
    PLATFORM_PASSWORD_ITERATIONS);
  Result := '$llsvn2$' + IntToStr(PLATFORM_PASSWORD_ITERATIONS) + '$' +
    Salt + '$' + Digest;
end;

function TakeDelimitedPart(var AText: string; out APart: string): Boolean;
var
  P: Integer;
begin
  P := Pos('$', AText);
  Result := P > 0;
  if not Result then
    Exit;
  APart := Copy(AText, 1, P - 1);
  Delete(AText, 1, P);
end;

function VerifyPlatformPassword(const APassword, AStoredHash: string;
  out ANeedsUpgrade: Boolean): Boolean;
var
  Rest, IterationText, Salt, StoredDigest, CalcDigest: string;
  Iterations, P: Integer;
begin
  Result := False;
  ANeedsUpgrade := False;

  if Pos('$llsvn2$', AStoredHash) = 1 then
  begin
    Rest := Copy(AStoredHash, Length('$llsvn2$') + 1, MaxInt);
    if not TakeDelimitedPart(Rest, IterationText) then
      Exit;
    if not TakeDelimitedPart(Rest, Salt) then
      Exit;
    StoredDigest := Rest;
    if (Pos('$', StoredDigest) > 0) or (Length(Salt) < 16) or
       (Length(StoredDigest) <> 64) then
      Exit;

    Iterations := StrToIntDef(IterationText, 0);
    if (Iterations < 10000) or (Iterations > 2000000) then
      Exit;
    CalcDigest := Pbkdf2Sha256Hex(
      RawByteString(EnsureUtf8String(APassword)),
      RawByteString(Salt),
      Iterations);
    Result := SecureTextEqual(LowerCase(StoredDigest), CalcDigest);
    Exit;
  end;

  if Pos('$llsvn1$', AStoredHash) = 1 then
  begin
    { 旧格式只用于一次兼容登录。校验成功后，数据层会立刻改写为 $llsvn2$。 }
    Rest := Copy(AStoredHash, Length('$llsvn1$') + 1, MaxInt);
    P := Pos('$', Rest);
    if P <= 0 then
      Exit;
    Salt := Copy(Rest, 1, P - 1);
    StoredDigest := Copy(Rest, P + 1, MaxInt);
    if Length(StoredDigest) <> 40 then
      Exit;
    CalcDigest := Sha1DigestToHex(
      Sha1Raw(RawByteString(Salt + ':' + APassword)));
    Result := SecureTextEqual(LowerCase(StoredDigest), CalcDigest);
    ANeedsUpgrade := Result;
  end;
end;

function VerifyPlatformPassword(const APassword, AStoredHash: string): Boolean;
var
  NeedsUpgrade: Boolean;
begin
  Result := VerifyPlatformPassword(APassword, AStoredHash, NeedsUpgrade);
end;

function BuildApacheBcryptPassword(const AHtpasswdBin, AUserName,
  APassword: string; const ACost: Integer): string;
var
  R: TCommandResult;
  InputText: RawByteString;
  OutputLine, Prefix: string;
  P: Integer;
begin
  if not IsSafeKey(AUserName, 2, 64) then
    raise Exception.Create('生成 Apache 密码时用户名格式不合法。');
  if (ACost < 4) or (ACost > 17) then
    raise Exception.Create('htpasswd bcrypt cost 必须在 4 到 17 之间。');
  if not CommandExists(AHtpasswdBin) then
    raise Exception.Create('找不到 htpasswd，无法安全生成 Apache bcrypt 密码：' +
      AHtpasswdBin);
  if (Pos(#0, APassword) > 0) or (Pos(#10, APassword) > 0) or
     (Pos(#13, APassword) > 0) then
    raise Exception.Create('密码不能包含 NUL 或换行字符。');

  { -n 输出到 stdout，-i 从 stdin 单次读取，-B 选择 bcrypt，-C 指定成本。
    明文密码不会出现在命令行、审计日志或异常消息里。 }
  InputText := RawByteString(EnsureUtf8String(APassword)) + #10;
  R := RunCommandWithInput(AHtpasswdBin,
    ['-niB', '-C', IntToStr(ACost), AUserName], InputText);
  if R.ExitCode <> 0 then
    raise Exception.Create('htpasswd 生成 bcrypt 密码失败：' +
      Trim(R.ErrorText + ' ' + R.OutputText));

  OutputLine := Trim(R.OutputText);
  P := Pos(#10, OutputLine);
  if P > 0 then
    OutputLine := Trim(Copy(OutputLine, 1, P - 1));
  Prefix := AUserName + ':';
  if Pos(Prefix, OutputLine) <> 1 then
    raise Exception.Create('htpasswd 返回了无法识别的输出。');
  Result := Copy(OutputLine, Length(Prefix) + 1, MaxInt);
  if (Pos('$2y$', Result) <> 1) and (Pos('$2b$', Result) <> 1) and
     (Pos('$2a$', Result) <> 1) then
    raise Exception.Create('htpasswd 未返回 bcrypt 哈希，已拒绝保存。');
end;

function ApachePasswordScheme(const AStoredHash: string): string;
begin
  if (AStoredHash = '') or (Copy(AStoredHash, 1, 1) = '!') or
     (Copy(AStoredHash, 1, 1) = '*') then
    Exit('disabled');
  if (Pos('$2y$', AStoredHash) = 1) or (Pos('$2b$', AStoredHash) = 1) or
     (Pos('$2a$', AStoredHash) = 1) then
    Exit('bcrypt');
  if Pos('$apr1$', AStoredHash) = 1 then
    Exit('apr1-legacy');
  if Pos('{SHA}', UpperCase(AStoredHash)) = 1 then
    Exit('sha1-legacy');
  Result := 'legacy-or-unknown';
end;

end.
