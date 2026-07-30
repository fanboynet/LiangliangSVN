program liangliangsvn;

{$mode objfpc}{$H+}
{$codepage UTF8}

uses
  {$IFDEF UNIX}
  cthreads,
  cwstring,
  BaseUnix,
  {$ENDIF}
  Classes, SysUtils, fphttpserver, httpdefs, fpjson, jsonparser,
  u_common, u_config, u_store, u_crypto, u_fileops, u_svnrepo, u_command,
  u_system, u_initializer;

type
  { TBoundFPHTTPServer 只负责公开 FPC 3.2.2 中受保护的 Address 设置。
    HostName 在该版本中属于已废弃的 TLS 证书字段，不能用于监听绑定。 }
  TBoundFPHTTPServer = class(TFPHTTPServer)
  public
    procedure SetBindAddress(const AAddress: string);
  end;

  { TLiangServer 封装 HTTP 服务、路由和会话。
    第一版采用轻量 REST API + 静态文件托管，便于一个可执行文件完成部署。 }
  TLiangServer = class
  private
    FConfig: TAppConfig;
    FStore: TDataStore;
    FInitializer: TSystemInitializer;
    FHttp: TBoundFPHTTPServer;
    FSessions: TStringList;
    FCsrfTokens: TStringList;
    FSessionLastActivity: TStringList;

    procedure HandleRequest(Sender: TObject; var ARequest: TFPHTTPConnectionRequest; var AResponse: TFPHTTPConnectionResponse);
    procedure ServeStatic(ARequest: TFPHTTPConnectionRequest; AResponse: TFPHTTPConnectionResponse);
    procedure ServeApi(ARequest: TFPHTTPConnectionRequest; AResponse: TFPHTTPConnectionResponse; const APath: string);

    function ParseBodyObject(ARequest: TFPHTTPConnectionRequest): TJSONObject;
    function RequestPath(ARequest: TFPHTTPConnectionRequest): string;
    function QueryValue(ARequest: TFPHTTPConnectionRequest; const AName: string): string;
    function RequestClientIp(ARequest: TFPHTTPConnectionRequest): string;
    function RequireLogin(ARequest: TFPHTTPConnectionRequest; AResponse: TFPHTTPConnectionResponse; out AActor: string): Boolean;
    function IsAllowedApi(const APath, AMethod, ARole: string): Boolean;
    function RoleInfo(const ARole: string): TJSONObject;
    function BrowserIsManagerRole(const ARole: string): Boolean;
    function BrowserAccessCanRead(const AAccessLevel: string): Boolean;
    procedure BrowserLoadActorGroups(const AActor: string; AGroups: TStringList);
    function BrowserRuleAppliesToActor(const AActor: string; ARule: TJSONObject; AGroups: TStringList): Boolean;
    function BrowserPathContains(const AParentPath, AChildPath: string): Boolean;
    function BrowserEffectiveAccess(const AActor, ARole: string; const ARepoId: Integer; const APath: string): string;
    function BrowserHasReadableRuleUnder(const AActor, ARole: string; const ARepoId: Integer; const ADirPath: string): Boolean;
    function BrowserCanReadPath(const AActor, ARole: string; const ARepoId: Integer; const APath: string): Boolean;
    function BrowserCanEnterPath(const AActor, ARole: string; const ARepoId: Integer; const APath: string): Boolean;
    function BuildBrowserRepoList(const AActor, ARole: string): TJSONArray;
    function FilterBrowserTreeForActor(const AActor, ARole: string; const ARepoId: Integer; ATree: TJSONObject): TJSONObject;
    function FilterBrowserSearchForActor(const AActor, ARole: string; const ARepoId: Integer; ASearch: TJSONObject): TJSONObject;
    function FilterBrowserChangedForActor(const AActor, ARole: string; const ARepoId: Integer; AChanged: TJSONObject; const ATargetPath: string): TJSONObject;
    function BuildBrowserCommitForActor(const AActor, ARole: string; const ARepoId: Integer; const ARepoPath, ARevision, ATargetPath: string): TJSONObject;
    function BuildSvnPublicUrl(ARepo: TJSONObject; const ASvnPath: string; const AIsDir: Boolean): string;
    procedure AttachTreePublicUrls(ARepo, ATree: TJSONObject);
    function CreateSession(const AUserName: string; out ACsrfToken: string): string;
    procedure DeleteSession(const AToken: string);
    function SessionTokenFromRequest(ARequest: TFPHTTPConnectionRequest; out AFromCookie: Boolean): string;
    procedure SetSessionCookie(AResponse: TFPHTTPConnectionResponse; const AToken: string);
    procedure ClearSessionCookie(AResponse: TFPHTTPConnectionResponse);
    function RunApacheReloadIfNeeded: string;

    procedure SendJson(AResponse: TFPHTTPConnectionResponse; AData: TJSONData; const ACode: Integer = 200);
    procedure SendOk(AResponse: TFPHTTPConnectionResponse; AData: TJSONData);
    procedure SendError(AResponse: TFPHTTPConnectionResponse; const ACode: Integer; const AMessage: string);
    procedure SendText(AResponse: TFPHTTPConnectionResponse; const AText, AContentType: string; const ACode: Integer = 200);
    procedure SendRawDownload(AResponse: TFPHTTPConnectionResponse; const ABytes: RawByteString; const AFileName: string);
  public
    constructor Create(AConfig: TAppConfig; AStore: TDataStore);
    destructor Destroy; override;
    procedure Run;
  end;

procedure TBoundFPHTTPServer.SetBindAddress(const AAddress: string);
begin
  { Address 是父类提供给派生类的真实监听地址属性。 }
  Address := AAddress;
end;

constructor TLiangServer.Create(AConfig: TAppConfig; AStore: TDataStore);
begin
  inherited Create;
  FConfig := AConfig;
  FStore := AStore;
  FInitializer := TSystemInitializer.Create(AConfig);

  FSessions := TStringList.Create;
  FSessions.NameValueSeparator := '=';
  FCsrfTokens := TStringList.Create;
  FCsrfTokens.NameValueSeparator := '=';
  FSessionLastActivity := TStringList.Create;
  FSessionLastActivity.NameValueSeparator := '=';

  FHttp := TBoundFPHTTPServer.Create(nil);
  { 必须在激活服务前设置真实监听地址，避免只设置 Port 时退化为全网卡监听。 }
  FHttp.SetBindAddress(FConfig.Host);
  FHttp.Port := FConfig.Port;
  FHttp.Threaded := False;
  FHttp.OnRequest := @HandleRequest;
end;

destructor TLiangServer.Destroy;
begin
  FHttp.Free;
  FInitializer.Free;
  FSessionLastActivity.Free;
  FCsrfTokens.Free;
  FSessions.Free;
  inherited Destroy;
end;

procedure TLiangServer.Run;
begin
  WriteLn('LiangliangSVN 启动中...');
  WriteLn('监听地址: http://', FConfig.Host, ':', FConfig.Port);
  WriteLn('SQLite 数据库: ', FConfig.SQLitePath);
  WriteLn('Web 目录: ', FConfig.WebRoot);
  if not FConfig.CookieSecure then
    WriteLn('安全警告: cookie_secure=0，仅允许在回环地址直接 HTTP 调试时使用。');
  FHttp.Active := True;

  { 使用 systemd 或 start.sh 管理进程生命周期，收到 kill 后进程自然退出。 }
  while True do
    Sleep(1000);
end;

function TLiangServer.RequestPath(ARequest: TFPHTTPConnectionRequest): string;
var
  P: Integer;
begin
  Result := ARequest.URI;
  P := Pos('?', Result);
  if P > 0 then
    Result := Copy(Result, 1, P - 1);
  if Result = '' then
    Result := '/';
end;

function TLiangServer.QueryValue(ARequest: TFPHTTPConnectionRequest; const AName: string): string;
begin
  Result := ARequest.QueryFields.Values[AName];
end;

function TLiangServer.RequestClientIp(ARequest: TFPHTTPConnectionRequest): string;
var
  P: Integer;
begin
  Result := Trim(ARequest.GetCustomHeader('X-Forwarded-For'));
  if Result <> '' then
  begin
    P := Pos(',', Result);
    if P > 0 then
      Result := Trim(Copy(Result, 1, P - 1));
    Exit;
  end;

  Result := Trim(ARequest.GetCustomHeader('X-Real-IP'));
  if Result <> '' then
    Exit;

  Result := Trim(ARequest.GetCustomHeader('Remote-Addr'));
end;

function TryDecodeUtf8Marker(AData: TJSONData; out AValue: string): Boolean;
var
  Obj: TJSONObject;
  Encoded: TJSONData;
begin
  Result := False;
  AValue := '';
  if (not Assigned(AData)) or (AData.JSONType <> jtObject) then
    Exit;
  Obj := TJSONObject(AData);
  Encoded := Obj.Find('__llsvnUtf8');
  if (Obj.Count = 1) and Assigned(Encoded) and (Encoded.JSONType = jtString) then
  begin
    AValue := Base64Utf8ToString(Encoded.AsString);
    Exit(True);
  end;
end;

procedure DecodeJsonUtf8Markers(AData: TJSONData);
var
  Obj: TJSONObject;
  Arr: TJSONArray;
  I: Integer;
  Name, Decoded: string;
  Child: TJSONData;
begin
  if not Assigned(AData) then
    Exit;

  if AData.JSONType = jtObject then
  begin
    Obj := TJSONObject(AData);
    I := 0;
    while I < Obj.Count do
    begin
      Name := Obj.Names[I];
      Child := Obj.Items[I];
      if TryDecodeUtf8Marker(Child, Decoded) then
      begin
        { 前端把字符串包装为 __llsvnUtf8/base64 对象，这里还原成普通 JSON 字符串。
          这样所有业务代码仍然通过 JsonGetStr 读取字段，不需要逐个接口特殊处理。 }
        Obj.Delete(I);
        Obj.Add(Name, Decoded);
      end
      else
      begin
        DecodeJsonUtf8Markers(Child);
        Inc(I);
      end;
    end;
  end
  else if AData.JSONType = jtArray then
  begin
    Arr := TJSONArray(AData);
    for I := 0 to Arr.Count - 1 do
      DecodeJsonUtf8Markers(Arr.Items[I]);
  end;
end;

procedure TLiangServer.HandleRequest(Sender: TObject; var ARequest: TFPHTTPConnectionRequest; var AResponse: TFPHTTPConnectionResponse);
var
  Path: string;
begin
  Path := RequestPath(ARequest);
  { 所有响应先加通用浏览器安全头；API 还必须禁止浏览器和代理缓存敏感 JSON。 }
  { FPC CustomHeaders 内部使用 Name=Value 保存键值，HTTP 服务端才会序列化为
    "Name: Value"。直接 Add 冒号文本会产生空头名称并让浏览器拒绝整份响应。 }
  AResponse.CustomHeaders.Values['X-Content-Type-Options'] := 'nosniff';
  AResponse.CustomHeaders.Values['X-Frame-Options'] := 'DENY';
  AResponse.CustomHeaders.Values['Referrer-Policy'] := 'no-referrer';
  if Pos('/api/', Path) = 1 then
    AResponse.CustomHeaders.Values['Cache-Control'] := 'no-store';
  try
    if Pos('/api/', Path) = 1 then
      ServeApi(ARequest, AResponse, Path)
    else
      ServeStatic(ARequest, AResponse);
  except
    on E: EInitializerValidation do
      SendError(AResponse, 400, E.Message);
    on E: EInitializerForbidden do
      SendError(AResponse, 403, E.Message);
    on E: EInitializerConflict do
      SendError(AResponse, 409, E.Message);
    on E: Exception do
      SendError(AResponse, 500, E.Message);
  end;
