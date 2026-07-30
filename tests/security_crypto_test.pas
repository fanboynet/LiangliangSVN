program security_crypto_test;

{$mode objfpc}{$H+}
{$codepage UTF8}

uses
  SysUtils, u_crypto;

procedure AssertEqual(const AName, AExpected, AActual: string);
begin
  if AExpected <> AActual then
  begin
    WriteLn('[FAIL] ', AName);
    WriteLn('  expected: ', AExpected);
    WriteLn('  actual:   ', AActual);
    Halt(1);
  end;
end;

procedure AssertTrue(const AName: string; const AValue: Boolean);
begin
  if not AValue then
  begin
    WriteLn('[FAIL] ', AName);
    Halt(1);
  end;
end;

var
  HashText, TokenA, TokenB: string;
  NeedsUpgrade: Boolean;
begin
  { 使用 RFC 兼容测试向量校验纯 Pascal PBKDF2-HMAC-SHA256 实现，
    防止字节序、HMAC 拼接或迭代次数出现实现偏差。 }
  AssertEqual('PBKDF2-SHA256 iteration=1',
    '120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b',
    Pbkdf2Sha256Hex('password', 'salt', 1));
  AssertEqual('PBKDF2-SHA256 iteration=2',
    'ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43',
    Pbkdf2Sha256Hex('password', 'salt', 2));

  HashText := BuildPlatformPasswordHash('Strong-Test-Password#2026');
  AssertTrue('新平台哈希必须使用 llsvn2',
    Pos('$llsvn2$' + IntToStr(PLATFORM_PASSWORD_ITERATIONS) + '$', HashText) = 1);
  AssertTrue('正确密码应通过校验',
    VerifyPlatformPassword('Strong-Test-Password#2026', HashText, NeedsUpgrade));
  AssertTrue('llsvn2 不需要迁移', not NeedsUpgrade);
  AssertTrue('错误密码必须失败',
    not VerifyPlatformPassword('wrong-password', HashText, NeedsUpgrade));

  { 固定历史向量只用于验证 llsvn1 兼容迁移，不允许继续生成这种弱哈希。 }
  AssertTrue('历史 llsvn1 密码应兼容一次登录',
    VerifyPlatformPassword('legacy-pass',
      '$llsvn1$0011223344556677$c8c9eba9984e1ef744ec865c9e00211faf7a1f03',
      NeedsUpgrade));
  AssertTrue('历史 llsvn1 登录后必须标记升级', NeedsUpgrade);

  TokenA := GenerateSecureToken(32);
  TokenB := GenerateSecureToken(32);
  AssertEqual('32 字节令牌应编码为 64 个十六进制字符',
    '64', IntToStr(Length(TokenA)));
  AssertTrue('连续 CSPRNG 令牌不应相同', TokenA <> TokenB);

  WriteLn('[PASS] security_crypto_test');
end.
