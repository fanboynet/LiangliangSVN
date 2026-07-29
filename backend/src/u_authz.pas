unit u_authz;

{$mode objfpc}{$H+}
{$codepage UTF8}

interface

uses
  Classes, SysUtils, fpjson, u_common;

{ authz/passwd 生成器。
  第一版以数据库 JSON 为主数据源，生成 SVN 可读取的文本配置。 }

function BuildAuthzText(ARoot: TJSONObject): string;
function BuildPasswdText(ARoot: TJSONObject): string;

implementation

function RootArray(ARoot: TJSONObject; const AName: string): TJSONArray;
begin
  Result := TJSONArray(ARoot.Find(AName));
end;

function FindRepoKey(ARoot: TJSONObject; const ARepoId: Integer): string;
var
  Arr: TJSONArray;
  I: Integer;
  Obj: TJSONObject;
begin
  Result := '';
  Arr := RootArray(ARoot, 'repos');
  for I := 0 to Arr.Count - 1 do
  begin
    Obj := Arr.Objects[I];
    if JsonGetInt(Obj, 'id', 0) = ARepoId then
    begin
      Result := JsonGetStr(Obj, 'repoKey', '');
      Exit;
    end;
  end;
end;

function AuthzSubject(const AType, AKey: string): string;
begin
  if AType = 'group' then
    Result := '@' + AKey
  else if (AType = 'all') or (AType = 'anonymous') then
    Result := '*'
  else
    Result := AKey;
end;

function AuthzAccess(const AAccess: string): string;
begin
  if AAccess = 'none' then
    Result := ''
  else if AAccess = 'r' then
    Result := 'r'
  else if AAccess = 'rw' then
    Result := 'rw'
  else
    Result := '';
end;

procedure AppendSectionRule(ASections: TStringList; const ASection, ARuleLine: string);
var
  Idx: Integer;
begin
  Idx := ASections.IndexOfName(ASection);
  if Idx < 0 then
    ASections.Add(ASection + #9 + ARuleLine)
  else
    ASections.ValueFromIndex[Idx] := ASections.ValueFromIndex[Idx] + LineEnding + ARuleLine;
end;

function BuildAuthzText(ARoot: TJSONObject): string;
var
  OutText, Members: TStringList;
  Sections: TStringList;
  Groups, Rules, MemberArray: TJSONArray;
  GroupObj, RuleObj: TJSONObject;
  I, J: Integer;
  RepoKey, PathText, SectionName, RuleLine: string;
begin
  OutText := TStringList.Create;
  Members := TStringList.Create;
  Sections := TStringList.Create;
  try
    Sections.NameValueSeparator := #9;

    OutText.Add('# 由 LiangliangSVN 自动生成，请不要手工修改。');
    OutText.Add('# 如需调整权限，请在 LiangliangSVN Web UI 中维护。');
    OutText.Add('');
    OutText.Add('[groups]');

    Groups := RootArray(ARoot, 'groups');
    for I := 0 to Groups.Count - 1 do
    begin
      GroupObj := Groups.Objects[I];
      if JsonGetStr(GroupObj, 'status', 'enabled') <> 'enabled' then
        Continue;

      Members.Clear;
      MemberArray := TJSONArray(GroupObj.Find('members'));
      if Assigned(MemberArray) then
      begin
        for J := 0 to MemberArray.Count - 1 do
          Members.Add(MemberArray.Strings[J]);
      end;
      OutText.Add(JsonGetStr(GroupObj, 'groupName', '') + ' = ' + StringReplace(Members.CommaText, '"', '', [rfReplaceAll]));
    end;

    Rules := RootArray(ARoot, 'rules');
    for I := 0 to Rules.Count - 1 do
    begin
      RuleObj := Rules.Objects[I];
      if not JsonGetBool(RuleObj, 'enabled', True) then
        Continue;

      RepoKey := FindRepoKey(ARoot, JsonGetInt(RuleObj, 'repoId', 0));
      if RepoKey = '' then
        Continue;

      PathText := NormalizeSvnPath(JsonGetStr(RuleObj, 'path', '/'));
      SectionName := RepoKey + ':' + PathText;
      RuleLine := AuthzSubject(JsonGetStr(RuleObj, 'subjectType', 'user'),
                               JsonGetStr(RuleObj, 'subjectKey', '')) +
                  ' = ' + AuthzAccess(JsonGetStr(RuleObj, 'accessLevel', 'none'));
      AppendSectionRule(Sections, SectionName, RuleLine);
    end;

    for I := 0 to Sections.Count - 1 do
    begin
      OutText.Add('');
      OutText.Add('[' + Sections.Names[I] + ']');
      OutText.Add(Sections.ValueFromIndex[I]);
    end;

    Result := OutText.Text;
  finally
    Sections.Free;
    Members.Free;
    OutText.Free;
  end;
end;

function BuildPasswdText(ARoot: TJSONObject): string;
var
  OutText: TStringList;
  Users: TJSONArray;
  UserObj: TJSONObject;
  I: Integer;
begin
  OutText := TStringList.Create;
  try
    OutText.Add('# 由 LiangliangSVN 自动生成，请不要手工修改。');
    Users := RootArray(ARoot, 'users');
    for I := 0 to Users.Count - 1 do
    begin
      UserObj := Users.Objects[I];
      if JsonGetStr(UserObj, 'status', 'enabled') <> 'enabled' then
        Continue;
      OutText.Add(JsonGetStr(UserObj, 'username', '') + ':' + JsonGetStr(UserObj, 'apachePassword', ''));
    end;
    Result := OutText.Text;
  finally
    OutText.Free;
  end;
end;

end.

