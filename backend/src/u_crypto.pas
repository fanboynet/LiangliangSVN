unit u_crypto;

{$mode objfpc}{$H+}
{$codepage UTF8}

interface

uses
  Classes, SysUtils;

{ 轻量密码与 Apache passwd 辅助函数。
  第一版为了降低部署门槛，使用纯 Pascal 实现 SHA1 和 Base64。
  注意：平台登录密码后续建议升级为 bcrypt/argon2，这里先满足可运行 MVP。 }

function NewSalt: string;
function GenerateSecurePassword(const ALength: Integer): string;
function BuildPlatformPasswordHash(const APassword: string): string;
function VerifyPlatformPassword(const APassword, AStoredHash: string): Boolean;
function BuildApacheShaPassword(const APassword: string): string;

implementation

{$IFDEF WINDOWS}
const
  { BCryptGenRandom 使用 Windows 系统首选随机数提供程序，不需要提前创建算法句柄。 }
  BCRYPT_USE_SYSTEM_PREFERRED_RNG = $00000002;

function BCryptGenRandom(hAlgorithm: Pointer; pbBuffer: PByte;
  cbBuffer, dwFlags: Cardinal): LongInt; stdcall; external 'bcrypt.dll';
{$ENDIF}

type
  TSha1Digest = array[0..19] of Byte;

function Rol32(const AValue: LongWord; const ABits: Byte): LongWord;
begin
  Result := (AValue shl ABits) or (AValue shr (32 - ABits));
end;

function Sha1Raw(const AText: RawByteString): TSha1Digest;
var
  H0, H1, H2, H3, H4: LongWord;
  A, B, C, D, E, F, K, Temp: LongWord;
  W: array[0..79] of LongWord;
  Msg: array of Byte;
  OriginalLen, BitLen: QWord;
  NewLen, Chunk, I, J: Integer;
begin
  { 标准 SHA1 填充：原文 + 0x80 + 0 填充 + 64 位大端长度。 }
  OriginalLen := Length(AText);
  NewLen := OriginalLen + 1;
  while (NewLen mod 64) <> 56 do
    Inc(NewLen);
  SetLength(Msg, NewLen + 8);

  for I := 0 to OriginalLen - 1 do
    Msg[I] := Ord(AText[I + 1]);
  Msg[OriginalLen] := $80;

  BitLen := OriginalLen * 8;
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

function DigestToHex(const ADigest: TSha1Digest): string;
var
  I: Integer;
begin
  Result := '';
  for I := Low(ADigest) to High(ADigest) do
    Result := Result + LowerCase(IntToHex(ADigest[I], 2));
end;

function DigestToBase64(const ADigest: TSha1Digest): string;
const
  Table = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
var
  I: Integer;
  B1, B2, B3: Integer;
begin
  Result := '';
  I := 0;
  while I <= High(ADigest) do
  begin
    B1 := ADigest[I];
    if I + 1 <= High(ADigest) then
      B2 := ADigest[I + 1]
    else
      B2 := -1;
    if I + 2 <= High(ADigest) then
      B3 := ADigest[I + 2]
    else
      B3 := -1;

    Result := Result + Table[(B1 shr 2) + 1];
    if B2 >= 0 then
      Result := Result + Table[(((B1 and 3) shl 4) or (B2 shr 4)) + 1]
    else
      Result := Result + Table[((B1 and 3) shl 4) + 1];

    if B2 >= 0 then
    begin
      if B3 >= 0 then
      begin
        Result := Result + Table[(((B2 and 15) shl 2) or (B3 shr 6)) + 1];
        Result := Result + Table[(B3 and 63) + 1];
      end
      else
      begin
        Result := Result + Table[((B2 and 15) shl 2) + 1];
        Result := Result + '=';
      end;
    end
    else
    begin
      Result := Result + '==';
    end;

    Inc(I, 3);
  end;
end;

function ConstantTextEqual(const A, B: string): Boolean;
var
  I: Integer;
  Diff: Byte;
begin
  { 简单常量时间比较，避免明显的逐字符提前退出。 }
  Result := False;
  if Length(A) <> Length(B) then
    Exit;
  Diff := 0;
  for I := 1 to Length(A) do
    Diff := Diff or (Ord(A[I]) xor Ord(B[I]));
  Result := Diff = 0;
end;

function NewSalt: string;
begin
  Result := LowerCase(IntToHex(Random(MaxInt), 8) + IntToHex(Random(MaxInt), 8));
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
    { Linux/Unix 直接读取内核随机源。若随机源不可用则终止首次账号创建，
      不使用普通伪随机数降级生成管理员密码。 }
    if not FileExists('/dev/urandom') then
      raise Exception.Create('系统缺少 /dev/urandom，无法安全生成首次管理员密码。');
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
  Salt: string;
begin
  Salt := NewSalt;
  Result := '$llsvn1$' + Salt + '$' + DigestToHex(Sha1Raw(RawByteString(Salt + ':' + APassword)));
end;

function VerifyPlatformPassword(const APassword, AStoredHash: string): Boolean;
var
  P: Integer;
  Rest, Salt, StoredDigest, CalcDigest: string;
begin
  Result := False;
  if Pos('$llsvn1$', AStoredHash) <> 1 then
    Exit;

  { 哈希格式为 $llsvn1$salt$hex_digest，这里先去掉固定前缀再拆分。 }
  Rest := Copy(AStoredHash, Length('$llsvn1$') + 1, MaxInt);
  P := Pos('$', Rest);
  if P <= 0 then
    Exit;

  Salt := Copy(Rest, 1, P - 1);
  StoredDigest := Copy(Rest, P + 1, MaxInt);
  CalcDigest := DigestToHex(Sha1Raw(RawByteString(Salt + ':' + APassword)));
  Result := ConstantTextEqual(StoredDigest, CalcDigest);
end;

function BuildApacheShaPassword(const APassword: string): string;
begin
  { Apache htpasswd 支持大括号 SHA 前缀的 sha1/base64 格式，适合作为第一版的免依赖输出格式。 }
  Result := '{SHA}' + DigestToBase64(Sha1Raw(RawByteString(APassword)));
end;

end.