end;

function TLiangServer.ParseBodyObject(ARequest: TFPHTTPConnectionRequest): TJSONObject;
var
  Body: string;
  Data: TJSONData;
begin
  { 浏览器提交的 JSON body 是 UTF-8 字节流。
    即使 Linux 服务进程运行在 LANG=C，也要按 UTF-8 解析，避免中文在入库前变成“??”。 }
  Body := Trim(Utf8RawToString(RawByteString(ARequest.Content)));
  if Body = '' then
  begin
    Result := TJSONObject.Create;
    Exit;
  end;

  Data := GetJSON(Body);
  if Data.JSONType <> jtObject then
  begin
    Data.Free;
    raise Exception.Create('请求体必须是 JSON 对象。');
  end;
  DecodeJsonUtf8Markers(Data);
  Result := TJSONObject(Data);
end;

function TLiangServer.CreateSession(const AUserName: string; out ACsrfToken: string): string;
begin
  { 会话和 CSRF 各使用独立的 256 位系统安全随机值，不能共享 salt 或普通 LCG 状态。 }
  Result := GenerateSecureToken(32);
  ACsrfToken := GenerateSecureToken(32);
  FSessions.Values[Result] := AUserName;
  FCsrfTokens.Values[Result] := ACsrfToken;
  { 使用进程单调时钟记录活动时间，不受系统时区和人工校时影响。 }
  FSessionLastActivity.Values[Result] := IntToStr(Int64(GetTickCount64 div 1000));
end;

procedure TLiangServer.DeleteSession(const AToken: string);
var
  I: Integer;
begin
  if AToken = '' then
    Exit;

  { 三张内存表必须一起删除，防止遗留 CSRF 或活动时间记录。 }
  I := FSessions.IndexOfName(AToken);
  if I >= 0 then
    FSessions.Delete(I);
  I := FCsrfTokens.IndexOfName(AToken);
  if I >= 0 then
    FCsrfTokens.Delete(I);
  I := FSessionLastActivity.IndexOfName(AToken);
  if I >= 0 then
    FSessionLastActivity.Delete(I);
end;

function TLiangServer.SessionTokenFromRequest(ARequest: TFPHTTPConnectionRequest; out AFromCookie: Boolean): string;
begin
  AFromCookie := False;
  Result := ARequest.CookieFields.Values['LLSVN_SESSION'];
  if Result <> '' then
  begin
    AFromCookie := True;
    Exit;
  end;
  { 安全版本不再接受 ?token=。URL 会进入浏览器历史、代理日志和 Referer，
    也曾导致非 Cookie 请求绕过 CSRF，因此没有任何兼容降级路径。 }
  Result := '';
end;

procedure TLiangServer.SetSessionCookie(AResponse: TFPHTTPConnectionResponse; const AToken: string);
var
  Cookie: TCookie;
begin
  Cookie := AResponse.Cookies.Add;
  Cookie.Name := 'LLSVN_SESSION';
  Cookie.Value := AToken;
  Cookie.Path := '/';
  Cookie.HttpOnly := True;
  Cookie.Secure := FConfig.CookieSecure;
  Cookie.SameSite := ssStrict;
end;

procedure TLiangServer.ClearSessionCookie(AResponse: TFPHTTPConnectionResponse);
var
  CookieHeader: string;
begin
  { Max-Age=0 让浏览器立即清除旧 Cookie；服务重启后的失效会话也走此逻辑。 }
  CookieHeader := 'LLSVN_SESSION=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0';
  if FConfig.CookieSecure then
    CookieHeader := CookieHeader + '; Secure';
  AResponse.CustomHeaders.Values['Set-Cookie'] := CookieHeader;
end;

function TLiangServer.RunApacheReloadIfNeeded: string;
var
  Parts: TStringList;
  Args: array of string;
  I: Integer;
  R: TCommandResult;
begin
  Result := '';
  if not FConfig.EnableApacheReload then
    Exit;
  if not FileExists(FConfig.ApacheReloadBin) then
    raise Exception.Create('已启用 Apache reload，但找不到命令：' + FConfig.ApacheReloadBin);

  Parts := TStringList.Create;
  try
    Parts.Delimiter := ' ';
    Parts.StrictDelimiter := False;
    Parts.DelimitedText := FConfig.ApacheReloadArgs;
    SetLength(Args, Parts.Count);
    for I := 0 to Parts.Count - 1 do
      Args[I] := Parts[I];

    R := RunCommand(FConfig.ApacheReloadBin, Args);
    if R.ExitCode <> 0 then
      raise Exception.Create('Apache reload 失败：' + Trim(R.OutputText + ' ' + R.ErrorText));
    Result := ' Apache reload 已执行。';
  finally
    Parts.Free;
  end;
end;

function TLiangServer.RequireLogin(ARequest: TFPHTTPConnectionRequest; AResponse: TFPHTTPConnectionResponse; out AActor: string): Boolean;
var
  Token, CsrfToken, ExpectedCsrf, LastActivityText: string;
  FromCookie: Boolean;
  LastActivity, CurrentActivity, TimeoutSeconds: Int64;
begin
  Token := SessionTokenFromRequest(ARequest, FromCookie);
  AActor := FSessions.Values[Token];
  Result := AActor <> '';
  if not Result then
  begin
    if FromCookie then
      ClearSessionCookie(AResponse);
    SendError(AResponse, 401, '未登录、已退出或服务已重启，请重新登录。');
    Exit;
  end;

  { 每个会话只保存在当前服务进程内，并按最后活动时间执行滑动超时。
    服务重启后内存表为空，旧 Cookie 会自然进入上面的 401 分支。 }
  LastActivityText := FSessionLastActivity.Values[Token];
  LastActivity := StrToInt64Def(LastActivityText, -1);
  CurrentActivity := Int64(GetTickCount64 div 1000);
  TimeoutSeconds := Int64(FConfig.SessionTimeoutMinutes) * 60;
  if (LastActivity < 0) or
     ((CurrentActivity >= LastActivity) and
      ((CurrentActivity - LastActivity) >= TimeoutSeconds)) then
  begin
    DeleteSession(Token);
    if FromCookie then
      ClearSessionCookie(AResponse);
    SendError(AResponse, 401, '长时间未操作，会话已自动退出，请重新登录。');
    Result := False;
    Exit;
  end;

  { 所有认证写请求都来自 Cookie，会无条件要求独立 CSRF token。 }
  if ARequest.Method <> 'GET' then
  begin
    ExpectedCsrf := FCsrfTokens.Values[Token];
    CsrfToken := ARequest.GetCustomHeader('X-CSRF-Token');
    if (ExpectedCsrf = '') or (CsrfToken = '') or
       (not SecureTextEqual(CsrfToken, ExpectedCsrf)) then
    begin
      SendError(AResponse, 403, 'CSRF 校验失败。');
      Result := False;
      Exit;
    end;
  end;

  { 只有身份和 CSRF 校验都成功的请求才刷新活动时间。 }
  FSessionLastActivity.Values[Token] := IntToStr(CurrentActivity);
end;

function TLiangServer.IsAllowedApi(const APath, AMethod, ARole: string): Boolean;

  function StartsWithPath(const APrefix: string): Boolean;
  begin
    Result := Pos(APrefix, APath) = 1;
  end;

  function IsUserManager: Boolean;
  begin
    Result := (ARole = 'super') or (ARole = 'sysadmin');
  end;

  function IsRepoManager: Boolean;
  begin
    Result := IsUserManager or (ARole = 'repo_admin');
  end;

  function CanReadAdministration: Boolean;
  begin
    Result := IsRepoManager or (ARole = 'auditor');
  end;

begin
  { RBAC 使用逐接口、逐方法白名单。未列出的新接口默认拒绝，
    避免新增 GET 路由时被 repo_admin/auditor 自动继承敏感读取权限。 }
  Result := False;

  if ((APath = '/api/me') and (AMethod = 'GET')) or
     ((APath = '/api/logout') and (AMethod = 'POST')) then
    Exit(True);

  { 仓库浏览仍由后续路径级 authz 再做一次裁剪，所有登录角色都可进入。 }
  if StartsWithPath('/api/repos/browser/') and (AMethod = 'GET') then
    Exit(True);

  { 系统初始化可以安装软件和修改系统配置，只允许超级管理员。 }
  if StartsWithPath('/api/initializer/') then
    Exit(ARole = 'super');

  { 迁移数据包含平台密码哈希、Apache 密码哈希和历史快照。
    导出改为 POST 以同时接受 CSRF 校验，导入导出均只允许超级管理员。 }
  if StartsWithPath('/api/migration/') then
    Exit((ARole = 'super') and
      (((APath = '/api/migration/export') and (AMethod = 'POST')) or
       ((APath = '/api/migration/import') and (AMethod = 'POST'))));

  { 接管功能需要读取现有 passwd/authz 文件，也只允许超级管理员。 }
  if StartsWithPath('/api/takeover/') then
    Exit(ARole = 'super');

  if StartsWithPath('/api/users') then
  begin
    if (APath = '/api/users') and (AMethod = 'GET') then
      Exit(CanReadAdministration);
    if (APath = '/api/users/role') and (AMethod = 'POST') then
      Exit(ARole = 'super');
    Exit(IsUserManager and (AMethod = 'POST'));
  end;

  if StartsWithPath('/api/groups') then
  begin
    if (APath = '/api/groups') and (AMethod = 'GET') then
      Exit(CanReadAdministration);
    Exit(IsUserManager and (AMethod = 'POST'));
  end;

  { 原始 Hook 内容可能含密钥，也等价于服务端代码执行能力。
    即使是 GET 读取或 POST 保存，也只能由超级管理员访问。 }
  if (APath = '/api/repos/hooks/content') and (AMethod = 'GET') then
    Exit(ARole = 'super');
  if (APath = '/api/repos/hooks/save') and (AMethod = 'POST') then
    Exit(ARole = 'super');

  if (APath = '/api/repos/hooks/status') and (AMethod = 'GET') then
    Exit(CanReadAdministration);
  if ((APath = '/api/repos/hooks/disable') or
      (APath = '/api/repos/hooks/delete') or
      (APath = '/api/repos/hooks/template')) and (AMethod = 'POST') then
    Exit(IsRepoManager);

  if (APath = '/api/backups') and (AMethod = 'GET') then
    Exit(CanReadAdministration);

  if StartsWithPath('/api/repos') then
  begin
    if (APath = '/api/repos') and (AMethod = 'GET') then
      Exit(CanReadAdministration);
    Exit(IsRepoManager and (AMethod = 'POST'));
  end;

  { 结构化规则快照包含并可回滚用户角色与密码字段。
    查看时虽然会脱敏，但创建和回滚仍只允许超级管理员。 }
  if StartsWithPath('/api/permissions/rule-snapshots') then
  begin
    if AMethod = 'GET' then
      Exit(CanReadAdministration);
    Exit((ARole = 'super') and (AMethod = 'POST'));
  end;

  if (APath = '/api/permissions/simulate') and (AMethod = 'POST') then
    Exit(CanReadAdministration);
  if ((APath = '/api/permissions/rules') or
      (APath = '/api/permissions/matrix') or
      (APath = '/api/permissions/quality') or
      (APath = '/api/permissions/preview') or
      (APath = '/api/permissions/snapshots') or
      (APath = '/api/permissions/snapshots/view') or
      (APath = '/api/permissions/snapshots/rollback-preview')) and
     (AMethod = 'GET') then
    Exit(CanReadAdministration);

  if ((APath = '/api/permissions/rules') or
      (APath = '/api/permissions/rules/delete') or
      (APath = '/api/permissions/snapshots/rollback') or
      (APath = '/api/permissions/apply')) and (AMethod = 'POST') then
    Exit(IsRepoManager);

  if (APath = '/api/audit') and (AMethod = 'GET') then
    Exit(CanReadAdministration);
  if (APath = '/api/system/status') and (AMethod = 'GET') then
    Exit(CanReadAdministration);
end;

function TLiangServer.RoleInfo(const ARole: string): TJSONObject;
var
  CanWrite, CanManageUsers, CanManageGroups, CanManageRepos, CanSetRole,
  CanMigration: Boolean;
begin
  CanWrite := (ARole = 'super') or (ARole = 'sysadmin') or (ARole = 'repo_admin');
  CanManageUsers := (ARole = 'super') or (ARole = 'sysadmin');
  CanManageGroups := CanManageUsers;
  CanManageRepos := CanWrite;
  CanSetRole := ARole = 'super';
  CanMigration := ARole = 'super';

  Result := TJSONObject.Create;
  Result.Add('role', ARole);
  Result.Add('canWrite', CanWrite);
  Result.Add('canManageUsers', CanManageUsers);
  Result.Add('canManageGroups', CanManageGroups);
  Result.Add('canManageRepos', CanManageRepos);
  Result.Add('canManagePermissions', CanManageRepos);
  Result.Add('canSetRole', CanSetRole);
  Result.Add('canMigration', CanMigration);
  Result.Add('canInitialize', ARole = 'super');
  Result.Add('canManageRuleSnapshots', ARole = 'super');
  Result.Add('canEditRawHooks',
    (ARole = 'super') and FConfig.EnableRawHookEditor);
end;

function TLiangServer.BrowserIsManagerRole(const ARole: string): Boolean;
begin
  { 仓库浏览对管理员不做路径裁剪，便于管理人员核对实体仓库内容和权限规则。 }
  Result := (ARole = 'super') or (ARole = 'sysadmin') or (ARole = 'repo_admin');
end;

function TLiangServer.BrowserAccessCanRead(const AAccessLevel: string): Boolean;
begin
  Result := (AAccessLevel = 'r') or (AAccessLevel = 'rw');
end;

procedure TLiangServer.BrowserLoadActorGroups(const AActor: string; AGroups: TStringList);
var
  Groups, Members: TJSONArray;
  GroupObj: TJSONObject;
  I, J: Integer;
  GroupName: string;
begin
  Groups := FStore.ListGroups;
  try
    for I := 0 to Groups.Count - 1 do
    begin
      GroupObj := Groups.Objects[I];
      Members := TJSONArray(GroupObj.Find('members'));
      if not Assigned(Members) then
        Continue;
      for J := 0 to Members.Count - 1 do
      begin
        if SameText(Members.Strings[J], AActor) then
        begin
          GroupName := JsonGetStr(GroupObj, 'groupName', '');
          if (GroupName <> '') and (AGroups.IndexOf(GroupName) < 0) then
            AGroups.Add(GroupName);
        end;
      end;
    end;
  finally
    Groups.Free;
  end;
end;

function TLiangServer.BrowserRuleAppliesToActor(const AActor: string; ARule: TJSONObject; AGroups: TStringList): Boolean;
var
  SubjectType, SubjectKey: string;
begin
  SubjectType := JsonGetStr(ARule, 'subjectType', '');
  SubjectKey := JsonGetStr(ARule, 'subjectKey', '');

  if SubjectType = 'all' then
    Exit(True);
  if SubjectType = 'user' then
    Exit(SameText(SubjectKey, AActor));
  if SubjectType = 'group' then
    Exit(AGroups.IndexOf(SubjectKey) >= 0);

  Result := False;
end;

function TLiangServer.BrowserPathContains(const AParentPath, AChildPath: string): Boolean;

  function StripTailSlash(const AValue: string): string;
  begin
    Result := NormalizeSvnPath(AValue);
    while (Length(Result) > 1) and (Result[Length(Result)] = '/') do
      Delete(Result, Length(Result), 1);
  end;

var
  ParentPath, ChildPath: string;
begin
  ParentPath := StripTailSlash(AParentPath);
  ChildPath := StripTailSlash(AChildPath);
  if ParentPath = '/' then
    Exit(True);
  Result := (ChildPath = ParentPath) or (Pos(ParentPath + '/', ChildPath) = 1);
end;

function TLiangServer.BrowserEffectiveAccess(const AActor, ARole: string; const ARepoId: Integer; const APath: string): string;
var
  SimObj: TJSONObject;
begin
  if BrowserIsManagerRole(ARole) then
    Exit('rw');

  SimObj := FStore.SimulatePermission(AActor, ARepoId, APath);
  try
    Result := JsonGetStr(SimObj, 'accessLevel', 'none');
  finally
    SimObj.Free;
  end;
end;

function TLiangServer.BrowserHasReadableRuleUnder(const AActor, ARole: string; const ARepoId: Integer; const ADirPath: string): Boolean;
var
  Rules: TJSONArray;
  Groups: TStringList;
  RuleObj: TJSONObject;
  I: Integer;
begin
  { 用户可能没有父目录权限，但有更深层路径权限。
    例如只授权 /trunk/app 时，Web Interface 仍应显示 / 和 /trunk 供用户点进去。 }
  if BrowserIsManagerRole(ARole) then
    Exit(True);

  Result := False;
  Rules := FStore.ListRules;
  Groups := TStringList.Create;
  try
    BrowserLoadActorGroups(AActor, Groups);
    for I := 0 to Rules.Count - 1 do
    begin
      RuleObj := Rules.Objects[I];
      if JsonGetInt(RuleObj, 'repoId', 0) <> ARepoId then
        Continue;
      if not JsonGetBool(RuleObj, 'enabled', True) then
        Continue;
      if not BrowserAccessCanRead(JsonGetStr(RuleObj, 'accessLevel', 'none')) then
        Continue;
      if not BrowserRuleAppliesToActor(AActor, RuleObj, Groups) then
        Continue;
      if BrowserPathContains(ADirPath, JsonGetStr(RuleObj, 'path', '/')) then
        Exit(True);
    end;
  finally
    Groups.Free;
    Rules.Free;
  end;
end;

function TLiangServer.BrowserCanReadPath(const AActor, ARole: string; const ARepoId: Integer; const APath: string): Boolean;
begin
  Result := BrowserAccessCanRead(BrowserEffectiveAccess(AActor, ARole, ARepoId, APath));
end;

function TLiangServer.BrowserCanEnterPath(const AActor, ARole: string; const ARepoId: Integer; const APath: string): Boolean;
begin
  { 进入目录时允许两类情况：当前目录本身可读，或当前目录下存在可读子路径。 }
  Result := BrowserCanReadPath(AActor, ARole, ARepoId, APath) or
    BrowserHasReadableRuleUnder(AActor, ARole, ARepoId, APath);
end;

function TLiangServer.BuildBrowserRepoList(const AActor, ARole: string): TJSONArray;
var
  Repos: TJSONArray;
  RepoObj, OutObj: TJSONObject;
  I, RepoId: Integer;
  RootAccess: string;
begin
  Result := TJSONArray.Create;
  Repos := FStore.ListRepos;
  try
    for I := 0 to Repos.Count - 1 do
    begin
      RepoObj := Repos.Objects[I];
      RepoId := JsonGetInt(RepoObj, 'id', 0);
      RootAccess := BrowserEffectiveAccess(AActor, ARole, RepoId, '/');
      if BrowserIsManagerRole(ARole) or BrowserAccessCanRead(RootAccess) or
         BrowserHasReadableRuleUnder(AActor, ARole, RepoId, '/') then
      begin
        OutObj := TJSONObject(RepoObj.Clone);
        JsonSetStr(OutObj, 'rootAccess', RootAccess);
        JsonSetBool(OutObj, 'browseAllowed', True);
        Result.Add(OutObj);
      end;
    end;
  finally
    Repos.Free;
  end;
end;

function TLiangServer.FilterBrowserTreeForActor(const AActor, ARole: string; const ARepoId: Integer; ATree: TJSONObject): TJSONObject;
var
  ItemsData: TJSONData;
  Items, FilteredItems: TJSONArray;
  ItemObj: TJSONObject;
  I: Integer;
  ItemPath: string;
  ItemIsDir: Boolean;
begin
  Result := TJSONObject.Create;
  Result.Add('path', JsonGetStr(ATree, 'path', '/'));
  Result.Add('revision', JsonGetStr(ATree, 'revision', 'HEAD'));
  Result.Add('filteredByPermission', not BrowserIsManagerRole(ARole));

  FilteredItems := TJSONArray.Create;
  ItemsData := ATree.Find('items');
  if Assigned(ItemsData) and (ItemsData.JSONType = jtArray) then
  begin
    Items := TJSONArray(ItemsData);
    for I := 0 to Items.Count - 1 do
    begin
      ItemObj := Items.Objects[I];
      ItemPath := JsonGetStr(ItemObj, 'path', '/');
      ItemIsDir := JsonGetBool(ItemObj, 'isDir', False);
      if BrowserCanReadPath(AActor, ARole, ARepoId, ItemPath) or
         (ItemIsDir and BrowserHasReadableRuleUnder(AActor, ARole, ARepoId, ItemPath)) then
        FilteredItems.Add(TJSONObject(ItemObj.Clone));
    end;
  end;
  Result.Add('items', FilteredItems);
  Result.Add('count', FilteredItems.Count);

  { raw 是 svnlook 未裁剪的输出，普通用户不能拿到未授权路径名称。 }
  if BrowserIsManagerRole(ARole) then
    Result.Add('raw', JsonGetStr(ATree, 'raw', ''))
  else
    Result.Add('raw', '');
end;

function TLiangServer.FilterBrowserSearchForActor(const AActor, ARole: string; const ARepoId: Integer; ASearch: TJSONObject): TJSONObject;
var
  ItemsData: TJSONData;
  Items, FilteredItems: TJSONArray;
  ItemObj: TJSONObject;
  I, VisibleCount: Integer;
  ItemPath: string;
  ItemIsDir: Boolean;
begin
  Result := TJSONObject.Create;
  Result.Add('path', JsonGetStr(ASearch, 'path', '/'));
  Result.Add('revision', JsonGetStr(ASearch, 'revision', 'HEAD'));
  Result.Add('keyword', JsonGetStr(ASearch, 'keyword', ''));
  Result.Add('limit', JsonGetInt(ASearch, 'limit', 100));
  Result.Add('filteredByPermission', not BrowserIsManagerRole(ARole));

  VisibleCount := 0;
  FilteredItems := TJSONArray.Create;
  ItemsData := ASearch.Find('items');
  if Assigned(ItemsData) and (ItemsData.JSONType = jtArray) then
  begin
    Items := TJSONArray(ItemsData);
    for I := 0 to Items.Count - 1 do
    begin
      ItemObj := Items.Objects[I];
      ItemPath := JsonGetStr(ItemObj, 'path', '/');
      ItemIsDir := JsonGetBool(ItemObj, 'isDir', False);
      if BrowserCanReadPath(AActor, ARole, ARepoId, ItemPath) or
         (ItemIsDir and BrowserHasReadableRuleUnder(AActor, ARole, ARepoId, ItemPath)) then
      begin
        Inc(VisibleCount);
        FilteredItems.Add(TJSONObject(ItemObj.Clone));
      end;
    end;
  end;

  Result.Add('totalMatches', VisibleCount);
  Result.Add('truncated', JsonGetBool(ASearch, 'truncated', False));
  Result.Add('type', JsonGetStr(ASearch, 'type', 'path'));
  Result.Add('candidateFiles', JsonGetInt(ASearch, 'candidateFiles', 0));
  Result.Add('scannedFiles', JsonGetInt(ASearch, 'scannedFiles', 0));
  Result.Add('skippedLarge', JsonGetInt(ASearch, 'skippedLarge', 0));
  Result.Add('skippedBinary', JsonGetInt(ASearch, 'skippedBinary', 0));
  Result.Add('items', FilteredItems);
end;

function TLiangServer.FilterBrowserChangedForActor(const AActor, ARole: string; const ARepoId: Integer; AChanged: TJSONObject; const ATargetPath: string): TJSONObject;
var
  ItemsData: TJSONData;
  Items, FilteredItems: TJSONArray;
  ItemObj, OutObj: TJSONObject;
  I: Integer;
  ItemPath, TargetPath: string;
begin
  { changed 输出包含仓库内路径名称，必须在服务端按当前账号和当前路径裁剪后再返回。 }
  Result := TJSONObject.Create;
  TargetPath := NormalizeSvnPath(ATargetPath);
  Result.Add('revision', JsonGetStr(AChanged, 'revision', 'HEAD'));
  Result.Add('path', TargetPath);
  Result.Add('filteredByPermission', not BrowserIsManagerRole(ARole));

  FilteredItems := TJSONArray.Create;
  ItemsData := AChanged.Find('items');
  if Assigned(ItemsData) and (ItemsData.JSONType = jtArray) then
  begin
    Items := TJSONArray(ItemsData);
    for I := 0 to Items.Count - 1 do
    begin
      ItemObj := Items.Objects[I];
      ItemPath := NormalizeSvnPath(JsonGetStr(ItemObj, 'path', '/'));
      if not BrowserPathContains(TargetPath, ItemPath) and
         not BrowserPathContains(ItemPath, TargetPath) then
        Continue;
      if BrowserCanReadPath(AActor, ARole, ARepoId, ItemPath) or
         BrowserCanEnterPath(AActor, ARole, ARepoId, ItemPath) then
      begin
        OutObj := TJSONObject(ItemObj.Clone);
        JsonSetStr(OutObj, 'path', ItemPath);
        FilteredItems.Add(OutObj);
      end;
    end;
  end;

  Result.Add('items', FilteredItems);
  Result.Add('count', FilteredItems.Count);
  if BrowserIsManagerRole(ARole) then
    Result.Add('changed', JsonGetStr(AChanged, 'changed', ''))
  else
    Result.Add('changed', '');
end;

function TLiangServer.BuildBrowserCommitForActor(const AActor, ARole: string; const ARepoId: Integer; const ARepoPath, ARevision, ATargetPath: string): TJSONObject;
var
  InfoObj, ChangedObj, DiffObj: TJSONObject;
  TargetPath: string;
begin
  { 提交详情聚合修订信息、变更文件和当前路径 diff。
    diff 始终按当前路径裁剪，避免普通用户看到未授权路径的文件名或内容。 }
  TargetPath := NormalizeSvnPath(ATargetPath);
  InfoObj := SvnRevisionInfo(FConfig.SvnLookBin, ARepoPath, ARevision);
  ChangedObj := SvnChanged(FConfig.SvnLookBin, ARepoPath, ARevision);
  try
    if TargetPath = '/' then
      DiffObj := SvnDiff(FConfig.SvnLookBin, ARepoPath, ARevision, FConfig.BrowserMaxTextBytes)
    else
      DiffObj := SvnPathDiff(FConfig.SvnLookBin, ARepoPath, TargetPath, ARevision, FConfig.BrowserMaxTextBytes);
    try
      Result := TJSONObject.Create;
      Result.Add('revision', ARevision);
      Result.Add('path', TargetPath);
      Result.Add('author', JsonGetStr(InfoObj, 'author', ''));
      Result.Add('date', JsonGetStr(InfoObj, 'date', ''));
      Result.Add('log', JsonGetStr(InfoObj, 'log', ''));
      Result.Add('changedInfo', FilterBrowserChangedForActor(AActor, ARole, ARepoId, ChangedObj, TargetPath));
      Result.Add('diffTooLarge', JsonGetBool(DiffObj, 'tooLarge', False));
      Result.Add('diffSize', JsonGetInt(DiffObj, 'size', 0));
      Result.Add('diff', JsonGetStr(DiffObj, 'diff', ''));
    finally
      DiffObj.Free;
    end;
  finally
    ChangedObj.Free;
    InfoObj.Free;
  end;
end;

function StripRightSlashText(const AValue: string): string;
begin
  Result := Trim(AValue);
  while (Length(Result) > 0) and (Result[Length(Result)] = '/') do
    Delete(Result, Length(Result), 1);
end;

function SvnPathFileNameText(const APath: string): string;
var
  WorkPath: string;
  P: Integer;
begin
  WorkPath := NormalizeSvnPath(APath);
  while (Length(WorkPath) > 1) and (WorkPath[Length(WorkPath)] = '/') do
    Delete(WorkPath, Length(WorkPath), 1);
  if WorkPath = '/' then
    Exit('download');
  P := Length(WorkPath);
  while (P > 0) and (WorkPath[P] <> '/') do
    Dec(P);
  Result := Copy(WorkPath, P + 1, MaxInt);
  if Trim(Result) = '' then
    Result := 'download';
end;

function SafeAsciiFileName(const AFileName: string): string;
var
  I: Integer;
  C: Char;
begin
  Result := '';
  for I := 1 to Length(AFileName) do
  begin
    C := AFileName[I];
    if C in ['A'..'Z', 'a'..'z', '0'..'9', '.', '_', '-'] then
      Result := Result + C
    else
      Result := Result + '_';
  end;
  if Trim(Result) = '' then
    Result := 'download';
end;

function TLiangServer.BuildSvnPublicUrl(ARepo: TJSONObject; const ASvnPath: string; const AIsDir: Boolean): string;
var
  BaseUrl, RepoKey, PathText, EncodedPath: string;
begin
  Result := '';
  BaseUrl := StripRightSlashText(FConfig.SvnPublicBaseUrl);
  RepoKey := JsonGetStr(ARepo, 'repoKey', '');
  if (BaseUrl = '') or (RepoKey = '') then
    Exit;

  PathText := NormalizeSvnPath(ASvnPath);
  EncodedPath := UrlEncodeUtf8(PathText, True);
  Result := BaseUrl + '/' + UrlEncodeUtf8(RepoKey, False);
  if EncodedPath = '/' then
    Result := Result + '/'
  else
    Result := Result + EncodedPath;
  if AIsDir and (Length(Result) > 0) and (Result[Length(Result)] <> '/') then
    Result := Result + '/';
end;

procedure TLiangServer.AttachTreePublicUrls(ARepo, ATree: TJSONObject);
var
  ItemsData: TJSONData;
  Items: TJSONArray;
  ItemObj: TJSONObject;
  I: Integer;
  UrlText: string;
begin
  if not Assigned(ATree) then
    Exit;
  UrlText := BuildSvnPublicUrl(ARepo, JsonGetStr(ATree, 'path', '/'), True);
  if UrlText <> '' then
    ATree.Add('publicUrl', UrlText);

  ItemsData := ATree.Find('items');
  if (not Assigned(ItemsData)) or (ItemsData.JSONType <> jtArray) then
    Exit;
  Items := TJSONArray(ItemsData);
  for I := 0 to Items.Count - 1 do
  begin
    if Items.Items[I].JSONType <> jtObject then
      Continue;
    ItemObj := TJSONObject(Items.Items[I]);
    UrlText := BuildSvnPublicUrl(ARepo, JsonGetStr(ItemObj, 'path', '/'), JsonGetBool(ItemObj, 'isDir', False));
    if UrlText <> '' then
      ItemObj.Add('publicUrl', UrlText);
  end;
end;

procedure TLiangServer.SendJson(AResponse: TFPHTTPConnectionResponse; AData: TJSONData; const ACode: Integer);
begin
  AResponse.Code := ACode;
  AResponse.ContentType := 'application/json; charset=utf-8';
  try
    AResponse.Content := EnsureUtf8String(AData.AsJSON);
  finally
    AData.Free;
  end;
end;

procedure TLiangServer.SendOk(AResponse: TFPHTTPConnectionResponse; AData: TJSONData);
var
  Obj: TJSONObject;
begin
  Obj := TJSONObject.Create;
  Obj.Add('ok', True);
  if Assigned(AData) then
    Obj.Add('data', AData);
  SendJson(AResponse, Obj);
end;

procedure TLiangServer.SendError(AResponse: TFPHTTPConnectionResponse; const ACode: Integer; const AMessage: string);
var
  Obj: TJSONObject;
begin
  Obj := TJSONObject.Create;
  Obj.Add('ok', False);
  Obj.Add('message', AMessage);
  SendJson(AResponse, Obj, ACode);
end;

procedure TLiangServer.SendText(AResponse: TFPHTTPConnectionResponse; const AText, AContentType: string; const ACode: Integer);
begin
  AResponse.Code := ACode;
  AResponse.ContentType := AContentType;
  AResponse.Content := EnsureUtf8String(AText);
end;

procedure TLiangServer.SendRawDownload(AResponse: TFPHTTPConnectionResponse; const ABytes: RawByteString; const AFileName: string);
var
  RawContent: RawByteString;
  FileName, Disposition: string;
begin
  FileName := SvnPathFileNameText(AFileName);
  Disposition := 'attachment; filename="' + SafeAsciiFileName(FileName) +
    '"; filename*=UTF-8' + #39 + #39 + UrlEncodeUtf8(FileName, False);

  RawContent := ABytes;
  if RawContent <> '' then
    SetCodePage(RawContent, CP_NONE, False);
  AResponse.Code := 200;
  AResponse.ContentType := 'application/octet-stream';
  AResponse.CustomHeaders.Values['Content-Disposition'] := Disposition;
  AResponse.Content := string(RawContent);
end;

procedure TLiangServer.ServeApi(ARequest: TFPHTTPConnectionRequest; AResponse: TFPHTTPConnectionResponse; const APath: string);
var
  Body, DataObj, RepoObj, SnapshotObj, TreeObj, SearchObj: TJSONObject;
  ReposData: TJSONArray;
  PayloadData: TJSONData;
  Actor, ActorRole, DisplayName, Token, CsrfToken, AuthzText, PasswdText, ApplyMessage, RequestSvnPath, SearchText, SearchType, PublicUrl: string;
  RawBytes: RawByteString;
  HistoryLimit: Integer;
  ApplyResult: TApplyConfigResult;
  LoginOk: Boolean;
begin
  FStore.SetAuditClientContext(RequestClientIp(ARequest), ARequest.UserAgent);

  if (APath = '/api/health') and (ARequest.Method = 'GET') then
  begin
    DataObj := TJSONObject.Create;
    DataObj.Add('status', 'ok');
    DataObj.Add('version', APP_VERSION);
    DataObj.Add('time', AppNowText);
    SendOk(AResponse, DataObj);
    Exit;
  end;

  if (APath = '/api/login') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      try
        LoginOk := FStore.CheckLogin(JsonGetStr(Body, 'username', ''), JsonGetStr(Body, 'password', ''), DisplayName);
      except
        on E: ELoginLocked do
        begin
          FStore.AddAudit(JsonGetStr(Body, 'username', ''), 'login', 'session', 'current', 'failed', E.Message);
          SendError(AResponse, 429, E.Message);
          Exit;
        end;
      end;

      if LoginOk then
      begin
        Token := CreateSession(JsonGetStr(Body, 'username', ''), CsrfToken);
        ActorRole := FStore.GetUserRole(JsonGetStr(Body, 'username', ''));
        SetSessionCookie(AResponse, Token);
        DataObj := TJSONObject.Create;
        DataObj.Add('csrfToken', CsrfToken);
        DataObj.Add('username', JsonGetStr(Body, 'username', ''));
        DataObj.Add('displayName', DisplayName);
        DataObj.Add('role', ActorRole);
        DataObj.Add('permissions', RoleInfo(ActorRole));
        FStore.AddAudit(JsonGetStr(Body, 'username', ''), 'login', 'session', 'current', 'success', '登录成功');
        SendOk(AResponse, DataObj);
      end
      else
      begin
        FStore.AddAudit(JsonGetStr(Body, 'username', ''), 'login', 'session', 'current', 'failed', '登录失败');
        SendError(AResponse, 401, '用户名或密码不正确。');
      end;
    finally
      Body.Free;
    end;
    Exit;
  end;

  if not RequireLogin(ARequest, AResponse, Actor) then
    Exit;
  ActorRole := FStore.GetUserRole(Actor);

  if (APath = '/api/logout') and (ARequest.Method = 'POST') then
  begin
    { RequireLogin 已完成 CSRF 校验；随后同时销毁服务端会话和浏览器 Cookie。 }
    Token := SessionTokenFromRequest(ARequest, LoginOk);
    DeleteSession(Token);
    ClearSessionCookie(AResponse);
    FStore.AddAudit(Actor, 'logout', 'session', 'current', 'success', '主动退出登录');
    SendOk(AResponse, TJSONObject.Create);
    Exit;
  end;

  if (APath = '/api/me') and (ARequest.Method = 'GET') then
  begin
    DataObj := TJSONObject.Create;
    DataObj.Add('username', Actor);
    DataObj.Add('role', ActorRole);
    DataObj.Add('permissions', RoleInfo(ActorRole));
    SendOk(AResponse, DataObj);
    Exit;
  end;

  if not IsAllowedApi(APath, ARequest.Method, ActorRole) then
  begin
    FStore.AddAudit(Actor, 'rbac.deny', 'api', APath, 'failed',
      '角色 ' + ActorRole + ' 无权访问 ' + ARequest.Method + ' ' + APath);
    SendError(AResponse, 403, '当前角色无权执行该操作。');
    Exit;
  end;

  if (APath = '/api/initializer/detect') and (ARequest.Method = 'GET') then
  begin
    SendOk(AResponse, FInitializer.DetectEnvironment);
    Exit;
  end;

  if (APath = '/api/initializer/preview') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      DataObj := FInitializer.BuildPreview(Body);
      FStore.AddAudit(Actor, 'initializer.preview', 'system',
        JsonGetStr(DataObj, 'planId', ''), 'success', '已生成系统初始化脚本预览');
      SendOk(AResponse, DataObj);
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/initializer/execute') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      DataObj := FInitializer.StartInstall(JsonGetStr(Body, 'planId', ''));
      FStore.AddAudit(Actor, 'initializer.execute', 'system',
        JsonGetStr(Body, 'planId', ''), 'success', '已启动系统初始化脚本');
      SendOk(AResponse, DataObj);
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/initializer/status') and (ARequest.Method = 'GET') then
  begin
    SendOk(AResponse, FInitializer.GetStatus);
    Exit;
  end;

  if (APath = '/api/initializer/apply-config') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      DataObj := FInitializer.ApplyRecommendedConfig(JsonGetStr(Body, 'planId', ''));
      FStore.AddAudit(Actor, 'initializer.apply_config', 'system',
        JsonGetStr(Body, 'planId', ''), 'success', '已应用系统初始化推荐配置');
      SendOk(AResponse, DataObj);
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/migration/export') and (ARequest.Method = 'POST') then
  begin
    SendOk(AResponse, FStore.ExportData);
    Exit;
  end;

  if (APath = '/api/migration/import') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      PayloadData := Body.Find('payload');
      if Assigned(PayloadData) and (PayloadData.JSONType = jtObject) then
        SendOk(AResponse, FStore.ImportData(Actor, TJSONObject(PayloadData), JsonGetBool(Body, 'replace', False)))
      else
        SendOk(AResponse, FStore.ImportData(Actor, Body, JsonGetBool(Body, 'replace', False)));
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/takeover/preview') and (ARequest.Method = 'GET') then
  begin
    SendOk(AResponse, FStore.BuildSvnTakeoverPreview);
    Exit;
  end;

  if (APath = '/api/takeover/import') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      SendOk(AResponse, FStore.ImportExistingSvn(Actor,
        JsonGetBool(Body, 'importRepos', True),
        JsonGetBool(Body, 'importUsers', True),
        JsonGetBool(Body, 'importAuthz', True),
        JsonGetBool(Body, 'overwriteUserPasswords', False),
        JsonGetBool(Body, 'clearRules', False)));
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/users') and (ARequest.Method = 'GET') then
  begin
    SendOk(AResponse, FStore.ListUsers);
    Exit;
  end;

  if (APath = '/api/users') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      SendOk(AResponse, FStore.AddUser(Actor,
        JsonGetStr(Body, 'username', ''),
        JsonGetStr(Body, 'displayName', ''),
        JsonGetStr(Body, 'password', ''),
        JsonGetStr(Body, 'email', '')));
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/users/update') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      SendOk(AResponse, FStore.UpdateUser(Actor,
        JsonGetInt(Body, 'id', 0),
        JsonGetStr(Body, 'displayName', ''),
        JsonGetStr(Body, 'email', '')));
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/users/delete') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      FStore.DeleteUser(Actor, JsonGetInt(Body, 'id', 0));
      SendOk(AResponse, TJSONObject.Create);
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/users/password') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      SendOk(AResponse, FStore.ResetUserPassword(Actor,
        JsonGetInt(Body, 'id', 0),
        JsonGetStr(Body, 'password', '')));
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/users/status') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      SendOk(AResponse, FStore.SetUserStatus(Actor,
        JsonGetInt(Body, 'id', 0),
        JsonGetStr(Body, 'status', 'enabled')));
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/users/role') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      SendOk(AResponse, FStore.SetUserRole(Actor,
        JsonGetInt(Body, 'id', 0),
        JsonGetStr(Body, 'role', 'user')));
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/groups') and (ARequest.Method = 'GET') then
  begin
    SendOk(AResponse, FStore.ListGroups);
    Exit;
  end;

  if (APath = '/api/groups') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      SendOk(AResponse, FStore.AddGroup(Actor,
        JsonGetStr(Body, 'groupName', ''),
        JsonGetStr(Body, 'displayName', ''),
        JsonGetStr(Body, 'description', '')));
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/groups/update') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      SendOk(AResponse, FStore.UpdateGroup(Actor,
        JsonGetInt(Body, 'id', 0),
        JsonGetStr(Body, 'displayName', ''),
        JsonGetStr(Body, 'description', '')));
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/groups/delete') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      FStore.DeleteGroup(Actor, JsonGetInt(Body, 'id', 0));
      SendOk(AResponse, TJSONObject.Create);
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/groups/members') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      SendOk(AResponse, FStore.SetGroupMembers(Actor,
        JsonGetInt(Body, 'id', 0),
        JsonGetStr(Body, 'members', '')));
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos') and (ARequest.Method = 'GET') then
  begin
    SendOk(AResponse, FStore.ListRepos);
    Exit;
  end;

  if (APath = '/api/repos') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      SendOk(AResponse, FStore.AddRepo(Actor,
        JsonGetStr(Body, 'repoKey', ''),
        JsonGetStr(Body, 'displayName', ''),
        JsonGetStr(Body, 'repoPath', ''),
        JsonGetStr(Body, 'description', '')));
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/update') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      SendOk(AResponse, FStore.UpdateRepo(Actor,
        JsonGetInt(Body, 'id', 0),
        JsonGetStr(Body, 'displayName', ''),
        JsonGetStr(Body, 'repoPath', ''),
        JsonGetStr(Body, 'description', '')));
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/create') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      AuthzText := SvnCreateRepository(FConfig.SvnAdminBin, FConfig.RepoRoot,
        JsonGetStr(Body, 'repoKey', ''),
        JsonGetStr(Body, 'repoPath', ''));
      ApplyMessage := SvnFixRepositoryPermissions(AuthzText,
        FConfig.RepoOwner, FConfig.RepoGroup, FConfig.RepoChmod);
      DataObj := FStore.AddRepo(Actor,
        JsonGetStr(Body, 'repoKey', ''),
        JsonGetStr(Body, 'displayName', ''),
        AuthzText,
        JsonGetStr(Body, 'description', ''));
      if ApplyMessage <> '' then
        DataObj.Add('permissionFix', ApplyMessage);
      SendOk(AResponse, DataObj);
      FStore.AddAudit(Actor, 'repo.create_physical', 'repo', JsonGetStr(Body, 'repoKey', ''), 'success', '创建 SVN 仓库：' + AuthzText + ' ' + ApplyMessage);
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/create-physical') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      RepoObj := FStore.GetRepoById(JsonGetInt(Body, 'repoId', 0));
      try
        if not Assigned(RepoObj) then
          raise Exception.Create('仓库不存在。');
        AuthzText := SvnCreateRepository(FConfig.SvnAdminBin, FConfig.RepoRoot,
          JsonGetStr(RepoObj, 'repoKey', ''),
          JsonGetStr(RepoObj, 'repoPath', ''));
        ApplyMessage := SvnFixRepositoryPermissions(AuthzText,
          FConfig.RepoOwner, FConfig.RepoGroup, FConfig.RepoChmod);
        DataObj := FStore.UpdateRepo(Actor,
          JsonGetInt(RepoObj, 'id', 0),
          JsonGetStr(RepoObj, 'displayName', ''),
          AuthzText,
          JsonGetStr(RepoObj, 'description', ''));
        DataObj.Add('createdPath', AuthzText);
        if ApplyMessage <> '' then
          DataObj.Add('permissionFix', ApplyMessage);
        FStore.AddAudit(Actor, 'repo.create_physical', 'repo',
          JsonGetStr(RepoObj, 'repoKey', ''), 'success',
          '创建 SVN 仓库：' + AuthzText + ' ' + ApplyMessage);
        SendOk(AResponse, DataObj);
      finally
        RepoObj.Free;
      end;
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/delete') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      FStore.DeleteRepo(Actor, JsonGetInt(Body, 'repoId', 0));
      SendOk(AResponse, TJSONObject.Create);
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/backup') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      RepoObj := FStore.GetRepoById(JsonGetInt(Body, 'repoId', 0));
      try
        if not Assigned(RepoObj) then
          raise Exception.Create('仓库不存在。');
        DataObj := SvnBackupRepository(FConfig.SvnAdminBin,
          FConfig.RepoRoot,
          JsonGetStr(RepoObj, 'repoPath', ''),
          FConfig.RepoBackupDir,
          JsonGetStr(RepoObj, 'repoKey', ''));
        FStore.AddAudit(Actor, 'repo.backup', 'repo', JsonGetStr(RepoObj, 'repoKey', ''), 'success', JsonGetStr(DataObj, 'backupPath', ''));
        SendOk(AResponse, DataObj);
      finally
        RepoObj.Free;
      end;
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/restore-backup') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      AuthzText := SvnRestoreBackup(FConfig.SvnAdminBin,
        FConfig.RepoRoot,
        FConfig.RepoBackupDir,
        JsonGetStr(Body, 'backupPath', ''),
        JsonGetStr(Body, 'repoKey', ''));
      SendOk(AResponse, FStore.AddRepo(Actor,
        JsonGetStr(Body, 'repoKey', ''),
        JsonGetStr(Body, 'displayName', ''),
        AuthzText,
        JsonGetStr(Body, 'description', '从备份恢复')));
      FStore.AddAudit(Actor, 'repo.restore_backup', 'repo', JsonGetStr(Body, 'repoKey', ''), 'success', AuthzText);
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/hooks/status') and (ARequest.Method = 'GET') then
  begin
    RepoObj := FStore.GetRepoById(StrToIntDef(QueryValue(ARequest, 'repoId'), 0));
    try
      if not Assigned(RepoObj) then
        raise Exception.Create('仓库不存在。');
      DataObj := SvnHookStatus(JsonGetStr(RepoObj, 'repoPath', ''));
      DataObj.Add('repoId', JsonGetInt(RepoObj, 'id', 0));
      DataObj.Add('repoKey', JsonGetStr(RepoObj, 'repoKey', ''));
      SendOk(AResponse, DataObj);
    finally
      RepoObj.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/hooks/content') and (ARequest.Method = 'GET') then
  begin
    if not FConfig.EnableRawHookEditor then
    begin
      SendError(AResponse, 403,
        '原始 Hook 在线编辑默认关闭；确有需要时由运维显式启用 enable_raw_hook_editor。');
      Exit;
    end;
    RepoObj := FStore.GetRepoById(StrToIntDef(QueryValue(ARequest, 'repoId'), 0));
    try
      if not Assigned(RepoObj) then
        raise Exception.Create('仓库不存在。');
      DataObj := SvnReadHook(JsonGetStr(RepoObj, 'repoPath', ''),
        QueryValue(ARequest, 'hook'),
        FConfig.RawHookMaxBytes);
      DataObj.Add('repoId', JsonGetInt(RepoObj, 'id', 0));
      DataObj.Add('repoKey', JsonGetStr(RepoObj, 'repoKey', ''));
      SendOk(AResponse, DataObj);
    finally
      RepoObj.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/hooks/save') and (ARequest.Method = 'POST') then
  begin
    if not FConfig.EnableRawHookEditor then
    begin
      SendError(AResponse, 403,
        '原始 Hook 在线编辑默认关闭；请使用经过约束的内置模板。');
      Exit;
    end;
    Body := ParseBodyObject(ARequest);
    try
      RepoObj := FStore.GetRepoById(JsonGetInt(Body, 'repoId', 0));
      try
        if not Assigned(RepoObj) then
          raise Exception.Create('仓库不存在。');
        DataObj := SvnWriteHook(
          JsonGetStr(RepoObj, 'repoPath', ''),
          JsonGetStr(Body, 'hook', ''),
          JsonGetStr(Body, 'content', ''),
          FConfig.RawHookMaxBytes);
        FStore.AddAudit(Actor, 'repo.hook_save', 'repo',
          JsonGetStr(RepoObj, 'repoKey', ''), 'success',
          JsonGetStr(DataObj, 'path', ''));
        SendOk(AResponse, DataObj);
      finally
        RepoObj.Free;
      end;
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/hooks/disable') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      RepoObj := FStore.GetRepoById(JsonGetInt(Body, 'repoId', 0));
      try
        if not Assigned(RepoObj) then
          raise Exception.Create('仓库不存在。');
        DataObj := SvnDisableHook(
          JsonGetStr(RepoObj, 'repoPath', ''),
          JsonGetStr(Body, 'hook', ''));
        FStore.AddAudit(Actor, 'repo.hook_disable', 'repo',
          JsonGetStr(RepoObj, 'repoKey', ''), 'success',
          JsonGetStr(DataObj, 'disabledPath', ''));
        SendOk(AResponse, DataObj);
      finally
        RepoObj.Free;
      end;
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/hooks/delete') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      RepoObj := FStore.GetRepoById(JsonGetInt(Body, 'repoId', 0));
      try
        if not Assigned(RepoObj) then
          raise Exception.Create('仓库不存在。');
        DataObj := SvnDeleteHook(
          JsonGetStr(RepoObj, 'repoPath', ''),
          JsonGetStr(Body, 'hook', ''));
        FStore.AddAudit(Actor, 'repo.hook_delete', 'repo',
          JsonGetStr(RepoObj, 'repoKey', ''), 'success',
          JsonGetStr(DataObj, 'deletedBackupPath', ''));
        SendOk(AResponse, DataObj);
      finally
        RepoObj.Free;
      end;
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/hooks/template') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      { Webhook 能主动访问服务器网络，只允许超级管理员配置。
        仓库管理员仍可使用备注、大小和扩展名等纯本地模板。 }
      if SameText(JsonGetStr(Body, 'template', ''), 'webhook') and
         (ActorRole <> 'super') then
      begin
        SendError(AResponse, 403, 'Webhook Hook 模板只允许超级管理员配置。');
        Exit;
      end;
      RepoObj := FStore.GetRepoById(JsonGetInt(Body, 'repoId', 0));
      try
        if not Assigned(RepoObj) then
          raise Exception.Create('仓库不存在。');
        AuthzText := SvnApplyHookTemplate(
          JsonGetStr(RepoObj, 'repoPath', ''),
          JsonGetStr(Body, 'template', ''),
          JsonGetStr(Body, 'param', ''));
        DataObj := TJSONObject.Create;
        DataObj.Add('hookPath', AuthzText);
        FStore.AddAudit(Actor, 'repo.hook_template', 'repo', JsonGetStr(RepoObj, 'repoKey', ''), 'success', AuthzText);
        SendOk(AResponse, DataObj);
      finally
        RepoObj.Free;
      end;
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/backups') and (ARequest.Method = 'GET') then
  begin
    SendOk(AResponse, SvnListBackups(FConfig.RepoBackupDir));
    Exit;
  end;

  if (APath = '/api/repos/browser/youngest') and (ARequest.Method = 'GET') then
  begin
    RepoObj := FStore.GetRepoById(StrToIntDef(QueryValue(ARequest, 'repoId'), 0));
    try
      if not Assigned(RepoObj) then
        raise Exception.Create('仓库不存在。');
      if not BrowserCanEnterPath(Actor, ActorRole, JsonGetInt(RepoObj, 'id', 0), '/') then
      begin
        SendError(AResponse, 403, '当前账号没有浏览该仓库的权限。');
        Exit;
      end;
      SendOk(AResponse, SvnYoungest(FConfig.SvnLookBin, JsonGetStr(RepoObj, 'repoPath', '')));
    finally
      RepoObj.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/browser/repos') and (ARequest.Method = 'GET') then
  begin
    SendOk(AResponse, BuildBrowserRepoList(Actor, ActorRole));
    Exit;
  end;

  if (APath = '/api/repos/browser/info') and (ARequest.Method = 'GET') then
  begin
    RepoObj := FStore.GetRepoById(StrToIntDef(QueryValue(ARequest, 'repoId'), 0));
    try
      if not Assigned(RepoObj) then
        raise Exception.Create('仓库不存在。');
      RequestSvnPath := QueryValue(ARequest, 'path');
      if RequestSvnPath = '' then
        RequestSvnPath := '/';
      if not BrowserCanEnterPath(Actor, ActorRole, JsonGetInt(RepoObj, 'id', 0), RequestSvnPath) then
      begin
        SendError(AResponse, 403, '当前账号没有浏览该路径的权限。');
        Exit;
      end;
      SendOk(AResponse, SvnRevisionInfo(FConfig.SvnLookBin,
        JsonGetStr(RepoObj, 'repoPath', ''),
        QueryValue(ARequest, 'rev')));
    finally
      RepoObj.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/browser/tree') and (ARequest.Method = 'GET') then
  begin
    RepoObj := FStore.GetRepoById(StrToIntDef(QueryValue(ARequest, 'repoId'), 0));
    try
      if not Assigned(RepoObj) then
        raise Exception.Create('仓库不存在。');
      RequestSvnPath := QueryValue(ARequest, 'path');
      if RequestSvnPath = '' then
        RequestSvnPath := '/';
      if not BrowserCanEnterPath(Actor, ActorRole, JsonGetInt(RepoObj, 'id', 0), RequestSvnPath) then
      begin
        SendError(AResponse, 403, '当前账号没有浏览该路径的权限。');
        Exit;
      end;
      TreeObj := SvnTree(FConfig.SvnLookBin,
        JsonGetStr(RepoObj, 'repoPath', ''),
        RequestSvnPath,
        QueryValue(ARequest, 'rev'));
      try
        DataObj := FilterBrowserTreeForActor(Actor, ActorRole,
          JsonGetInt(RepoObj, 'id', 0), TreeObj);
        AttachTreePublicUrls(RepoObj, DataObj);
        SendOk(AResponse, DataObj);
      finally
        TreeObj.Free;
      end;
    finally
      RepoObj.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/browser/file') and (ARequest.Method = 'GET') then
  begin
    RepoObj := FStore.GetRepoById(StrToIntDef(QueryValue(ARequest, 'repoId'), 0));
    try
      if not Assigned(RepoObj) then
        raise Exception.Create('仓库不存在。');
      RequestSvnPath := QueryValue(ARequest, 'path');
      if RequestSvnPath = '' then
        raise Exception.Create('文件路径不能为空。');
      if not BrowserCanReadPath(Actor, ActorRole, JsonGetInt(RepoObj, 'id', 0), RequestSvnPath) then
      begin
        SendError(AResponse, 403, '当前账号没有读取该文件的权限。');
        Exit;
      end;
      DataObj := SvnCat(FConfig.SvnLookBin,
        JsonGetStr(RepoObj, 'repoPath', ''),
        RequestSvnPath,
        QueryValue(ARequest, 'rev'),
        FConfig.BrowserMaxTextBytes);
      PublicUrl := BuildSvnPublicUrl(RepoObj, RequestSvnPath, False);
      if PublicUrl <> '' then
        DataObj.Add('publicUrl', PublicUrl);
      SendOk(AResponse, DataObj);
    finally
      RepoObj.Free;
    end;
    Exit;
  end;

  if ((APath = '/api/repos/browser/raw') or
      (Pos('/api/repos/browser/raw/', APath) = 1)) and (ARequest.Method = 'GET') then
  begin
    RepoObj := FStore.GetRepoById(StrToIntDef(QueryValue(ARequest, 'repoId'), 0));
    try
      if not Assigned(RepoObj) then
        raise Exception.Create('仓库不存在。');
      RequestSvnPath := QueryValue(ARequest, 'path');
      if RequestSvnPath = '' then
        raise Exception.Create('文件路径不能为空。');
      if not BrowserCanReadPath(Actor, ActorRole, JsonGetInt(RepoObj, 'id', 0), RequestSvnPath) then
      begin
        SendError(AResponse, 403, '当前账号没有读取该文件的权限。');
        Exit;
      end;
      RawBytes := SvnCatRawBytes(FConfig.SvnLookBin,
        JsonGetStr(RepoObj, 'repoPath', ''),
        RequestSvnPath,
        QueryValue(ARequest, 'rev'));
      SendRawDownload(AResponse, RawBytes, RequestSvnPath);
    finally
      RepoObj.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/browser/history') and (ARequest.Method = 'GET') then
  begin
    RepoObj := FStore.GetRepoById(StrToIntDef(QueryValue(ARequest, 'repoId'), 0));
    try
      if not Assigned(RepoObj) then
        raise Exception.Create('仓库不存在。');
      RequestSvnPath := QueryValue(ARequest, 'path');
      if RequestSvnPath = '' then
        RequestSvnPath := '/';
      if not BrowserCanReadPath(Actor, ActorRole, JsonGetInt(RepoObj, 'id', 0), RequestSvnPath) then
      begin
        SendError(AResponse, 403, '当前账号没有读取该路径历史的权限。');
        Exit;
      end;
      HistoryLimit := StrToIntDef(QueryValue(ARequest, 'limit'), 30);
      SendOk(AResponse, SvnPathHistory(FConfig.SvnLookBin,
        JsonGetStr(RepoObj, 'repoPath', ''),
        RequestSvnPath,
        QueryValue(ARequest, 'rev'),
        HistoryLimit));
    finally
      RepoObj.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/browser/search') and (ARequest.Method = 'GET') then
  begin
    RepoObj := FStore.GetRepoById(StrToIntDef(QueryValue(ARequest, 'repoId'), 0));
    try
      if not Assigned(RepoObj) then
        raise Exception.Create('仓库不存在。');
      RequestSvnPath := QueryValue(ARequest, 'path');
      if RequestSvnPath = '' then
        RequestSvnPath := '/';
      if not BrowserCanEnterPath(Actor, ActorRole, JsonGetInt(RepoObj, 'id', 0), RequestSvnPath) then
      begin
        SendError(AResponse, 403, '当前账号没有在该路径下搜索的权限。');
        Exit;
      end;
      SearchText := QueryValue(ARequest, 'q');
      SearchType := LowerCase(QueryValue(ARequest, 'type'));
      if SearchType = 'content' then
        SearchObj := SvnContentSearch(FConfig.SvnLookBin,
          JsonGetStr(RepoObj, 'repoPath', ''),
          RequestSvnPath,
          QueryValue(ARequest, 'rev'),
          SearchText,
          StrToIntDef(QueryValue(ARequest, 'limit'), 50),
          StrToIntDef(QueryValue(ARequest, 'maxScanFiles'), 200),
          StrToIntDef(QueryValue(ARequest, 'maxFileBytes'), FConfig.BrowserMaxTextBytes div 4))
      else
        SearchObj := SvnSearch(FConfig.SvnLookBin,
          JsonGetStr(RepoObj, 'repoPath', ''),
          RequestSvnPath,
          QueryValue(ARequest, 'rev'),
          SearchText,
          StrToIntDef(QueryValue(ARequest, 'limit'), 100));
      try
        SendOk(AResponse, FilterBrowserSearchForActor(Actor, ActorRole,
          JsonGetInt(RepoObj, 'id', 0), SearchObj));
      finally
        SearchObj.Free;
      end;
    finally
      RepoObj.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/browser/commit') and (ARequest.Method = 'GET') then
  begin
    RepoObj := FStore.GetRepoById(StrToIntDef(QueryValue(ARequest, 'repoId'), 0));
    try
      if not Assigned(RepoObj) then
        raise Exception.Create('仓库不存在。');
      RequestSvnPath := QueryValue(ARequest, 'path');
      if RequestSvnPath = '' then
        RequestSvnPath := '/';
      if not BrowserCanReadPath(Actor, ActorRole, JsonGetInt(RepoObj, 'id', 0), RequestSvnPath) then
      begin
        SendError(AResponse, 403, '当前账号没有读取该路径提交详情的权限。');
        Exit;
      end;
      SendOk(AResponse, BuildBrowserCommitForActor(Actor, ActorRole,
        JsonGetInt(RepoObj, 'id', 0),
        JsonGetStr(RepoObj, 'repoPath', ''),
        QueryValue(ARequest, 'rev'),
        RequestSvnPath));
    finally
      RepoObj.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/browser/blame') and (ARequest.Method = 'GET') then
  begin
    RepoObj := FStore.GetRepoById(StrToIntDef(QueryValue(ARequest, 'repoId'), 0));
    try
      if not Assigned(RepoObj) then
        raise Exception.Create('仓库不存在。');
      RequestSvnPath := QueryValue(ARequest, 'path');
      if RequestSvnPath = '' then
        raise Exception.Create('文件路径不能为空。');
      if not BrowserCanReadPath(Actor, ActorRole, JsonGetInt(RepoObj, 'id', 0), RequestSvnPath) then
      begin
        SendError(AResponse, 403, '当前账号没有读取该文件 Blame 的权限。');
        Exit;
      end;
      SendOk(AResponse, SvnBlame(FConfig.SvnBin,
        JsonGetStr(RepoObj, 'repoPath', ''),
        RequestSvnPath,
        QueryValue(ARequest, 'rev'),
        StrToIntDef(QueryValue(ARequest, 'limit'), 4000)));
    finally
      RepoObj.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/browser/log') and (ARequest.Method = 'GET') then
  begin
    RepoObj := FStore.GetRepoById(StrToIntDef(QueryValue(ARequest, 'repoId'), 0));
    try
      if not Assigned(RepoObj) then
        raise Exception.Create('仓库不存在。');
      if not BrowserCanReadPath(Actor, ActorRole, JsonGetInt(RepoObj, 'id', 0), '/') then
      begin
        SendError(AResponse, 403, '当前账号没有读取仓库根路径权限，暂不提供全仓库日志。');
        Exit;
      end;
      SendOk(AResponse, SvnLog(FConfig.SvnLookBin,
        JsonGetStr(RepoObj, 'repoPath', ''),
        QueryValue(ARequest, 'rev')));
    finally
      RepoObj.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/browser/changed') and (ARequest.Method = 'GET') then
  begin
    RepoObj := FStore.GetRepoById(StrToIntDef(QueryValue(ARequest, 'repoId'), 0));
    try
      if not Assigned(RepoObj) then
        raise Exception.Create('仓库不存在。');
      RequestSvnPath := QueryValue(ARequest, 'path');
      if RequestSvnPath = '' then
        RequestSvnPath := '/';
      if not BrowserCanReadPath(Actor, ActorRole, JsonGetInt(RepoObj, 'id', 0), RequestSvnPath) then
      begin
        SendError(AResponse, 403, '当前账号没有读取该路径变更列表的权限。');
        Exit;
      end;
      DataObj := SvnChanged(FConfig.SvnLookBin,
        JsonGetStr(RepoObj, 'repoPath', ''),
        QueryValue(ARequest, 'rev'));
      try
        SendOk(AResponse, FilterBrowserChangedForActor(Actor, ActorRole,
          JsonGetInt(RepoObj, 'id', 0), DataObj, RequestSvnPath));
      finally
        DataObj.Free;
      end;
    finally
      RepoObj.Free;
    end;
    Exit;
  end;

  if (APath = '/api/repos/browser/diff') and (ARequest.Method = 'GET') then
  begin
    RepoObj := FStore.GetRepoById(StrToIntDef(QueryValue(ARequest, 'repoId'), 0));
    try
      if not Assigned(RepoObj) then
        raise Exception.Create('仓库不存在。');
      RequestSvnPath := QueryValue(ARequest, 'path');
      if RequestSvnPath <> '' then
      begin
        if not BrowserCanReadPath(Actor, ActorRole, JsonGetInt(RepoObj, 'id', 0), RequestSvnPath) then
        begin
          SendError(AResponse, 403, '当前账号没有读取该路径差异的权限。');
          Exit;
        end;
        SendOk(AResponse, SvnPathDiff(FConfig.SvnLookBin,
          JsonGetStr(RepoObj, 'repoPath', ''),
          RequestSvnPath,
          QueryValue(ARequest, 'rev'),
          FConfig.BrowserMaxTextBytes));
        Exit;
      end;
      if not BrowserCanReadPath(Actor, ActorRole, JsonGetInt(RepoObj, 'id', 0), '/') then
      begin
        SendError(AResponse, 403, '当前账号没有读取仓库根路径权限，暂不提供全仓库差异。');
        Exit;
      end;
      SendOk(AResponse, SvnDiff(FConfig.SvnLookBin,
        JsonGetStr(RepoObj, 'repoPath', ''),
        QueryValue(ARequest, 'rev'),
        FConfig.BrowserMaxTextBytes));
    finally
      RepoObj.Free;
    end;
    Exit;
  end;

  if (APath = '/api/permissions/rules') and (ARequest.Method = 'GET') then
  begin
    SendOk(AResponse, FStore.ListRules);
    Exit;
  end;

  if (APath = '/api/permissions/matrix') and (ARequest.Method = 'GET') then
  begin
    SendOk(AResponse, FStore.BuildPermissionMatrix);
    Exit;
  end;

  if (APath = '/api/permissions/quality') and (ARequest.Method = 'GET') then
  begin
    SendOk(AResponse, FStore.BuildRuleQualityReport);
    Exit;
  end;

  if (APath = '/api/permissions/rules') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      SendOk(AResponse, FStore.AddRule(Actor,
        JsonGetInt(Body, 'repoId', 0),
        JsonGetStr(Body, 'path', '/'),
        JsonGetStr(Body, 'subjectType', 'user'),
        JsonGetStr(Body, 'subjectKey', ''),
        JsonGetStr(Body, 'accessLevel', 'none')));
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/permissions/rules/delete') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      FStore.DeleteRule(Actor, JsonGetInt(Body, 'id', 0));
      SendOk(AResponse, TJSONObject.Create);
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/permissions/simulate') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      SendOk(AResponse, FStore.SimulatePermission(
        JsonGetStr(Body, 'username', ''),
        JsonGetInt(Body, 'repoId', 0),
        JsonGetStr(Body, 'path', '/')));
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/permissions/preview') and (ARequest.Method = 'GET') then
  begin
    SendOk(AResponse, FStore.BuildGeneratedPreview);
    Exit;
  end;

  if (APath = '/api/permissions/snapshots') and (ARequest.Method = 'GET') then
  begin
    SendOk(AResponse, FStore.ListSnapshots);
    Exit;
  end;

  if (APath = '/api/permissions/rule-snapshots') and (ARequest.Method = 'GET') then
  begin
    SendOk(AResponse, FStore.ListRuleSnapshots);
    Exit;
  end;

  if (APath = '/api/permissions/rule-snapshots') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      SendOk(AResponse, FStore.CreateRuleSnapshot(Actor, JsonGetStr(Body, 'message', '')));
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/permissions/rule-snapshots/view') and (ARequest.Method = 'GET') then
  begin
    SnapshotObj := FStore.GetRuleSnapshotView(StrToIntDef(QueryValue(ARequest, 'id'), 0));
    if not Assigned(SnapshotObj) then
      raise Exception.Create('结构化规则快照不存在。');
    SendOk(AResponse, SnapshotObj);
    Exit;
  end;

  if (APath = '/api/permissions/rule-snapshots/rollback-preview') and (ARequest.Method = 'GET') then
  begin
    SendOk(AResponse, FStore.BuildRuleSnapshotRollbackPreview(StrToIntDef(QueryValue(ARequest, 'id'), 0)));
    Exit;
  end;

  if (APath = '/api/permissions/rule-snapshots/rollback') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      SendOk(AResponse, FStore.RollbackRuleSnapshot(Actor, JsonGetInt(Body, 'id', 0)));
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/permissions/snapshots/view') and (ARequest.Method = 'GET') then
  begin
    SnapshotObj := FStore.GetSnapshotView(StrToIntDef(QueryValue(ARequest, 'id'), 0));
    if not Assigned(SnapshotObj) then
      raise Exception.Create('快照不存在。');
    SendOk(AResponse, SnapshotObj);
    Exit;
  end;

  if (APath = '/api/permissions/snapshots/rollback-preview') and (ARequest.Method = 'GET') then
  begin
    SendOk(AResponse, FStore.BuildSnapshotRollbackPreview(StrToIntDef(QueryValue(ARequest, 'id'), 0)));
    Exit;
  end;

  if (APath = '/api/permissions/snapshots/rollback') and (ARequest.Method = 'POST') then
  begin
    Body := ParseBodyObject(ARequest);
    try
      SnapshotObj := FStore.GetSnapshot(JsonGetInt(Body, 'id', 0));
      try
        if not Assigned(SnapshotObj) then
          raise Exception.Create('快照不存在。');
        AuthzText := JsonGetStr(SnapshotObj, 'authz', '');
        PasswdText := JsonGetStr(SnapshotObj, 'passwd', '');
        ApplyResult := ApplyGeneratedSvnConfig(
          FConfig.AuthzOutputPath, AuthzText,
          FConfig.PasswdOutputPath, PasswdText,
          FConfig.ConfigBackupDir,
          FConfig.SvnAuthzBin,
          FConfig.EnableAuthzValidate);
        try
          ApplyMessage := '已回滚到快照 #' + IntToStr(JsonGetInt(SnapshotObj, 'id', 0)) + '。' +
            ApplyResult.Message + RunApacheReloadIfNeeded;
          FStore.RecordApplySnapshot(Actor, AuthzText, PasswdText, 'success', ApplyMessage);
          FStore.AddAudit(Actor, 'permission.rollback_snapshot', 'snapshot',
            IntToStr(JsonGetInt(SnapshotObj, 'id', 0)), 'success', ApplyMessage);
        except
          on E: Exception do
          begin
            FStore.RecordApplySnapshot(Actor, AuthzText, PasswdText, 'failed',
              '回滚快照失败：' + E.Message);
            raise;
          end;
        end;

        DataObj := TJSONObject.Create;
        DataObj.Add('snapshotId', JsonGetInt(SnapshotObj, 'id', 0));
        DataObj.Add('authzPath', FConfig.AuthzOutputPath);
        DataObj.Add('passwdPath', FConfig.PasswdOutputPath);
        DataObj.Add('authzBackupPath', ApplyResult.AuthzBackupPath);
        DataObj.Add('passwdBackupPath', ApplyResult.PasswdBackupPath);
        DataObj.Add('message', ApplyMessage);
        SendOk(AResponse, DataObj);
      finally
        SnapshotObj.Free;
      end;
    finally
      Body.Free;
    end;
    Exit;
  end;

  if (APath = '/api/permissions/apply') and (ARequest.Method = 'POST') then
  begin
    AuthzText := FStore.BuildAuthz;
    PasswdText := FStore.BuildPasswd;
    ApplyResult := ApplyGeneratedSvnConfig(
      FConfig.AuthzOutputPath, AuthzText,
      FConfig.PasswdOutputPath, PasswdText,
      FConfig.ConfigBackupDir,
      FConfig.SvnAuthzBin,
      FConfig.EnableAuthzValidate);
    try
      ApplyMessage := ApplyResult.Message + RunApacheReloadIfNeeded;
      FStore.RecordApplySnapshot(Actor, AuthzText, PasswdText, 'success',
        ApplyMessage);
    except
      on E: Exception do
      begin
        FStore.RecordApplySnapshot(Actor, AuthzText, PasswdText, 'failed',
          ApplyResult.Message + ' ' + E.Message);
        raise;
      end;
    end;

    DataObj := TJSONObject.Create;
    DataObj.Add('authzPath', FConfig.AuthzOutputPath);
    DataObj.Add('passwdPath', FConfig.PasswdOutputPath);
    DataObj.Add('authzBackupPath', ApplyResult.AuthzBackupPath);
    DataObj.Add('passwdBackupPath', ApplyResult.PasswdBackupPath);
    DataObj.Add('message', ApplyMessage);
    SendOk(AResponse, DataObj);
    Exit;
  end;

  if (APath = '/api/audit') and (ARequest.Method = 'GET') then
  begin
    SendOk(AResponse, FStore.ListAudit);
    Exit;
  end;

  if (APath = '/api/system/status') and (ARequest.Method = 'GET') then
  begin
    ReposData := FStore.ListRepos;
    try
      SendOk(AResponse, BuildSystemStatus(FConfig, ReposData));
    finally
      ReposData.Free;
    end;
    Exit;
  end;

  SendError(AResponse, 404, '接口不存在：' + APath);
end;

procedure TLiangServer.ServeStatic(ARequest: TFPHTTPConnectionRequest; AResponse: TFPHTTPConnectionResponse);
var
  Path, RelPath, FileName, Ext, ContentType: string;
begin
  Path := RequestPath(ARequest);
  if Path = '/' then
    Path := '/index.html';

  Path := StringReplace(Path, '\', '/', [rfReplaceAll]);
  RelPath := Copy(Path, 2, MaxInt);
  if (Pos('..', Path) > 0) or (Pos(':', RelPath) > 0) or
     ((RelPath <> '') and (RelPath[1] in ['/', '\'])) then
  begin
    SendError(AResponse, 400, '非法路径。');
    Exit;
  end;

  FileName := JoinPathSafe(FConfig.WebRoot, RelPath);
  if not FileExists(FileName) then
  begin
    FileName := JoinPathSafe(FConfig.WebRoot, 'index.html');
    if not FileExists(FileName) then
    begin
      SendError(AResponse, 404, '静态文件不存在。');
      Exit;
    end;
  end;

  Ext := LowerCase(ExtractFileExt(FileName));
  if Ext = '.css' then
    ContentType := 'text/css; charset=utf-8'
  else if Ext = '.js' then
    ContentType := 'application/javascript; charset=utf-8'
  else
    ContentType := 'text/html; charset=utf-8';

  SendText(AResponse, ReadTextFileUtf8(FileName), ContentType);
end;

procedure PrintUsage;
begin
  WriteLn('用法: liangliangsvn [-c conf/app.ini] [--reset-admin-password]');
end;

procedure InitUtf8Runtime;
begin
  { systemd/root 环境可能没有 LANG=UTF-8。
    显式指定 FPC 运行时代码页，避免中文 JSON/SQLite 字符串被保存成 ??。}
  DefaultSystemCodePage := CP_UTF8;
  SetMultiByteConversionCodePage(CP_UTF8);
end;

procedure DeliverBootstrapCredential(AStore: TDataStore);
var
  UserName, Password, CredentialFile, Content: string;
begin
  if not AStore.ConsumeBootstrapCredential(UserName, Password) then
    Exit;

  Content := 'LiangliangSVN 首次管理员账号已创建' + LineEnding +
    '用户名: ' + UserName + LineEnding +
    '密码: ' + Password + LineEnding +
    '请立即登录并修改初始密码。' + LineEnding;
  CredentialFile := Trim(GetEnvironmentVariable('LLSVN_BOOTSTRAP_CREDENTIAL_FILE'));
  if CredentialFile <> '' then
  begin
    { start.sh 通过临时文件把密码显示在启动终端，避免 nohup 将明文长期写入 server.out。 }
    WriteTextFileUtf8(CredentialFile, Content);
    {$IFDEF UNIX}
    fpChmod(PChar(CredentialFile), &600);
    {$ENDIF}
    WriteLn('首次管理员凭据已写入启动脚本的一次性安全通道。');
  end
  else
  begin
    WriteLn('');
    WriteLn('============================================================');
    Write(Content);
    WriteLn('============================================================');
    WriteLn('');
  end;
end;

var
  ConfigFile: string;
  I: Integer;
  ResetAdminPassword: Boolean;
  RecoveryUser, RecoveryPassword: string;
  Config: TAppConfig;
  Store: TDataStore;
  Server: TLiangServer;

begin
  InitUtf8Runtime;
  ConfigFile := 'conf/app.ini';
  ResetAdminPassword := False;
  I := 1;
  while I <= ParamCount do
  begin
    if (ParamStr(I) = '-c') and (I < ParamCount) then
    begin
      Inc(I);
      ConfigFile := ParamStr(I);
    end
    else if (ParamStr(I) = '-h') or (ParamStr(I) = '--help') then
    begin
      PrintUsage;
      Halt(0);
    end;
    if ParamStr(I) = '--reset-admin-password' then
      ResetAdminPassword := True;
    Inc(I);
  end;

  Config := TAppConfig.Create;
  try
    Config.LoadFromFile(ConfigFile);
    EnsureDirExists(Config.DataDir);
    EnsureDirExists(Config.LogDir);

    Store := TDataStore.Create(Config);
    try
      Store.Load;
      if ResetAdminPassword then
      begin
        Store.ResetBootstrapAdminPassword(RecoveryUser, RecoveryPassword);
        WriteLn('');
        WriteLn('============================================================');
        WriteLn('LiangliangSVN 管理员密码已离线重置');
        WriteLn('用户名: ', RecoveryUser);
        WriteLn('密码: ', RecoveryPassword);
        WriteLn('请立即登录并修改该密码。');
        WriteLn('============================================================');
        WriteLn('');
      end
      else
      begin
        DeliverBootstrapCredential(Store);
        Server := TLiangServer.Create(Config, Store);
        try
          Server.Run;
        finally
          Server.Free;
        end;
      end;
    finally
      Store.Free;
    end;
  finally
    Config.Free;
  end;
end.
