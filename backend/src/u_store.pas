unit u_store;

{$mode objfpc}{$H+}
{$codepage UTF8}

interface

uses
  Classes, SysUtils, fpjson, jsonparser, sqlite3conn, sqldb,
  u_common, u_crypto, u_authz, u_config;

type
  { 登录锁定是业务安全状态，不应被 HTTP 层当成普通服务器异常处理。}
  ELoginLocked = class(Exception);

  { TDataStore 是平台持久层门面。
    第二版开始使用 SQLite 保存数据；对外方法保持不变，避免影响 HTTP API 和前端。 }
  TDataStore = class
  private
    FConfig: TAppConfig;
    FConn: TSQLConnection;
    FTrans: TSQLTransaction;
    FClientIp: string;
    FUserAgent: string;
    FBootstrapCreated: Boolean;
    FBootstrapUser: string;
    FBootstrapPassword: string;

    procedure EnsureConnected;
    procedure ExecSQL(const ASQL: string);
    function OpenQuery(const ASQL: string): TSQLQuery;
    function QueryInt(const ASQL: string): Integer;
    function ColumnExists(const ATable, AColumn: string): Boolean;
    procedure EnsureTextColumn(const ATable, AColumn: string);
    function LastInsertId: Integer;
    function AutoIncPrimaryKeySql: string;
    function InsertIgnoreSql(const ASQLiteSql, APgSql: string): string;
    procedure ResetAutoSequences;

    procedure InitSchema;
    procedure EnsureSeedData;
    procedure RepairKnownTextEncoding;
    procedure RepairRepositoryPaths;
    procedure ValidateRepositoryArray(ARepos: TJSONArray; const AContext: string);
    procedure ImportLegacyJsonIfNeeded;
    function IsLoginLocked(const AUserName: string): Boolean;
    procedure RecordLoginFailure(const AUserName: string);
    procedure ClearLoginFailure(const AUserName: string);

    function FindUserByName(const AUserName: string): TJSONObject;
    function FindPublicUserById(const AUserId: Integer): TJSONObject;
    function FindObjectById(const ATable, AIdField: string; const AId: Integer): TJSONObject;
    function ListUsersForConfig: TJSONArray;
    function BuildApachePasswordForUser(const AUserName, APassword: string;
      const AAllowDisabledFallback: Boolean): string;
    function BuildSvnTakeoverData(const AIncludeSecrets: Boolean): TJSONObject;
    function BuildRootJson: TJSONObject;
    function BuildRuleSnapshotContent: TJSONObject;
  public
    constructor Create(AConfig: TAppConfig);
    destructor Destroy; override;

    procedure Load;
    procedure Save;
    function ConsumeBootstrapCredential(out AUserName, APassword: string): Boolean;
    procedure ResetBootstrapAdminPassword(out AUserName, APassword: string);
    function RootClone: TJSONObject;
    procedure SetAuditClientContext(const AClientIp, AUserAgent: string);

    function CheckLogin(const AUserName, APassword: string; out ADisplayName: string): Boolean;
    function GetUserRole(const AUserName: string): string;
    function ListUsers: TJSONArray;
    function AddUser(const AActor, AUserName, ADisplayName, APassword,
      AEmail: string; const AAllowDisabledSvnPassword: Boolean = False): TJSONObject;
    function UpdateUser(const AActor: string; const AUserId: Integer; const ADisplayName, AEmail: string): TJSONObject;
    procedure DeleteUser(const AActor: string; const AUserId: Integer);
    function ResetUserPassword(const AActor: string; const AUserId: Integer; const APassword: string): TJSONObject;
    function SetUserStatus(const AActor: string; const AUserId: Integer; const AStatus: string): TJSONObject;
    function SetUserRole(const AActor: string; const AUserId: Integer; const ARole: string): TJSONObject;

    function ListGroups: TJSONArray;
    function AddGroup(const AActor, AGroupName, ADisplayName, ADescription: string): TJSONObject;
    function UpdateGroup(const AActor: string; const AGroupId: Integer; const ADisplayName, ADescription: string): TJSONObject;
    procedure DeleteGroup(const AActor: string; const AGroupId: Integer);
    function SetGroupMembers(const AActor: string; const AGroupId: Integer; const AMembersCsv: string): TJSONObject;

    function ListRepos: TJSONArray;
    function GetRepoById(const ARepoId: Integer): TJSONObject;
    function AddRepo(const AActor, ARepoKey, ADisplayName, ARepoPath, ADescription: string): TJSONObject;
    function UpdateRepo(const AActor: string; const ARepoId: Integer; const ADisplayName, ARepoPath, ADescription: string): TJSONObject;
    procedure DeleteRepo(const AActor: string; const ARepoId: Integer);

    function ListRules: TJSONArray;
    function AddRule(const AActor: string; const ARepoId: Integer; const APath, ASubjectType, ASubjectKey, AAccessLevel: string): TJSONObject;
    procedure DeleteRule(const AActor: string; const ARuleId: Integer);
    function SimulatePermission(const AUserName: string; const ARepoId: Integer; const APath: string): TJSONObject;
    function BuildPermissionMatrix: TJSONObject;
    function BuildRuleQualityReport: TJSONObject;

    function BuildSvnTakeoverPreview: TJSONObject;
    function ImportExistingSvn(const AActor: string; const AImportRepos, AImportUsers, AImportAuthz, AOverwriteUserPasswords, AClearRules: Boolean): TJSONObject;

    function BuildAuthz: string;
    function BuildPasswd: string;
    function BuildGeneratedPreview: TJSONObject;
    function ListSnapshots: TJSONArray;
    function GetSnapshot(const ASnapshotId: Integer): TJSONObject;
    function GetSnapshotView(const ASnapshotId: Integer): TJSONObject;
    function BuildSnapshotRollbackPreview(const ASnapshotId: Integer): TJSONObject;
    procedure RecordApplySnapshot(const AActor, AAuthz, APasswd, AResult, AMessage: string);
    function ListRuleSnapshots: TJSONArray;
    function CreateRuleSnapshot(const AActor, AMessage: string): TJSONObject;
    function GetRuleSnapshot(const ASnapshotId: Integer): TJSONObject;
    function GetRuleSnapshotView(const ASnapshotId: Integer): TJSONObject;
    function BuildRuleSnapshotRollbackPreview(const ASnapshotId: Integer): TJSONObject;
    function RollbackRuleSnapshot(const AActor: string; const ASnapshotId: Integer): TJSONObject;

    function ListAudit: TJSONArray;
    procedure AddAudit(const AActor, AAction, ATargetType, ATargetId, AResult, AMessage: string);
    procedure AddAuditDetail(const AActor, AAction, ATargetType, ATargetId, AResult, AMessage, ABeforeJson, AAfterJson: string);
    function ExportData: TJSONObject;
    function ImportData(const AActor: string; AImportData: TJSONObject; const AReplace: Boolean): TJSONObject;
  end;

implementation

function SystemAdminDisplayNameUtf8: string;
begin
  { 使用 UTF-8 字节常量，避免不同 Linux locale 下源码中文字面量被误转码。 }
  Result := #$E7#$B3#$BB#$E7#$BB#$9F#$E7#$AE#$A1#$E7#$90#$86#$E5#$91#$98;
end;

function LooksLikeUtf8Mojibake(const AValue: string): Boolean;
begin
  { 常见现象是“系统管理员”变成“ç³»ç»ç®¡çå”。
    该字符串会包含 UTF-8 形式的 Latin1 字符，例如 C3 A7(ç)、C3 A5(å) 和 C2 xx。 }
  Result :=
    (Pos(#$C3#$A7, AValue) > 0) or
    (Pos(#$C3#$A5, AValue) > 0) or
    (Pos(#$C2, AValue) > 0);
end;

function IsSensitiveJsonField(const AName: string): Boolean;
var
  NameText: string;
begin
  NameText := LowerCase(AName);
  Result := (NameText = 'password') or
    (NameText = 'passwordhash') or
    (NameText = 'apachepassword') or
    (NameText = 'password_hash') or
    (NameText = 'apache_password') or
    (NameText = 'passwd');
end;

function RedactJsonText(const AText: string): string; forward;

procedure RedactJsonSecrets(AData: TJSONData);
var
  Obj: TJSONObject;
  Arr: TJSONArray;
  Names: TStringList;
  Child: TJSONData;
  NameText, SafeText: string;
  I: Integer;
begin
  if not Assigned(AData) then
    Exit;

  if AData.JSONType = jtObject then
  begin
    Obj := TJSONObject(AData);
    Names := TStringList.Create;
    try
      { 先复制字段名再修改对象，避免 Delete/Add 改变遍历下标而跳过字段。 }
      for I := 0 to Obj.Count - 1 do
        Names.Add(Obj.Names[I]);
      for I := 0 to Names.Count - 1 do
      begin
        NameText := Names[I];
        Child := Obj.Find(NameText);
        if not Assigned(Child) then
          Continue;
        if IsSensitiveJsonField(NameText) then
        begin
          JsonSetStr(Obj, NameText, '[已脱敏]');
          Continue;
        end;
        if SameText(NameText, 'contentJson') and
           (Child.JSONType = jtString) then
        begin
          SafeText := RedactJsonText(Child.AsString);
          JsonSetStr(Obj, NameText, SafeText);
          Continue;
        end;
        RedactJsonSecrets(Child);
      end;
    finally
      Names.Free;
    end;
  end
  else if AData.JSONType = jtArray then
  begin
    Arr := TJSONArray(AData);
    for I := 0 to Arr.Count - 1 do
      RedactJsonSecrets(Arr.Items[I]);
  end;
end;

function RedactJsonText(const AText: string): string;
var
  Data: TJSONData;
begin
  Result := AText;
  if Trim(AText) = '' then
    Exit;
  try
    Data := GetJSON(AText);
    try
      RedactJsonSecrets(Data);
      Result := Data.AsJSON;
    finally
      Data.Free;
    end;
  except
    { 历史审计文本若不是合法 JSON，但出现明确秘密字段或哈希前缀，
      宁可隐藏整段，也不能把旧版本已经记录的密码哈希继续返回给页面。 }
    if (Pos('password_hash', LowerCase(AText)) > 0) or
       (Pos('passwordhash', LowerCase(AText)) > 0) or
       (Pos('apache_password', LowerCase(AText)) > 0) or
       (Pos('apachepassword', LowerCase(AText)) > 0) or
       (Pos('passwd', LowerCase(AText)) > 0) or
       (Pos('$llsvn', LowerCase(AText)) > 0) or
       (Pos('$apr1$', LowerCase(AText)) > 0) or
       (Pos('$2a$', LowerCase(AText)) > 0) or
       (Pos('$2b$', LowerCase(AText)) > 0) or
       (Pos('$2y$', LowerCase(AText)) > 0) or
       (Pos('{sha}', LowerCase(AText)) > 0) then
      Result := '[历史内容包含敏感字段，已整体脱敏]';
  end;
end;

function RedactPasswdText(const APasswdText: string): string;
var
  Lines, Output: TStringList;
  I, P: Integer;
  LineText, UserName, HashText: string;
begin
  Lines := TStringList.Create;
  Output := TStringList.Create;
  try
    Lines.Text := APasswdText;
    for I := 0 to Lines.Count - 1 do
    begin
      LineText := Lines[I];
      P := Pos(':', LineText);
      if P <= 1 then
      begin
        Output.Add(LineText);
        Continue;
      end;
      UserName := Copy(LineText, 1, P - 1);
      HashText := Copy(LineText, P + 1, MaxInt);
      Output.Add(UserName + ':[密码哈希已脱敏；方案=' +
        ApachePasswordScheme(HashText) + ']');
    end;
    Result := Output.Text;
  finally
    Output.Free;
    Lines.Free;
  end;
end;

function BuildSafePasswdDiff(const AOldText, ANewText: string): TJSONObject;
var
  OldMap, NewMap, Names, DiffLines, Lines: TStringList;
  I, P, AddCount, DeleteCount, ChangeCount: Integer;
  LineText, UserName, OldHash, NewHash: string;

  procedure LoadMap(const AText: string; AMap: TStringList);
  var
    K, SeparatorPos: Integer;
    ItemText, NameText: string;
  begin
    Lines.Text := AText;
    for K := 0 to Lines.Count - 1 do
    begin
      ItemText := Lines[K];
      SeparatorPos := Pos(':', ItemText);
      if SeparatorPos <= 1 then
        Continue;
      NameText := Copy(ItemText, 1, SeparatorPos - 1);
      AMap.Values[NameText] := Copy(ItemText, SeparatorPos + 1, MaxInt);
      if Names.IndexOf(NameText) < 0 then
        Names.Add(NameText);
    end;
  end;

begin
  OldMap := TStringList.Create;
  NewMap := TStringList.Create;
  Names := TStringList.Create;
  DiffLines := TStringList.Create;
  Lines := TStringList.Create;
  try
    OldMap.NameValueSeparator := '=';
    NewMap.NameValueSeparator := '=';
    OldMap.CaseSensitive := False;
    NewMap.CaseSensitive := False;
    Names.CaseSensitive := False;
    Names.Sorted := True;
    Names.Duplicates := dupIgnore;
    LoadMap(AOldText, OldMap);
    LoadMap(ANewText, NewMap);

    AddCount := 0;
    DeleteCount := 0;
    ChangeCount := 0;
    for I := 0 to Names.Count - 1 do
    begin
      UserName := Names[I];
      P := OldMap.IndexOfName(UserName);
      if P >= 0 then
        OldHash := OldMap.ValueFromIndex[P]
      else
        OldHash := '';
      P := NewMap.IndexOfName(UserName);
      if P >= 0 then
        NewHash := NewMap.ValueFromIndex[P]
      else
        NewHash := '';

      if (OldHash = '') and (NewHash <> '') then
      begin
        Inc(AddCount);
        DiffLines.Add('+ ' + UserName + '（新增密码项）');
      end
      else if (OldHash <> '') and (NewHash = '') then
      begin
        Inc(DeleteCount);
        DiffLines.Add('- ' + UserName + '（删除密码项）');
      end
      else if not SecureTextEqual(OldHash, NewHash) then
      begin
        Inc(ChangeCount);
        DiffLines.Add('~ ' + UserName + '（密码哈希已变更）');
      end
      else
        DiffLines.Add('  ' + UserName);
    end;

    Result := TJSONObject.Create;
    Result.Add('text', DiffLines.Text);
    Result.Add('adds', AddCount);
    Result.Add('deletes', DeleteCount);
    Result.Add('changes', ChangeCount);
    Result.Add('changed', (AddCount + DeleteCount + ChangeCount) > 0);
    Result.Add('redacted', True);
  finally
    Lines.Free;
    DiffLines.Free;
    Names.Free;
    NewMap.Free;
    OldMap.Free;
  end;
end;

constructor TDataStore.Create(AConfig: TAppConfig);
begin
  inherited Create;
  FConfig := AConfig;
  { 当前主线聚焦 Linux 本机 SQLite 部署，避免源码包依赖 PostgreSQL FPC 单元。
    PostgreSQL 会作为未来版本特性单独设计和验收。 }
  FConn := TSQLite3Connection.Create(nil);
  FTrans := TSQLTransaction.Create(nil);
  { SQLite 自身以 UTF-8 保存 text。这里显式声明连接字符集，
    配合启动时的运行时代码页设置，避免中文参数被 SQLDB 转成问号。 }
  FConn.CharSet := 'UTF8';
  FConn.Transaction := FTrans;
  FTrans.DataBase := FConn;
  FBootstrapCreated := False;
  FBootstrapUser := '';
  FBootstrapPassword := '';
end;

destructor TDataStore.Destroy;
begin
  if Assigned(FTrans) and FTrans.Active then
    FTrans.Commit;
  FConn.Free;
  FTrans.Free;
  inherited Destroy;
end;

procedure TDataStore.EnsureConnected;
begin
  if FConn.Connected then
    Exit;
  if (FConfig.DatabaseDriver <> '') and (FConfig.DatabaseDriver <> 'sqlite') then
    raise Exception.Create('当前主线仅支持 SQLite 数据库，PostgreSQL 已移入未来版本规划。');

  EnsureDirExists(ExtractFileDir(FConfig.SQLitePath));
  FConn.DatabaseName := FConfig.SQLitePath;
  FConn.Connected := True;
  if not FTrans.Active then
    FTrans.StartTransaction;
end;

procedure TDataStore.ExecSQL(const ASQL: string);
var
  Q: TSQLQuery;
begin
  EnsureConnected;
  Q := TSQLQuery.Create(nil);
  try
    Q.DataBase := FConn;
    Q.Transaction := FTrans;
    Q.SQL.Text := ASQL;
    Q.ExecSQL;
    FTrans.Commit;
    FTrans.StartTransaction;
  finally
    Q.Free;
  end;
end;

function TDataStore.OpenQuery(const ASQL: string): TSQLQuery;
begin
  EnsureConnected;
  Result := TSQLQuery.Create(nil);
  Result.DataBase := FConn;
  Result.Transaction := FTrans;
  Result.SQL.Text := ASQL;
  Result.Open;
end;

function TDataStore.QueryInt(const ASQL: string): Integer;
var
  Q: TSQLQuery;
begin
  Result := 0;
  Q := OpenQuery(ASQL);
  try
    if not Q.EOF then
      Result := Q.Fields[0].AsInteger;
  finally
    Q.Free;
  end;
end;

function TDataStore.ColumnExists(const ATable, AColumn: string): Boolean;
var
  Q: TSQLQuery;
begin
  Result := False;
  Q := OpenQuery('pragma table_info(' + ATable + ')');
  try
    while not Q.EOF do
    begin
      if SameText(Q.FieldByName('name').AsString, AColumn) then
        Exit(True);
      Q.Next;
    end;
  finally
    Q.Free;
  end;
end;

procedure TDataStore.EnsureTextColumn(const ATable, AColumn: string);
begin
  if ColumnExists(ATable, AColumn) then
    Exit;
  ExecSQL('alter table ' + ATable + ' add column ' + AColumn + ' text');
end;

function TDataStore.LastInsertId: Integer;
begin
  Result := QueryInt('select last_insert_rowid()');
end;

function TDataStore.AutoIncPrimaryKeySql: string;
begin
  Result := 'integer primary key autoincrement';
end;

function TDataStore.InsertIgnoreSql(const ASQLiteSql, APgSql: string): string;
begin
  { 当前主线只执行 SQLite。保留第二个参数是为了少改已有调用点。 }
  Result := ASQLiteSql;
end;

procedure TDataStore.ResetAutoSequences;
begin
  { SQLite autoincrement 会根据 sqlite_sequence 自行维护。
    该方法保留给迁移导入流程调用，方便未来数据库扩展时集中处理。 }
end;

procedure TDataStore.InitSchema;
begin
  { 所有建表语句使用 if not exists，便于重复启动和小版本平滑升级。 }
  ExecSQL('create table if not exists sys_user (' +
    'id ' + AutoIncPrimaryKeySql + ',' +
    'username text not null unique,' +
    'display_name text,' +
    'email text,' +
    'status text not null,' +
    'role text not null,' +
    'password_hash text not null,' +
    'apache_password text not null,' +
    'created_at text not null,' +
    'updated_at text not null,' +
    'last_login_at text)');

  ExecSQL('create table if not exists sys_group (' +
    'id ' + AutoIncPrimaryKeySql + ',' +
    'group_name text not null unique,' +
    'display_name text,' +
    'description text,' +
    'status text not null,' +
    'created_at text not null,' +
    'updated_at text not null)');

  ExecSQL('create table if not exists sys_group_member (' +
    'group_id integer not null,' +
    'username text not null,' +
    'primary key(group_id, username))');

  ExecSQL('create table if not exists svn_repository (' +
    'id ' + AutoIncPrimaryKeySql + ',' +
    'repo_key text not null unique,' +
    'display_name text,' +
    'repo_path text,' +
    'description text,' +
    'status text not null,' +
    'created_at text not null,' +
    'updated_at text not null)');

  ExecSQL('create table if not exists svn_path_rule (' +
    'id ' + AutoIncPrimaryKeySql + ',' +
    'repo_id integer not null,' +
    'path text not null,' +
    'subject_type text not null,' +
    'subject_key text,' +
    'access_level text not null,' +
    'enabled integer not null,' +
    'created_at text not null,' +
    'updated_at text not null)');

  ExecSQL('create table if not exists svn_authz_snapshot (' +
    'id ' + AutoIncPrimaryKeySql + ',' +
    'created_at text not null,' +
    'created_by text not null,' +
    'authz text not null,' +
    'passwd text not null,' +
    'result text not null,' +
    'message text)');

  ExecSQL('create table if not exists svn_rule_snapshot (' +
    'id ' + AutoIncPrimaryKeySql + ',' +
    'created_at text not null,' +
    'created_by text not null,' +
    'message text,' +
    'content_json text not null,' +
    'user_count integer not null,' +
    'group_count integer not null,' +
    'repo_count integer not null,' +
    'rule_count integer not null)');

  ExecSQL('create table if not exists audit_log (' +
    'id ' + AutoIncPrimaryKeySql + ',' +
    'created_at text not null,' +
    'actor text,' +
    'action text not null,' +
    'target_type text,' +
    'target_id text,' +
    'result text not null,' +
    'message text)');
  EnsureTextColumn('audit_log', 'client_ip');
  EnsureTextColumn('audit_log', 'user_agent');
  EnsureTextColumn('audit_log', 'before_json');
  EnsureTextColumn('audit_log', 'after_json');

  ExecSQL('create table if not exists login_failure (' +
    'username text primary key,' +
    'fail_count integer not null,' +
    'locked_until text,' +
    'updated_at text not null)');

  { 权限矩阵会按仓库、路径、主体类型、主体标识快速定位规则。
    这里使用普通索引而不是唯一索引，便于兼容旧版本已经产生重复规则的数据。}
  ExecSQL('create index if not exists idx_svn_path_rule_lookup on svn_path_rule(' +
    'repo_id,path,subject_type,subject_key)');
end;

procedure TDataStore.Load;
begin
  EnsureConnected;
  InitSchema;
  ImportLegacyJsonIfNeeded;
  EnsureSeedData;
  RepairKnownTextEncoding;
  { 旧版本允许保存任意 repo_path。启动时先把历史记录收口到
    repo_root/repoKey；无法安全解析的记录标记为 blocked。 }
  RepairRepositoryPaths;
end;

procedure TDataStore.Save;
begin
  { SQLite 模式下各写操作已在本方法内部提交。
    保留 Save 方法是为了兼容第一版调用点。 }
  if Assigned(FTrans) and FTrans.Active then
  begin
    FTrans.Commit;
    FTrans.StartTransaction;
  end;
end;

function TDataStore.ConsumeBootstrapCredential(out AUserName,
  APassword: string): Boolean;
begin
  { 明文密码只允许主程序读取一次，写入启动脚本约定的临时文件或当前终端后
    立即从数据层字段清除，数据库中始终只保存哈希。 }
  Result := FBootstrapCreated and (FBootstrapPassword <> '');
  AUserName := FBootstrapUser;
  APassword := FBootstrapPassword;
  FBootstrapCreated := False;
  FBootstrapUser := '';
  FBootstrapPassword := '';
end;

procedure TDataStore.ResetBootstrapAdminPassword(out AUserName,
  APassword: string);
var
  UserObj: TJSONObject;
  Q: TSQLQuery;
  PlatformHash, ApacheHash: string;
begin
  { 该方法只供离线命令 --reset-admin-password 使用。调用者应先停止服务，
    由操作系统文件权限保护 SQLite；生成的新明文只输出到当前终端。 }
  AUserName := FConfig.BootstrapAdmin;
  UserObj := FindUserByName(AUserName);
  try
    if not Assigned(UserObj) then
      raise Exception.Create('找不到配置中的管理员账号：' + AUserName);
  finally
    UserObj.Free;
  end;

  APassword := GenerateSecurePassword(20);
  ApacheHash := BuildApachePasswordForUser(AUserName, APassword, True);
  PlatformHash := BuildPlatformPasswordHash(APassword);
  Q := TSQLQuery.Create(nil);
  try
    Q.DataBase := FConn;
    Q.Transaction := FTrans;
    Q.SQL.Text := 'update sys_user set password_hash=:password_hash,' +
      'apache_password=:apache_password,status=''enabled'',role=''super'',updated_at=:updated_at ' +
      'where lower(username)=lower(:username)';
    Q.Params.ParamByName('password_hash').AsString := PlatformHash;
    Q.Params.ParamByName('apache_password').AsString := ApacheHash;
    Q.Params.ParamByName('updated_at').AsString := AppNowText;
    Q.Params.ParamByName('username').AsString := AUserName;
    Q.ExecSQL;
    FTrans.Commit;
    FTrans.StartTransaction;
  finally
    Q.Free;
  end;

  { 如果空库启动恰好同时使用恢复命令，丢弃 EnsureSeedData 生成的上一组明文。 }
  FBootstrapCreated := False;
  FBootstrapUser := '';
  FBootstrapPassword := '';
  AddAudit('system', 'bootstrap_admin_password_reset', 'user', AUserName,
    'success', '通过离线命令重置首次管理员密码');
end;

function TDataStore.RootClone: TJSONObject;
begin
  Result := BuildRootJson;
end;

procedure TDataStore.SetAuditClientContext(const AClientIp, AUserAgent: string);
begin
  FClientIp := AClientIp;
  FUserAgent := AUserAgent;
end;

function TDataStore.FindUserByName(const AUserName: string): TJSONObject;
var
  Q: TSQLQuery;
begin
  Result := nil;
  EnsureConnected;
  Q := TSQLQuery.Create(nil);
  try
    Q.DataBase := FConn;
    Q.Transaction := FTrans;
    Q.SQL.Text := 'select * from sys_user where lower(username)=lower(:username)';
    Q.Params.ParamByName('username').AsString := AUserName;
    Q.Open;
    if not Q.EOF then
    begin
      Result := TJSONObject.Create;
      Result.Add('id', Q.FieldByName('id').AsInteger);
      Result.Add('username', Q.FieldByName('username').AsString);
      Result.Add('displayName', Q.FieldByName('display_name').AsString);
      Result.Add('email', Q.FieldByName('email').AsString);
      Result.Add('status', Q.FieldByName('status').AsString);
      Result.Add('role', Q.FieldByName('role').AsString);
      Result.Add('passwordHash', Q.FieldByName('password_hash').AsString);
      Result.Add('apachePassword', Q.FieldByName('apache_password').AsString);
      Result.Add('createdAt', Q.FieldByName('created_at').AsString);
      Result.Add('updatedAt', Q.FieldByName('updated_at').AsString);
      Result.Add('lastLoginAt', Q.FieldByName('last_login_at').AsString);
    end;
  finally
    Q.Free;
  end;
end;

function TDataStore.FindPublicUserById(const AUserId: Integer): TJSONObject;
var
  Q: TSQLQuery;
  ApacheHash, Scheme: string;
begin
  Result := nil;
  Q := OpenQuery('select id,username,display_name,email,status,role,' +
    'apache_password,created_at,updated_at,last_login_at from sys_user where id=' +
    IntToStr(AUserId));
  try
    if Q.EOF then
      Exit;

    { API 用户对象只返回业务字段和密码方案状态，绝不返回任何可离线破解的哈希。 }
    ApacheHash := Q.FieldByName('apache_password').AsString;
    Scheme := ApachePasswordScheme(ApacheHash);
    Result := TJSONObject.Create;
    Result.Add('id', Q.FieldByName('id').AsInteger);
    Result.Add('username', Q.FieldByName('username').AsString);
    Result.Add('displayName', Q.FieldByName('display_name').AsString);
    Result.Add('email', Q.FieldByName('email').AsString);
    Result.Add('status', Q.FieldByName('status').AsString);
    Result.Add('role', Q.FieldByName('role').AsString);
    Result.Add('svnPasswordScheme', Scheme);
    Result.Add('svnPasswordEnabled', Scheme <> 'disabled');
    Result.Add('svnPasswordNeedsReset', Scheme <> 'bcrypt');
    Result.Add('createdAt', Q.FieldByName('created_at').AsString);
    Result.Add('updatedAt', Q.FieldByName('updated_at').AsString);
    Result.Add('lastLoginAt', Q.FieldByName('last_login_at').AsString);
  finally
    Q.Free;
  end;
end;

function TDataStore.BuildApachePasswordForUser(const AUserName,
  APassword: string; const AAllowDisabledFallback: Boolean): string;
begin
  try
    Result := BuildApacheBcryptPassword(FConfig.HtpasswdBin, AUserName,
      APassword, FConfig.HtpasswdBcryptCost);
  except
    on E: Exception do
    begin
      if not AAllowDisabledFallback then
        raise;
      { 首次空库启动可能发生在 SVN/Apache 环境安装之前。
        平台管理员仍需能登录初始化页面，但 Apache 侧使用不可登录标记，
        直到安装 htpasswd 后重新设置密码或成功登录完成自动迁移。 }
      Result := '!';
      WriteLn('安全提示: ', E.Message);
      WriteLn('安全提示: 首次管理员的 SVN Apache 密码暂时禁用；安装 htpasswd 后请重置密码。');
    end;
  end;
end;

function TDataStore.FindObjectById(const ATable, AIdField: string; const AId: Integer): TJSONObject;
var
  Q: TSQLQuery;
  I: Integer;
begin
  Result := nil;
  EnsureConnected;
  Q := OpenQuery('select * from ' + ATable + ' where ' + AIdField + '=' + IntToStr(AId));
  try
    if Q.EOF then
      Exit;
    Result := TJSONObject.Create;
    for I := 0 to Q.Fields.Count - 1 do
      Result.Add(Q.Fields[I].FieldName, Q.Fields[I].AsString);
  finally
    Q.Free;
  end;
end;

procedure TDataStore.EnsureSeedData;
var
  UserObj: TJSONObject;
  InitialPassword: string;
begin
  if QueryInt('select count(*) from sys_user') > 0 then
    Exit;

  InitialPassword := FConfig.BootstrapPassword;
  if InitialPassword = '' then
  begin
    { 空库首次启动时生成 20 位系统安全随机密码，不再交付固定默认密码。 }
    InitialPassword := GenerateSecurePassword(20);
    FBootstrapCreated := True;
    FBootstrapUser := FConfig.BootstrapAdmin;
    FBootstrapPassword := InitialPassword;
  end;

  UserObj := AddUser('system', FConfig.BootstrapAdmin,
    SystemAdminDisplayNameUtf8, InitialPassword, '', True);
  try
    ExecSQL('update sys_user set role=''super'' where username=' +
      QuotedStr(FConfig.BootstrapAdmin));
  finally
    UserObj.Free;
  end;
  AddAudit('system', 'bootstrap_admin', 'user', FConfig.BootstrapAdmin, 'success', '首次启动自动创建默认管理员');
end;

procedure TDataStore.RepairKnownTextEncoding;
var
  Q: TSQLQuery;
  DisplayName: string;
begin
  { 仅修复系统自动创建的默认管理员显示名。
    其他用户可能故意使用英文或特殊字符，不在启动时擅自改写。}
  Q := OpenQuery('select display_name from sys_user where username=' + QuotedStr(FConfig.BootstrapAdmin) + ' limit 1');
  try
    if Q.EOF then
      Exit;
    DisplayName := Q.FieldByName('display_name').AsString;
  finally
    Q.Free;
  end;

  if (Trim(DisplayName) = '') or LooksLikeUtf8Mojibake(DisplayName) then
    ExecSQL('update sys_user set display_name=' + QuotedStr(SystemAdminDisplayNameUtf8) +
      ', updated_at=' + QuotedStr(AppNowText) +
      ' where username=' + QuotedStr(FConfig.BootstrapAdmin));
end;

procedure TDataStore.ValidateRepositoryArray(ARepos: TJSONArray;
  const AContext: string);
var
  I: Integer;
  Obj: TJSONObject;
  RepoKey, SafePath: string;
begin
  if not Assigned(ARepos) then
    Exit;

  for I := 0 to ARepos.Count - 1 do
  begin
    Obj := ARepos.Objects[I];
    RepoKey := JsonGetStr(Obj, 'repoKey', '');
    if not IsSafeKey(RepoKey, 2, 100) then
      raise Exception.Create(AContext + '包含非法仓库标识：' + RepoKey);

    SafePath := ResolveManagedChildDirectory(FConfig.RepoRoot, RepoKey,
      JsonGetStr(Obj, 'repoPath', ''), False);
    { 旧快照允许 repoPath 留空；通过校验后统一写回服务端推导的规范路径。 }
    JsonSetStr(Obj, 'repoPath', SafePath);
  end;
end;

procedure TDataStore.RepairRepositoryPaths;
var
  Q: TSQLQuery;
  Rows: TJSONArray;
  Row: TJSONObject;
  I, ChangedCount, BlockedCount: Integer;
  RepoId: Integer;
  RepoKey, StoredPath, SafePath, ExpectedPath, StatusText: string;
begin
  Rows := TJSONArray.Create;
  ChangedCount := 0;
  BlockedCount := 0;
  try
    Q := OpenQuery('select id,repo_key,repo_path,status from svn_repository order by id');
    try
      while not Q.EOF do
      begin
        Row := TJSONObject.Create;
        Row.Add('id', Q.FieldByName('id').AsInteger);
        Row.Add('repoKey', Q.FieldByName('repo_key').AsString);
        Row.Add('repoPath', Q.FieldByName('repo_path').AsString);
        Row.Add('status', Q.FieldByName('status').AsString);
        Rows.Add(Row);
        Q.Next;
      end;
    finally
      Q.Free;
    end;

    for I := 0 to Rows.Count - 1 do
    begin
      Row := Rows.Objects[I];
      RepoId := JsonGetInt(Row, 'id', 0);
      RepoKey := JsonGetStr(Row, 'repoKey', '');
      StoredPath := JsonGetStr(Row, 'repoPath', '');
      StatusText := JsonGetStr(Row, 'status', 'enabled');

      if IsSafeKey(RepoKey, 2, 100) then
        ExpectedPath := ExpandFileName(
          IncludeTrailingPathDelimiter(FConfig.RepoRoot) + RepoKey)
      else
        ExpectedPath := '';

      try
        if not IsSafeKey(RepoKey, 2, 100) then
          raise Exception.Create('非法仓库标识');
        SafePath := ResolveManagedChildDirectory(FConfig.RepoRoot, RepoKey,
          StoredPath, False);
        if StoredPath <> SafePath then
        begin
          ExecSQL('update svn_repository set repo_path=' + QuotedStr(SafePath) +
            ',updated_at=' + QuotedStr(AppNowText) + ' where id=' + IntToStr(RepoId));
          Inc(ChangedCount);
        end;
      except
        on E: Exception do
        begin
          { 不保留旧的越界绝对路径供后续误用。合法仓库标识改写为服务端
            推导路径；非法标识清空路径，二者都进入 blocked 状态。 }
          SafePath := ExpectedPath;
          if (StoredPath <> SafePath) or (StatusText <> 'blocked') then
          begin
            ExecSQL('update svn_repository set repo_path=' + QuotedStr(SafePath) +
              ',status=''blocked'',updated_at=' + QuotedStr(AppNowText) +
              ' where id=' + IntToStr(RepoId));
            Inc(ChangedCount);
          end;
          Inc(BlockedCount);
        end;
      end;
    end;

    if ChangedCount > 0 then
      AddAudit('system', 'security.repo_path_repair', 'repository', '*',
        'success', '启动时规范化仓库路径 ' + IntToStr(ChangedCount) +
        ' 条，其中阻断 ' + IntToStr(BlockedCount) + ' 条');
  finally
    Rows.Free;
  end;
end;

procedure TDataStore.ImportLegacyJsonIfNeeded;
var
  Text: string;
  Data: TJSONData;
  Root: TJSONObject;
  Arr, Members: TJSONArray;
  Obj: TJSONObject;
  I, J, NewGroupId: Integer;
begin
  { 从第一版 JSON 自动导入一次，便于测试环境平滑升级。
    如果 SQLite 已经有用户，说明不是空库，避免重复导入。 }
  if QueryInt('select count(*) from sys_user') > 0 then
    Exit;
  if not FileExists(FConfig.LegacyStoreFile) then
    Exit;

  Text := ReadTextFileUtf8(FConfig.LegacyStoreFile);
  if Trim(Text) = '' then
    Exit;

  Data := GetJSON(Text);
  try
    if Data.JSONType <> jtObject then
      Exit;
    Root := TJSONObject(Data);

    Arr := TJSONArray(Root.Find('users'));
    if Assigned(Arr) then
    begin
      for I := 0 to Arr.Count - 1 do
      begin
        Obj := Arr.Objects[I];
        ExecSQL('insert into sys_user(username,display_name,email,status,role,password_hash,apache_password,created_at,updated_at,last_login_at) values (' +
          QuotedStr(JsonGetStr(Obj, 'username', '')) + ',' +
          QuotedStr(JsonGetStr(Obj, 'displayName', '')) + ',' +
          QuotedStr(JsonGetStr(Obj, 'email', '')) + ',' +
          QuotedStr(JsonGetStr(Obj, 'status', 'enabled')) + ',' +
          QuotedStr(JsonGetStr(Obj, 'role', 'user')) + ',' +
          QuotedStr(JsonGetStr(Obj, 'passwordHash', '')) + ',' +
          QuotedStr(JsonGetStr(Obj, 'apachePassword', '')) + ',' +
          QuotedStr(JsonGetStr(Obj, 'createdAt', AppNowText)) + ',' +
          QuotedStr(JsonGetStr(Obj, 'updatedAt', AppNowText)) + ',' +
          QuotedStr(JsonGetStr(Obj, 'lastLoginAt', '')) + ')');
      end;
    end;

    Arr := TJSONArray(Root.Find('groups'));
    if Assigned(Arr) then
    begin
      for I := 0 to Arr.Count - 1 do
      begin
        Obj := Arr.Objects[I];
        ExecSQL('insert into sys_group(group_name,display_name,description,status,created_at,updated_at) values (' +
          QuotedStr(JsonGetStr(Obj, 'groupName', '')) + ',' +
          QuotedStr(JsonGetStr(Obj, 'displayName', '')) + ',' +
          QuotedStr(JsonGetStr(Obj, 'description', '')) + ',' +
          QuotedStr(JsonGetStr(Obj, 'status', 'enabled')) + ',' +
          QuotedStr(JsonGetStr(Obj, 'createdAt', AppNowText)) + ',' +
          QuotedStr(JsonGetStr(Obj, 'updatedAt', AppNowText)) + ')');
        NewGroupId := LastInsertId;
        Members := TJSONArray(Obj.Find('members'));
        if Assigned(Members) then
        begin
          for J := 0 to Members.Count - 1 do
            ExecSQL(InsertIgnoreSql(
              'insert or ignore into sys_group_member(group_id,username) values (' +
                IntToStr(NewGroupId) + ',' + QuotedStr(Members.Strings[J]) + ')',
              'insert into sys_group_member(group_id,username) values (' +
                IntToStr(NewGroupId) + ',' + QuotedStr(Members.Strings[J]) + ') on conflict do nothing'));
        end;
      end;
    end;

    Arr := TJSONArray(Root.Find('repos'));
    if Assigned(Arr) then
    begin
      for I := 0 to Arr.Count - 1 do
      begin
        Obj := Arr.Objects[I];
        ExecSQL('insert into svn_repository(repo_key,display_name,repo_path,description,status,created_at,updated_at) values (' +
          QuotedStr(JsonGetStr(Obj, 'repoKey', '')) + ',' +
          QuotedStr(JsonGetStr(Obj, 'displayName', '')) + ',' +
          QuotedStr(JsonGetStr(Obj, 'repoPath', '')) + ',' +
          QuotedStr(JsonGetStr(Obj, 'description', '')) + ',' +
          QuotedStr(JsonGetStr(Obj, 'status', 'enabled')) + ',' +
          QuotedStr(JsonGetStr(Obj, 'createdAt', AppNowText)) + ',' +
          QuotedStr(JsonGetStr(Obj, 'updatedAt', AppNowText)) + ')');
      end;
    end;

    Arr := TJSONArray(Root.Find('rules'));
    if Assigned(Arr) then
    begin
      for I := 0 to Arr.Count - 1 do
      begin
        Obj := Arr.Objects[I];
        ExecSQL('insert into svn_path_rule(repo_id,path,subject_type,subject_key,access_level,enabled,created_at,updated_at) values (' +
          IntToStr(JsonGetInt(Obj, 'repoId', 0)) + ',' +
          QuotedStr(JsonGetStr(Obj, 'path', '/')) + ',' +
          QuotedStr(JsonGetStr(Obj, 'subjectType', 'user')) + ',' +
          QuotedStr(JsonGetStr(Obj, 'subjectKey', '')) + ',' +
          QuotedStr(JsonGetStr(Obj, 'accessLevel', 'none')) + ',' +
          IntToStr(Ord(JsonGetBool(Obj, 'enabled', True))) + ',' +
          QuotedStr(JsonGetStr(Obj, 'createdAt', AppNowText)) + ',' +
          QuotedStr(JsonGetStr(Obj, 'updatedAt', AppNowText)) + ')');
      end;
    end;

    AddAudit('system', 'migration.import_json', 'database', FConfig.DatabaseDriver, 'success', '已从第一版 JSON 数据文件导入当前数据库');
  finally
    Data.Free;
  end;
end;

function TDataStore.IsLoginLocked(const AUserName: string): Boolean;
var
  Q: TSQLQuery;
  LockedUntil: string;
begin
  Result := False;
  Q := OpenQuery('select locked_until from login_failure where lower(username)=lower(' + QuotedStr(AUserName) + ')');
  try
    if not Q.EOF then
    begin
      LockedUntil := Q.FieldByName('locked_until').AsString;
      Result := (LockedUntil <> '') and (LockedUntil > AppNowText);
    end;
  finally
    Q.Free;
  end;
end;

procedure TDataStore.RecordLoginFailure(const AUserName: string);
var
  Q: TSQLQuery;
  FailCount: Integer;
  LockedUntil, NowText: string;
begin
  if AUserName = '' then
    Exit;

  FailCount := 0;
  Q := OpenQuery('select fail_count from login_failure where lower(username)=lower(' + QuotedStr(AUserName) + ')');
  try
    if not Q.EOF then
      FailCount := Q.FieldByName('fail_count').AsInteger;
  finally
    Q.Free;
  end;

  Inc(FailCount);
  NowText := AppNowText;
  LockedUntil := '';
  if FailCount >= FConfig.LoginFailLimit then
    LockedUntil := FormatDateTime('yyyy"-"mm"-"dd"T"hh":"nn":"ss', Now + FConfig.LoginLockMinutes / (24 * 60));

  ExecSQL('delete from login_failure where lower(username)=lower(' + QuotedStr(AUserName) + ')');
  ExecSQL('insert into login_failure(username,fail_count,locked_until,updated_at) values (' +
    QuotedStr(AUserName) + ',' +
    IntToStr(FailCount) + ',' +
    QuotedStr(LockedUntil) + ',' +
    QuotedStr(NowText) + ')');
end;

procedure TDataStore.ClearLoginFailure(const AUserName: string);
begin
  if AUserName = '' then
    Exit;
  ExecSQL('delete from login_failure where lower(username)=lower(' + QuotedStr(AUserName) + ')');
end;

function TDataStore.CheckLogin(const AUserName, APassword: string; out ADisplayName: string): Boolean;
var
  UserObj: TJSONObject;
  Q: TSQLQuery;
  NeedsPlatformUpgrade, ApacheUpgraded: Boolean;
  PlatformHash, ApacheHash, Scheme, UpgradeMessage: string;
begin
  Result := False;
  ADisplayName := '';
  if IsLoginLocked(AUserName) then
    raise ELoginLocked.Create('登录失败次数过多，账号已临时锁定。');

  UserObj := FindUserByName(AUserName);
  try
    if not Assigned(UserObj) then
    begin
      RecordLoginFailure(AUserName);
      Exit;
    end;
    if JsonGetStr(UserObj, 'status', 'enabled') <> 'enabled' then
      Exit;

    PlatformHash := JsonGetStr(UserObj, 'passwordHash', '');
    ApacheHash := JsonGetStr(UserObj, 'apachePassword', '');
    Result := VerifyPlatformPassword(APassword, PlatformHash,
      NeedsPlatformUpgrade);
    if Result then
    begin
      ADisplayName := JsonGetStr(UserObj, 'displayName', AUserName);
      ApacheUpgraded := False;
      if NeedsPlatformUpgrade then
        PlatformHash := BuildPlatformPasswordHash(APassword);

      { 登录时掌握当前明文密码，可把历史 SHA/APR1 或首次启动禁用标记
        平滑升级为 bcrypt。htpasswd 尚未安装时不阻断平台登录，保留原值。 }
      Scheme := ApachePasswordScheme(ApacheHash);
      if Scheme <> 'bcrypt' then
      begin
        try
          ApacheHash := BuildApacheBcryptPassword(FConfig.HtpasswdBin,
            AUserName, APassword, FConfig.HtpasswdBcryptCost);
          ApacheUpgraded := True;
        except
          ApacheUpgraded := False;
        end;
      end;

      Q := TSQLQuery.Create(nil);
      try
        Q.DataBase := FConn;
        Q.Transaction := FTrans;
        Q.SQL.Text := 'update sys_user set password_hash=:password_hash,' +
          'apache_password=:apache_password,last_login_at=:last_login_at,' +
          'updated_at=:updated_at where username=:username';
        Q.Params.ParamByName('password_hash').AsString := PlatformHash;
        Q.Params.ParamByName('apache_password').AsString := ApacheHash;
        Q.Params.ParamByName('last_login_at').AsString := AppNowText;
        Q.Params.ParamByName('updated_at').AsString := AppNowText;
        Q.Params.ParamByName('username').AsString := AUserName;
        Q.ExecSQL;
        FTrans.Commit;
        FTrans.StartTransaction;
      finally
        Q.Free;
      end;
      ClearLoginFailure(AUserName);
      if NeedsPlatformUpgrade or ApacheUpgraded then
      begin
        UpgradeMessage := '';
        if NeedsPlatformUpgrade then
          UpgradeMessage := '平台密码已升级为 PBKDF2-HMAC-SHA256';
        if ApacheUpgraded then
        begin
          if UpgradeMessage <> '' then
            UpgradeMessage := UpgradeMessage + '；';
          UpgradeMessage := UpgradeMessage + 'Apache 密码已升级为 bcrypt';
        end;
        AddAudit(AUserName, 'user.password_hash_upgrade', 'user',
          AUserName, 'success', UpgradeMessage);
      end;
    end
    else
    begin
      RecordLoginFailure(AUserName);
    end;
  finally
    UserObj.Free;
  end;
end;

function TDataStore.GetUserRole(const AUserName: string): string;
var
  UserObj: TJSONObject;
begin
  Result := 'user';
  UserObj := FindUserByName(AUserName);
  try
    if Assigned(UserObj) then
      Result := JsonGetStr(UserObj, 'role', 'user');
    if Result = '' then
      Result := 'user';
  finally
    UserObj.Free;
  end;
end;

function TDataStore.ListUsers: TJSONArray;
var
  Q: TSQLQuery;
  Obj: TJSONObject;
  ApacheHash, Scheme: string;
begin
  Result := TJSONArray.Create;
  Q := OpenQuery('select id,username,display_name,email,status,role,' +
    'apache_password,created_at,updated_at,last_login_at from sys_user order by id');
  try
    while not Q.EOF do
    begin
      Obj := TJSONObject.Create;
      Obj.Add('id', Q.FieldByName('id').AsInteger);
      Obj.Add('username', Q.FieldByName('username').AsString);
      Obj.Add('displayName', Q.FieldByName('display_name').AsString);
      Obj.Add('email', Q.FieldByName('email').AsString);
      Obj.Add('status', Q.FieldByName('status').AsString);
      Obj.Add('role', Q.FieldByName('role').AsString);
      ApacheHash := Q.FieldByName('apache_password').AsString;
      Scheme := ApachePasswordScheme(ApacheHash);
      Obj.Add('svnPasswordScheme', Scheme);
      Obj.Add('svnPasswordEnabled', Scheme <> 'disabled');
      Obj.Add('svnPasswordNeedsReset', Scheme <> 'bcrypt');
      Obj.Add('createdAt', Q.FieldByName('created_at').AsString);
      Obj.Add('updatedAt', Q.FieldByName('updated_at').AsString);
      Obj.Add('lastLoginAt', Q.FieldByName('last_login_at').AsString);
      Result.Add(Obj);
      Q.Next;
    end;
  finally
    Q.Free;
  end;
end;

function TDataStore.ListUsersForConfig: TJSONArray;
var
  Q: TSQLQuery;
  Obj: TJSONObject;
begin
  { 生成 passwd 需要 apache_password，但该字段不能通过 /api/users 暴露给前端。
    所以这里提供仅供内部生成配置文件使用的用户列表。 }
  Result := TJSONArray.Create;
  Q := OpenQuery('select id,username,status,apache_password from sys_user order by id');
  try
    while not Q.EOF do
    begin
      Obj := TJSONObject.Create;
      Obj.Add('id', Q.FieldByName('id').AsInteger);
      Obj.Add('username', Q.FieldByName('username').AsString);
      Obj.Add('status', Q.FieldByName('status').AsString);
      Obj.Add('apachePassword', Q.FieldByName('apache_password').AsString);
      Result.Add(Obj);
      Q.Next;
    end;
  finally
    Q.Free;
  end;
end;

function TDataStore.AddUser(const AActor, AUserName, ADisplayName, APassword,
  AEmail: string; const AAllowDisabledSvnPassword: Boolean): TJSONObject;
var
  ExistingUser: TJSONObject;
  Q: TSQLQuery;
  NowText, PlatformHash, ApacheHash: string;
  NewId: Integer;
begin
  if not IsSafeKey(AUserName, 2, 64) then
    raise Exception.Create('用户名只能包含字母、数字、点、下划线和短横线，长度 2-64。');
  ExistingUser := FindUserByName(AUserName);
  try
    if Assigned(ExistingUser) then
      raise Exception.Create('用户已经存在：' + AUserName);
  finally
    ExistingUser.Free;
  end;
  if APassword = '' then
    raise Exception.Create('密码不能为空。');

  { 先完整生成两类哈希，再开始数据库写入，避免 htpasswd 失败后留下半成品账号。 }
  ApacheHash := BuildApachePasswordForUser(AUserName, APassword,
    AAllowDisabledSvnPassword);
  PlatformHash := BuildPlatformPasswordHash(APassword);
  NowText := AppNowText;
  Q := TSQLQuery.Create(nil);
  try
    Q.DataBase := FConn;
    Q.Transaction := FTrans;
    Q.SQL.Text := 'insert into sys_user(username,display_name,email,status,role,password_hash,apache_password,created_at,updated_at,last_login_at) ' +
      'values(:username,:display_name,:email,:status,:role,:password_hash,:apache_password,:created_at,:updated_at,:last_login_at)';
    Q.Params.ParamByName('username').AsString := AUserName;
    Q.Params.ParamByName('display_name').AsString := ADisplayName;
    Q.Params.ParamByName('email').AsString := AEmail;
    Q.Params.ParamByName('status').AsString := 'enabled';
    Q.Params.ParamByName('role').AsString := 'user';
    Q.Params.ParamByName('password_hash').AsString := PlatformHash;
    Q.Params.ParamByName('apache_password').AsString := ApacheHash;
    Q.Params.ParamByName('created_at').AsString := NowText;
    Q.Params.ParamByName('updated_at').AsString := NowText;
    Q.Params.ParamByName('last_login_at').AsString := '';
    Q.ExecSQL;
    FTrans.Commit;
    FTrans.StartTransaction;
    NewId := LastInsertId;
  finally
    Q.Free;
  end;

  AddAudit(AActor, 'user.add', 'user', AUserName, 'success', '新增用户');
  Result := FindPublicUserById(NewId);
end;

function TDataStore.UpdateUser(const AActor: string; const AUserId: Integer; const ADisplayName, AEmail: string): TJSONObject;
var
  BeforeObj: TJSONObject;
  Q: TSQLQuery;
  UserName, BeforeJson: string;
begin
  BeforeObj := FindPublicUserById(AUserId);
  try
    if not Assigned(BeforeObj) then
      raise Exception.Create('用户不存在。');
    UserName := JsonGetStr(BeforeObj, 'username', IntToStr(AUserId));
    BeforeJson := BeforeObj.AsJSON;
  finally
    BeforeObj.Free;
  end;

  Q := TSQLQuery.Create(nil);
  try
    Q.DataBase := FConn;
    Q.Transaction := FTrans;
    Q.SQL.Text := 'update sys_user set display_name=:display_name,email=:email,updated_at=:updated_at where id=:id';
    Q.Params.ParamByName('display_name').AsString := ADisplayName;
    Q.Params.ParamByName('email').AsString := AEmail;
    Q.Params.ParamByName('updated_at').AsString := AppNowText;
    Q.Params.ParamByName('id').AsInteger := AUserId;
    Q.ExecSQL;
    FTrans.Commit;
    FTrans.StartTransaction;
  finally
    Q.Free;
  end;

  Result := FindPublicUserById(AUserId);
  AddAuditDetail(AActor, 'user.update', 'user', UserName, 'success',
    '修改用户显示名和邮箱', BeforeJson, Result.AsJSON);
end;

procedure TDataStore.DeleteUser(const AActor: string; const AUserId: Integer);
var
  BeforeObj: TJSONObject;
  UserName, BeforeJson: string;
begin
  BeforeObj := FindPublicUserById(AUserId);
  try
    if not Assigned(BeforeObj) then
      raise Exception.Create('用户不存在。');
    UserName := JsonGetStr(BeforeObj, 'username', IntToStr(AUserId));
    if SameText(UserName, AActor) then
      raise Exception.Create('不能删除当前登录用户。');
    BeforeJson := BeforeObj.AsJSON;
  finally
    BeforeObj.Free;
  end;

  { 删除用户时同步清理组成员关系和该用户权限规则，避免 authz 继续输出孤儿主体。 }
  ExecSQL('delete from sys_group_member where lower(username)=lower(' + QuotedStr(UserName) + ')');
  ExecSQL('delete from svn_path_rule where subject_type=''user'' and lower(subject_key)=lower(' + QuotedStr(UserName) + ')');
  ExecSQL('delete from login_failure where lower(username)=lower(' + QuotedStr(UserName) + ')');
  ExecSQL('delete from sys_user where id=' + IntToStr(AUserId));
  AddAuditDetail(AActor, 'user.delete', 'user', UserName, 'success',
    '删除用户，并清理用户组成员关系和用户权限规则', BeforeJson, '{}');
end;

function TDataStore.ResetUserPassword(const AActor: string; const AUserId: Integer; const APassword: string): TJSONObject;
var
  UserObj: TJSONObject;
  Q: TSQLQuery;
  UserName, PlatformHash, ApacheHash: string;
begin
  UserObj := FindPublicUserById(AUserId);
  try
    if not Assigned(UserObj) then
      raise Exception.Create('用户不存在。');
    UserName := JsonGetStr(UserObj, 'username', '');
  finally
    UserObj.Free;
  end;
  if APassword = '' then
    raise Exception.Create('密码不能为空。');

  ApacheHash := BuildApachePasswordForUser(UserName, APassword, False);
  PlatformHash := BuildPlatformPasswordHash(APassword);
  Q := TSQLQuery.Create(nil);
  try
    Q.DataBase := FConn;
    Q.Transaction := FTrans;
    Q.SQL.Text := 'update sys_user set password_hash=:password_hash, apache_password=:apache_password, updated_at=:updated_at where id=:id';
    Q.Params.ParamByName('password_hash').AsString := PlatformHash;
    Q.Params.ParamByName('apache_password').AsString := ApacheHash;
    Q.Params.ParamByName('updated_at').AsString := AppNowText;
    Q.Params.ParamByName('id').AsInteger := AUserId;
    Q.ExecSQL;
    FTrans.Commit;
    FTrans.StartTransaction;
  finally
    Q.Free;
  end;

  Result := FindPublicUserById(AUserId);
  AddAudit(AActor, 'user.reset_password', 'user', UserName, 'success',
    '重置平台密码并生成 Apache bcrypt 密码');
end;

function TDataStore.SetUserStatus(const AActor: string; const AUserId: Integer; const AStatus: string): TJSONObject;
var
  Q: TSQLQuery;
begin
  if (AStatus <> 'enabled') and (AStatus <> 'disabled') then
    raise Exception.Create('用户状态只能是 enabled 或 disabled。');

  Q := TSQLQuery.Create(nil);
  try
    Q.DataBase := FConn;
    Q.Transaction := FTrans;
    Q.SQL.Text := 'update sys_user set status=:status, updated_at=:updated_at where id=:id';
    Q.Params.ParamByName('status').AsString := AStatus;
    Q.Params.ParamByName('updated_at').AsString := AppNowText;
    Q.Params.ParamByName('id').AsInteger := AUserId;
    Q.ExecSQL;
    if Q.RowsAffected = 0 then
      raise Exception.Create('用户不存在。');
    FTrans.Commit;
    FTrans.StartTransaction;
  finally
    Q.Free;
  end;

  Result := FindPublicUserById(AUserId);
  AddAudit(AActor, 'user.status', 'user', JsonGetStr(Result, 'username', ''), 'success', '修改用户状态为 ' + AStatus);
end;

function TDataStore.SetUserRole(const AActor: string; const AUserId: Integer; const ARole: string): TJSONObject;
var
  UserObj: TJSONObject;
  Q: TSQLQuery;
  OldRole, UserName: string;
begin
  if (ARole <> 'super') and (ARole <> 'sysadmin') and (ARole <> 'repo_admin') and
     (ARole <> 'auditor') and (ARole <> 'user') then
    raise Exception.Create('平台角色只能是 super、sysadmin、repo_admin、auditor、user。');

  UserObj := FindObjectById('sys_user', 'id', AUserId);
  try
    if not Assigned(UserObj) then
      raise Exception.Create('用户不存在。');
    OldRole := JsonGetStr(UserObj, 'role', 'user');
    UserName := JsonGetStr(UserObj, 'username', '');
    if (OldRole = 'super') and (ARole <> 'super') and
       (QueryInt('select count(*) from sys_user where role=''super'' and status=''enabled''') <= 1) then
      raise Exception.Create('至少需要保留一个启用状态的超级管理员。');
  finally
    UserObj.Free;
  end;

  Q := TSQLQuery.Create(nil);
  try
    Q.DataBase := FConn;
    Q.Transaction := FTrans;
    Q.SQL.Text := 'update sys_user set role=:role, updated_at=:updated_at where id=:id';
    Q.Params.ParamByName('role').AsString := ARole;
    Q.Params.ParamByName('updated_at').AsString := AppNowText;
    Q.Params.ParamByName('id').AsInteger := AUserId;
    Q.ExecSQL;
    if Q.RowsAffected = 0 then
      raise Exception.Create('用户不存在。');
    FTrans.Commit;
    FTrans.StartTransaction;
  finally
    Q.Free;
  end;

  Result := FindPublicUserById(AUserId);
  AddAudit(AActor, 'user.role', 'user', UserName, 'success', '修改用户角色为 ' + ARole);
end;

function TDataStore.ListGroups: TJSONArray;
var
  Q, MQ: TSQLQuery;
  Obj: TJSONObject;
  Members: TJSONArray;
begin
  Result := TJSONArray.Create;
  Q := OpenQuery('select * from sys_group order by id');
  try
    while not Q.EOF do
    begin
      Obj := TJSONObject.Create;
      Obj.Add('id', Q.FieldByName('id').AsInteger);
      Obj.Add('groupName', Q.FieldByName('group_name').AsString);
      Obj.Add('displayName', Q.FieldByName('display_name').AsString);
      Obj.Add('description', Q.FieldByName('description').AsString);
      Obj.Add('status', Q.FieldByName('status').AsString);
      Obj.Add('createdAt', Q.FieldByName('created_at').AsString);
      Obj.Add('updatedAt', Q.FieldByName('updated_at').AsString);

      Members := TJSONArray.Create;
      MQ := OpenQuery('select username from sys_group_member where group_id=' + Q.FieldByName('id').AsString + ' order by username');
      try
        while not MQ.EOF do
        begin
          Members.Add(MQ.FieldByName('username').AsString);
          MQ.Next;
        end;
      finally
        MQ.Free;
      end;
      Obj.Add('members', Members);

      Result.Add(Obj);
      Q.Next;
    end;
  finally
    Q.Free;
  end;
end;

function TDataStore.AddGroup(const AActor, AGroupName, ADisplayName, ADescription: string): TJSONObject;
var
  Q: TSQLQuery;
  NowText: string;
  NewId: Integer;
begin
  if not IsSafeKey(AGroupName, 2, 64) then
    raise Exception.Create('用户组名只能包含字母、数字、点、下划线和短横线，长度 2-64。');

  NowText := AppNowText;
  Q := TSQLQuery.Create(nil);
  try
    Q.DataBase := FConn;
    Q.Transaction := FTrans;
    Q.SQL.Text := 'insert into sys_group(group_name,display_name,description,status,created_at,updated_at) ' +
      'values(:group_name,:display_name,:description,:status,:created_at,:updated_at)';
    Q.Params.ParamByName('group_name').AsString := AGroupName;
    Q.Params.ParamByName('display_name').AsString := ADisplayName;
    Q.Params.ParamByName('description').AsString := ADescription;
    Q.Params.ParamByName('status').AsString := 'enabled';
    Q.Params.ParamByName('created_at').AsString := NowText;
    Q.Params.ParamByName('updated_at').AsString := NowText;
    Q.ExecSQL;
    FTrans.Commit;
    FTrans.StartTransaction;
    NewId := LastInsertId;
  finally
    Q.Free;
  end;

  AddAudit(AActor, 'group.add', 'group', AGroupName, 'success', '新增用户组');
  Result := FindObjectById('sys_group', 'id', NewId);
end;

function TDataStore.UpdateGroup(const AActor: string; const AGroupId: Integer; const ADisplayName, ADescription: string): TJSONObject;
var
  BeforeObj: TJSONObject;
  Q: TSQLQuery;
  GroupName, BeforeJson: string;
begin
  BeforeObj := FindObjectById('sys_group', 'id', AGroupId);
  try
    if not Assigned(BeforeObj) then
      raise Exception.Create('用户组不存在。');
    GroupName := JsonGetStr(BeforeObj, 'group_name', IntToStr(AGroupId));
    BeforeJson := BeforeObj.AsJSON;
  finally
    BeforeObj.Free;
  end;

  Q := TSQLQuery.Create(nil);
  try
    Q.DataBase := FConn;
    Q.Transaction := FTrans;
    Q.SQL.Text := 'update sys_group set display_name=:display_name,description=:description,updated_at=:updated_at where id=:id';
    Q.Params.ParamByName('display_name').AsString := ADisplayName;
    Q.Params.ParamByName('description').AsString := ADescription;
    Q.Params.ParamByName('updated_at').AsString := AppNowText;
    Q.Params.ParamByName('id').AsInteger := AGroupId;
    Q.ExecSQL;
    FTrans.Commit;
    FTrans.StartTransaction;
  finally
    Q.Free;
  end;

  Result := FindObjectById('sys_group', 'id', AGroupId);
  AddAuditDetail(AActor, 'group.update', 'group', GroupName, 'success',
    '修改用户组显示名和说明', BeforeJson, Result.AsJSON);
end;

procedure TDataStore.DeleteGroup(const AActor: string; const AGroupId: Integer);
var
  BeforeObj: TJSONObject;
  GroupName, BeforeJson: string;
  MemberCount: Integer;
begin
  BeforeObj := FindObjectById('sys_group', 'id', AGroupId);
  try
    if not Assigned(BeforeObj) then
      raise Exception.Create('用户组不存在。');
    GroupName := JsonGetStr(BeforeObj, 'group_name', IntToStr(AGroupId));
    BeforeJson := BeforeObj.AsJSON;
  finally
    BeforeObj.Free;
  end;

  MemberCount := QueryInt('select count(*) from sys_group_member where group_id=' + IntToStr(AGroupId));
  if MemberCount > 0 then
    raise Exception.Create('用户组下还有成员，不能删除。请先移除成员后再删除。');

  { 删除用户组时清理成员关系和以该组为主体的权限规则。 }
  ExecSQL('delete from sys_group_member where group_id=' + IntToStr(AGroupId));
  ExecSQL('delete from svn_path_rule where subject_type=''group'' and lower(subject_key)=lower(' + QuotedStr(GroupName) + ')');
  ExecSQL('delete from sys_group where id=' + IntToStr(AGroupId));
  AddAuditDetail(AActor, 'group.delete', 'group', GroupName, 'success',
    '删除用户组，并清理成员关系和用户组权限规则', BeforeJson, '{}');
end;

function TDataStore.SetGroupMembers(const AActor: string; const AGroupId: Integer; const AMembersCsv: string): TJSONObject;
var
  GroupObj, UserObj: TJSONObject;
  Parts: TStringList;
  Q: TSQLQuery;
  I: Integer;
  UserName: string;
begin
  GroupObj := FindObjectById('sys_group', 'id', AGroupId);
  if not Assigned(GroupObj) then
    raise Exception.Create('用户组不存在。');
  GroupObj.Free;

  Parts := TStringList.Create;
  try
    Parts.Delimiter := ',';
    Parts.StrictDelimiter := True;
    Parts.DelimitedText := AMembersCsv;

    ExecSQL('delete from sys_group_member where group_id=' + IntToStr(AGroupId));
    for I := 0 to Parts.Count - 1 do
    begin
      UserName := Trim(Parts[I]);
      if UserName = '' then
        Continue;
      UserObj := FindUserByName(UserName);
      try
        if not Assigned(UserObj) then
          raise Exception.Create('成员用户不存在：' + UserName);
      finally
        UserObj.Free;
      end;

      Q := TSQLQuery.Create(nil);
      try
        Q.DataBase := FConn;
        Q.Transaction := FTrans;
        Q.SQL.Text := InsertIgnoreSql(
          'insert or ignore into sys_group_member(group_id,username) values(:group_id,:username)',
          'insert into sys_group_member(group_id,username) values(:group_id,:username) on conflict do nothing');
        Q.Params.ParamByName('group_id').AsInteger := AGroupId;
        Q.Params.ParamByName('username').AsString := UserName;
        Q.ExecSQL;
        FTrans.Commit;
        FTrans.StartTransaction;
      finally
        Q.Free;
      end;
    end;
  finally
    Parts.Free;
  end;

  ExecSQL('update sys_group set updated_at=' + QuotedStr(AppNowText) + ' where id=' + IntToStr(AGroupId));
  AddAudit(AActor, 'group.members', 'group', IntToStr(AGroupId), 'success', '维护用户组成员');
  Result := FindObjectById('sys_group', 'id', AGroupId);
end;

function TDataStore.ListRepos: TJSONArray;
var
  Q: TSQLQuery;
  Obj: TJSONObject;
  RepoKey, RepoPath, PathError: string;
  PathSafe: Boolean;
begin
  Result := TJSONArray.Create;
  Q := OpenQuery('select * from svn_repository order by id');
  try
    while not Q.EOF do
    begin
      RepoKey := Q.FieldByName('repo_key').AsString;
      PathSafe := True;
      PathError := '';
      try
        RepoPath := ResolveManagedChildDirectory(FConfig.RepoRoot, RepoKey,
          Q.FieldByName('repo_path').AsString, False);
      except
        on E: Exception do
        begin
          { 列表仍显示被阻断的登记，便于管理员删除或排查；危险路径本身
            不再返回，也绝不会传给 SVN/Hook 文件操作。 }
          RepoPath := '';
          PathSafe := False;
          PathError := E.Message;
        end;
      end;
      Obj := TJSONObject.Create;
      Obj.Add('id', Q.FieldByName('id').AsInteger);
      Obj.Add('repoKey', RepoKey);
      Obj.Add('displayName', Q.FieldByName('display_name').AsString);
      Obj.Add('repoPath', RepoPath);
      Obj.Add('pathSafe', PathSafe);
      Obj.Add('pathError', PathError);
      Obj.Add('description', Q.FieldByName('description').AsString);
      Obj.Add('status', Q.FieldByName('status').AsString);
      Obj.Add('physicalExists', PathSafe and DirectoryExists(RepoPath));
      Obj.Add('createdAt', Q.FieldByName('created_at').AsString);
      Obj.Add('updatedAt', Q.FieldByName('updated_at').AsString);
      Result.Add(Obj);
      Q.Next;
    end;
  finally
    Q.Free;
  end;
end;

function TDataStore.GetRepoById(const ARepoId: Integer): TJSONObject;
var
  Raw: TJSONObject;
  RepoKey, RepoPath: string;
begin
  Raw := FindObjectById('svn_repository', 'id', ARepoId);
  if not Assigned(Raw) then
    Exit(nil);

  { 对外统一使用前端已有的 camelCase 字段名。 }
  Result := TJSONObject.Create;
  try
    Result.Add('id', StrToIntDef(JsonGetStr(Raw, 'id', '0'), 0));
    RepoKey := JsonGetStr(Raw, 'repo_key', '');
    Result.Add('repoKey', RepoKey);
    Result.Add('displayName', JsonGetStr(Raw, 'display_name', ''));
    try
      RepoPath := ResolveManagedChildDirectory(FConfig.RepoRoot, RepoKey,
        JsonGetStr(Raw, 'repo_path', ''), False);
    except
      on E: Exception do
        raise Exception.Create('仓库路径安全检查失败，已拒绝访问：' + E.Message);
    end;
    Result.Add('repoPath', RepoPath);
    Result.Add('pathSafe', True);
    Result.Add('description', JsonGetStr(Raw, 'description', ''));
    Result.Add('status', JsonGetStr(Raw, 'status', 'enabled'));
    Result.Add('physicalExists', DirectoryExists(RepoPath));
    Result.Add('createdAt', JsonGetStr(Raw, 'created_at', ''));
    Result.Add('updatedAt', JsonGetStr(Raw, 'updated_at', ''));
  finally
    Raw.Free;
  end;
end;


function TDataStore.AddRepo(const AActor, ARepoKey, ADisplayName, ARepoPath, ADescription: string): TJSONObject;
var
  Q: TSQLQuery;
  NowText, SafeRepoPath: string;
  NewId: Integer;
begin
  if not IsSafeKey(ARepoKey, 2, 100) then
    raise Exception.Create('仓库标识只能包含字母、数字、点、下划线和短横线，长度 2-100。');
  SafeRepoPath := ResolveManagedChildDirectory(FConfig.RepoRoot, ARepoKey,
    ARepoPath, False);

  NowText := AppNowText;
  Q := TSQLQuery.Create(nil);
  try
    Q.DataBase := FConn;
    Q.Transaction := FTrans;
    Q.SQL.Text := 'insert into svn_repository(repo_key,display_name,repo_path,description,status,created_at,updated_at) ' +
      'values(:repo_key,:display_name,:repo_path,:description,:status,:created_at,:updated_at)';
    Q.Params.ParamByName('repo_key').AsString := ARepoKey;
    Q.Params.ParamByName('display_name').AsString := ADisplayName;
    Q.Params.ParamByName('repo_path').AsString := SafeRepoPath;
    Q.Params.ParamByName('description').AsString := ADescription;
    Q.Params.ParamByName('status').AsString := 'enabled';
    Q.Params.ParamByName('created_at').AsString := NowText;
    Q.Params.ParamByName('updated_at').AsString := NowText;
    Q.ExecSQL;
    FTrans.Commit;
    FTrans.StartTransaction;
    NewId := LastInsertId;
  finally
    Q.Free;
  end;

  AddAudit(AActor, 'repo.add', 'repo', ARepoKey, 'success', '登记仓库');
  Result := GetRepoById(NewId);
end;

function TDataStore.UpdateRepo(const AActor: string; const ARepoId: Integer; const ADisplayName, ARepoPath, ADescription: string): TJSONObject;
var
  BeforeObj: TJSONObject;
  Q: TSQLQuery;
  RepoKey, BeforeJson, SafeRepoPath: string;
begin
  BeforeObj := GetRepoById(ARepoId);
  try
    if not Assigned(BeforeObj) then
      raise Exception.Create('仓库不存在。');
    RepoKey := JsonGetStr(BeforeObj, 'repoKey', IntToStr(ARepoId));
    BeforeJson := BeforeObj.AsJSON;
  finally
    BeforeObj.Free;
  end;
  SafeRepoPath := ResolveManagedChildDirectory(FConfig.RepoRoot, RepoKey,
    ARepoPath, False);

  Q := TSQLQuery.Create(nil);
  try
    Q.DataBase := FConn;
    Q.Transaction := FTrans;
    Q.SQL.Text := 'update svn_repository set display_name=:display_name,repo_path=:repo_path,description=:description,updated_at=:updated_at where id=:id';
    Q.Params.ParamByName('display_name').AsString := ADisplayName;
    Q.Params.ParamByName('repo_path').AsString := SafeRepoPath;
    Q.Params.ParamByName('description').AsString := ADescription;
    Q.Params.ParamByName('updated_at').AsString := AppNowText;
    Q.Params.ParamByName('id').AsInteger := ARepoId;
    Q.ExecSQL;
    FTrans.Commit;
    FTrans.StartTransaction;
  finally
    Q.Free;
  end;

  Result := GetRepoById(ARepoId);
  AddAuditDetail(AActor, 'repo.update', 'repo', RepoKey, 'success',
    '修改仓库显示名、路径和说明', BeforeJson, Result.AsJSON);
end;

procedure TDataStore.DeleteRepo(const AActor: string; const ARepoId: Integer);
var
  RepoObj: TJSONObject;
  RepoKey, RepoPath, BeforeJson: string;
  PathSafe: Boolean;
begin
  { 删除登记不执行任何磁盘写入。这里读取原始行，使管理员能够删除被
    v1.2.2 安全策略阻断的旧越界记录。 }
  RepoObj := FindObjectById('svn_repository', 'id', ARepoId);
  try
    if not Assigned(RepoObj) then
      raise Exception.Create('仓库不存在。');
    RepoKey := JsonGetStr(RepoObj, 'repo_key', IntToStr(ARepoId));
    RepoPath := JsonGetStr(RepoObj, 'repo_path', '');
    BeforeJson := RepoObj.AsJSON;
  finally
    RepoObj.Free;
  end;

  PathSafe := False;
  try
    RepoPath := ResolveManagedChildDirectory(FConfig.RepoRoot, RepoKey,
      RepoPath, False);
    PathSafe := True;
  except
    { 越界或符号链接记录只能删除数据库登记，绝不探测原路径。 }
    PathSafe := False;
  end;

  if PathSafe and DirectoryExists(RepoPath) then
    raise Exception.Create('该仓库登记已存在实体仓库目录，暂不允许删除登记。请先由管理员确认并删除实体仓库目录：' + RepoPath);

  { 只删除平台登记和关联权限规则，不删除磁盘上的 SVN 仓库目录。
    物理删除仓库风险很高，应由运维在服务器上单独确认。}
  ExecSQL('delete from svn_path_rule where repo_id=' + IntToStr(ARepoId));
  ExecSQL('delete from svn_repository where id=' + IntToStr(ARepoId));
  AddAuditDetail(AActor, 'repo.delete_registration', 'repo', RepoKey, 'success',
    '删除仓库登记，不删除物理仓库目录', BeforeJson, '{}');
end;

function TDataStore.ListRules: TJSONArray;
var
  Q: TSQLQuery;
  Obj: TJSONObject;
begin
  Result := TJSONArray.Create;
  Q := OpenQuery('select * from svn_path_rule order by id');
  try
    while not Q.EOF do
    begin
      Obj := TJSONObject.Create;
      Obj.Add('id', Q.FieldByName('id').AsInteger);
      Obj.Add('repoId', Q.FieldByName('repo_id').AsInteger);
      Obj.Add('path', Q.FieldByName('path').AsString);
      Obj.Add('subjectType', Q.FieldByName('subject_type').AsString);
      Obj.Add('subjectKey', Q.FieldByName('subject_key').AsString);
      Obj.Add('accessLevel', Q.FieldByName('access_level').AsString);
      Obj.Add('enabled', Q.FieldByName('enabled').AsInteger <> 0);
      Obj.Add('createdAt', Q.FieldByName('created_at').AsString);
      Obj.Add('updatedAt', Q.FieldByName('updated_at').AsString);
      Result.Add(Obj);
      Q.Next;
    end;
  finally
    Q.Free;
  end;
end;

function PathMatchesRule(const ARulePath, ATargetPath: string): Boolean; forward;

function TDataStore.BuildRuleQualityReport: TJSONObject;
var
  Users, Groups, Repos, Rules: TJSONArray;
  Errors, Warnings, Infos: TJSONArray;
  SeenKeys: TStringList;
  I, J: Integer;
  RuleObj, OtherRule: TJSONObject;
  RuleId, RepoId: Integer;
  RulePath, SubjectType, SubjectKey, AccessLevel, RuleKey, SubjectStatus: string;

  procedure AddIssue(AList: TJSONArray; const ASeverity, ACode, AMessage: string; const ARule: TJSONObject);
  var
    Issue: TJSONObject;
  begin
    Issue := TJSONObject.Create;
    Issue.Add('severity', ASeverity);
    Issue.Add('code', ACode);
    Issue.Add('message', AMessage);
    if Assigned(ARule) then
    begin
      Issue.Add('ruleId', JsonGetInt(ARule, 'id', 0));
      Issue.Add('repoId', JsonGetInt(ARule, 'repoId', 0));
      Issue.Add('path', JsonGetStr(ARule, 'path', ''));
      Issue.Add('subjectType', JsonGetStr(ARule, 'subjectType', ''));
      Issue.Add('subjectKey', JsonGetStr(ARule, 'subjectKey', ''));
    end;
    AList.Add(Issue);
  end;

  function RepoExists(const ARepoId: Integer): Boolean;
  var
    K: Integer;
  begin
    Result := False;
    for K := 0 to Repos.Count - 1 do
    begin
      if JsonGetInt(Repos.Objects[K], 'id', 0) = ARepoId then
        Exit(True);
    end;
  end;

  function UserStatus(const AUserName: string; out AStatus: string): Boolean;
  var
    K: Integer;
  begin
    Result := False;
    AStatus := '';
    for K := 0 to Users.Count - 1 do
    begin
      if SameText(JsonGetStr(Users.Objects[K], 'username', ''), AUserName) then
      begin
        AStatus := JsonGetStr(Users.Objects[K], 'status', 'enabled');
        Exit(True);
      end;
    end;
  end;

  function GroupStatus(const AGroupName: string; out AStatus: string): Boolean;
  var
    K: Integer;
  begin
    Result := False;
    AStatus := '';
    for K := 0 to Groups.Count - 1 do
    begin
      if SameText(JsonGetStr(Groups.Objects[K], 'groupName', ''), AGroupName) then
      begin
        AStatus := JsonGetStr(Groups.Objects[K], 'status', 'enabled');
        Exit(True);
      end;
    end;
  end;

  function SameSubject(const ALeft, ARight: TJSONObject): Boolean;
  begin
    Result :=
      (JsonGetInt(ALeft, 'repoId', 0) = JsonGetInt(ARight, 'repoId', 0)) and
      (JsonGetStr(ALeft, 'subjectType', '') = JsonGetStr(ARight, 'subjectType', '')) and
      SameText(JsonGetStr(ALeft, 'subjectKey', ''), JsonGetStr(ARight, 'subjectKey', ''));
  end;

begin
  Users := ListUsers;
  Groups := ListGroups;
  Repos := ListRepos;
  Rules := ListRules;
  Errors := TJSONArray.Create;
  Warnings := TJSONArray.Create;
  Infos := TJSONArray.Create;
  SeenKeys := TStringList.Create;
  try
    for I := 0 to Rules.Count - 1 do
    begin
      RuleObj := Rules.Objects[I];
      RuleId := JsonGetInt(RuleObj, 'id', 0);
      RepoId := JsonGetInt(RuleObj, 'repoId', 0);
      RulePath := NormalizeSvnPath(JsonGetStr(RuleObj, 'path', '/'));
      SubjectType := JsonGetStr(RuleObj, 'subjectType', '');
      SubjectKey := JsonGetStr(RuleObj, 'subjectKey', '');
      AccessLevel := JsonGetStr(RuleObj, 'accessLevel', '');

      if not RepoExists(RepoId) then
        AddIssue(Errors, 'error', 'repo_missing', '规则 #' + IntToStr(RuleId) + ' 引用的仓库不存在。', RuleObj);

      if (SubjectType <> 'user') and (SubjectType <> 'group') and (SubjectType <> 'all') then
        AddIssue(Errors, 'error', 'subject_type_invalid', '规则 #' + IntToStr(RuleId) + ' 的主体类型无效。', RuleObj);

      if (AccessLevel <> 'none') and (AccessLevel <> 'r') and (AccessLevel <> 'rw') then
        AddIssue(Errors, 'error', 'access_invalid', '规则 #' + IntToStr(RuleId) + ' 的权限值无效。', RuleObj);

      if (SubjectType <> 'all') and (Trim(SubjectKey) = '') then
        AddIssue(Errors, 'error', 'subject_empty', '规则 #' + IntToStr(RuleId) + ' 的主体不能为空。', RuleObj);

      if SubjectType = 'user' then
      begin
        if not UserStatus(SubjectKey, SubjectStatus) then
          AddIssue(Errors, 'error', 'user_missing', '规则 #' + IntToStr(RuleId) + ' 引用的用户不存在：' + SubjectKey, RuleObj)
        else if SubjectStatus <> 'enabled' then
          AddIssue(Warnings, 'warning', 'user_disabled', '规则 #' + IntToStr(RuleId) + ' 引用的用户不是启用状态：' + SubjectKey, RuleObj);
      end;

      if SubjectType = 'group' then
      begin
        if not GroupStatus(SubjectKey, SubjectStatus) then
          AddIssue(Errors, 'error', 'group_missing', '规则 #' + IntToStr(RuleId) + ' 引用的用户组不存在：' + SubjectKey, RuleObj)
        else if SubjectStatus <> 'enabled' then
          AddIssue(Warnings, 'warning', 'group_disabled', '规则 #' + IntToStr(RuleId) + ' 引用的用户组不是启用状态：' + SubjectKey, RuleObj);
      end;

      if (SubjectType = 'all') and (Trim(SubjectKey) <> '') then
        AddIssue(Warnings, 'warning', 'all_subject_key_ignored', '规则 #' + IntToStr(RuleId) + ' 是 all 主体，主体值会被忽略。', RuleObj);

      if RulePath <> JsonGetStr(RuleObj, 'path', '/') then
        AddIssue(Infos, 'info', 'path_normalized', '规则 #' + IntToStr(RuleId) + ' 路径会规范化为 ' + RulePath + '。', RuleObj);

      RuleKey := IntToStr(RepoId) + '|' + RulePath + '|' + SubjectType + '|' + LowerCase(SubjectKey);
      if SeenKeys.IndexOf(RuleKey) >= 0 then
        AddIssue(Errors, 'error', 'duplicate_rule', '规则 #' + IntToStr(RuleId) + ' 与已有规则重复，会生成冲突 authz 行。', RuleObj)
      else
        SeenKeys.Add(RuleKey);
    end;

    for I := 0 to Rules.Count - 1 do
    begin
      RuleObj := Rules.Objects[I];
      if not JsonGetBool(RuleObj, 'enabled', True) then
        Continue;
      for J := I + 1 to Rules.Count - 1 do
      begin
        OtherRule := Rules.Objects[J];
        if not JsonGetBool(OtherRule, 'enabled', True) then
          Continue;
        if not SameSubject(RuleObj, OtherRule) then
          Continue;
        if NormalizeSvnPath(JsonGetStr(RuleObj, 'path', '/')) =
           NormalizeSvnPath(JsonGetStr(OtherRule, 'path', '/')) then
          Continue;

        if PathMatchesRule(JsonGetStr(RuleObj, 'path', '/'), JsonGetStr(OtherRule, 'path', '/')) then
          AddIssue(Infos, 'info', 'rule_overridden_by_child',
            '规则 #' + IntToStr(JsonGetInt(RuleObj, 'id', 0)) + ' 在子路径 ' +
            NormalizeSvnPath(JsonGetStr(OtherRule, 'path', '/')) + ' 可能被更具体规则覆盖。', RuleObj)
        else if PathMatchesRule(JsonGetStr(OtherRule, 'path', '/'), JsonGetStr(RuleObj, 'path', '/')) then
          AddIssue(Infos, 'info', 'rule_overrides_parent',
            '规则 #' + IntToStr(JsonGetInt(OtherRule, 'id', 0)) + ' 是更具体路径规则，可能覆盖父路径权限。', OtherRule);
      end;
    end;

    Result := TJSONObject.Create;
    Result.Add('ok', Errors.Count = 0);
    Result.Add('errorCount', Errors.Count);
    Result.Add('warningCount', Warnings.Count);
    Result.Add('infoCount', Infos.Count);
    Result.Add('errors', Errors);
    Errors := nil;
    Result.Add('warnings', Warnings);
    Warnings := nil;
    Result.Add('infos', Infos);
    Infos := nil;
  finally
    SeenKeys.Free;
    Infos.Free;
    Warnings.Free;
    Errors.Free;
    Rules.Free;
    Repos.Free;
    Groups.Free;
    Users.Free;
  end;
end;

function LastPathPart(const APath: string): string;
var
  I: Integer;
  Text: string;
begin
  Text := ExcludeTrailingPathDelimiter(StringReplace(APath, '\', '/', [rfReplaceAll]));
  Result := Text;
  for I := Length(Text) downto 1 do
  begin
    if Text[I] = '/' then
    begin
      Result := Copy(Text, I + 1, MaxInt);
      Exit;
    end;
  end;
end;

function SplitConfigPair(const ALine: string; out AName, AValue: string): Boolean;
var
  P: Integer;
begin
  P := Pos('=', ALine);
  Result := P > 0;
  if not Result then
    Exit;
  AName := Trim(Copy(ALine, 1, P - 1));
  AValue := Trim(Copy(ALine, P + 1, MaxInt));
end;

function SplitPasswdPair(const ALine: string; out AName, AValue: string): Boolean;
var
  P: Integer;
begin
  P := Pos(':', ALine);
  Result := P > 1;
  if not Result then
    Exit;
  AName := Trim(Copy(ALine, 1, P - 1));
  AValue := Trim(Copy(ALine, P + 1, MaxInt));
end;

function MaskSecret(const AValue: string): string;
begin
  if AValue = '' then
    Exit('');
  if Length(AValue) <= 12 then
    Result := StringOfChar('*', Length(AValue))
  else
    Result := Copy(AValue, 1, 8) + '...' + IntToStr(Length(AValue)) + '字节';
end;

function NormalizeImportedAccess(const AValue: string; out AAccess: string): Boolean;
var
  Text: string;
begin
  Text := LowerCase(Trim(AValue));
  if Text = '' then
    AAccess := 'none'
  else if Text = 'r' then
    AAccess := 'r'
  else if Text = 'rw' then
    AAccess := 'rw'
  else
    AAccess := '';
  Result := AAccess <> '';
end;

function TDataStore.BuildSvnTakeoverData(const AIncludeSecrets: Boolean): TJSONObject;
var
  Repos, Users, Groups, Rules, Warnings, Members: TJSONArray;
  Counts, Obj: TJSONObject;
  SR: TSearchRec;
  Lines, Parts, Seen: TStringList;
  LineNo, P: Integer;
  RepoRoot, RepoPath, RepoKey, LineText, SectionName, NamePart, ValuePart: string;
  RulePath, SubjectType, SubjectKey, AccessLevel: string;
  AppliesAllRepos: Boolean;

  procedure AddWarning(const AMessage: string);
  begin
    Warnings.Add(AMessage);
  end;

  function IsSvnRepoDir(const APath: string): Boolean;
  begin
    Result :=
      FileExists(IncludeTrailingPathDelimiter(APath) + 'format') and
      DirectoryExists(IncludeTrailingPathDelimiter(APath) + 'db') and
      DirectoryExists(IncludeTrailingPathDelimiter(APath) + 'conf');
  end;

  function RepoExistsInDb(const AKey: string): Boolean;
  begin
    Result := QueryInt('select count(*) from svn_repository where lower(repo_key)=lower(' + QuotedStr(AKey) + ')') > 0;
  end;

  function UserExistsInDb(const AUserName: string): Boolean;
  begin
    Result := QueryInt('select count(*) from sys_user where lower(username)=lower(' + QuotedStr(AUserName) + ')') > 0;
  end;

  function GroupExistsInDb(const AGroupName: string): Boolean;
  begin
    Result := QueryInt('select count(*) from sys_group where lower(group_name)=lower(' + QuotedStr(AGroupName) + ')') > 0;
  end;

  function RepoKnownInScanOrDb(const AKey: string): Boolean;
  var
    K: Integer;
  begin
    Result := RepoExistsInDb(AKey);
    if Result then
      Exit;
    for K := 0 to Repos.Count - 1 do
    begin
      if SameText(JsonGetStr(Repos.Objects[K], 'repoKey', ''), AKey) then
        Exit(True);
    end;
  end;

  procedure ParseMemberList(const AText: string; ATarget: TJSONArray);
  var
    K: Integer;
    MemberName: string;
  begin
    Parts.Clear;
    Parts.Delimiter := ',';
    Parts.StrictDelimiter := True;
    Parts.DelimitedText := AText;
    for K := 0 to Parts.Count - 1 do
    begin
      MemberName := Trim(Parts[K]);
      if MemberName = '' then
        Continue;
      if Copy(MemberName, 1, 1) = '@' then
      begin
        AddWarning('用户组成员 ' + MemberName + ' 是嵌套组，当前版本暂不导入嵌套关系。');
        Continue;
      end;
      if not IsSafeKey(MemberName, 2, 64) then
      begin
        AddWarning('用户组成员名不符合平台规则，已跳过：' + MemberName);
        Continue;
      end;
      ATarget.Add(MemberName);
    end;
  end;

begin
  Repos := TJSONArray.Create;
  Users := TJSONArray.Create;
  Groups := TJSONArray.Create;
  Rules := TJSONArray.Create;
  Warnings := TJSONArray.Create;
  Lines := TStringList.Create;
  Parts := TStringList.Create;
  Seen := TStringList.Create;
  try
    RepoRoot := ExcludeTrailingPathDelimiter(FConfig.RepoRoot);

    if not DirectoryExists(RepoRoot) then
      AddWarning('仓库根目录不存在或当前服务无权访问：' + RepoRoot)
    else if FindFirst(IncludeTrailingPathDelimiter(RepoRoot) + '*', faDirectory, SR) = 0 then
    begin
      try
        repeat
          if (SR.Name = '.') or (SR.Name = '..') then
            Continue;
          if (SR.Attr and faDirectory) = 0 then
            Continue;

          RepoPath := IncludeTrailingPathDelimiter(RepoRoot) + SR.Name;
          try
            { 接管扫描也必须走统一边界；尤其不能跟随 repo_root 下指向
              任意外部目录的符号链接去读取或登记仓库。 }
            RepoPath := ResolveManagedChildDirectory(FConfig.RepoRoot,
              SR.Name, RepoPath, True);
          except
            on E: Exception do
            begin
              AddWarning('仓库目录未通过路径安全检查，已跳过：' + SR.Name +
                '；' + E.Message);
              Continue;
            end;
          end;
          if not IsSvnRepoDir(RepoPath) then
            Continue;

          RepoKey := SR.Name;
          Obj := TJSONObject.Create;
          Obj.Add('repoKey', RepoKey);
          Obj.Add('displayName', RepoKey);
          Obj.Add('repoPath', RepoPath);
          Obj.Add('valid', IsSafeKey(RepoKey, 2, 100));
          Obj.Add('existsInDb', RepoExistsInDb(RepoKey));
          Obj.Add('physicalExists', True);
          if not IsSafeKey(RepoKey, 2, 100) then
            AddWarning('仓库目录名不符合平台仓库标识规则，需手工处理：' + RepoKey);
          Repos.Add(Obj);
        until FindNext(SR) <> 0;
      finally
        FindClose(SR);
      end;
    end;

    Seen.Clear;
    if not FileExists(FConfig.PasswdOutputPath) then
      AddWarning('passwd 文件不存在或当前服务无权访问：' + FConfig.PasswdOutputPath)
    else
    begin
      Lines.Text := ReadTextFileUtf8(FConfig.PasswdOutputPath);
      for LineNo := 0 to Lines.Count - 1 do
      begin
        LineText := Trim(Lines[LineNo]);
        if (LineText = '') or (Copy(LineText, 1, 1) = '#') or (Copy(LineText, 1, 1) = ';') then
          Continue;
        if not SplitPasswdPair(LineText, NamePart, ValuePart) then
        begin
          AddWarning('passwd 第 ' + IntToStr(LineNo + 1) + ' 行格式无法识别，已跳过。');
          Continue;
        end;
        if Seen.IndexOf(LowerCase(NamePart)) >= 0 then
        begin
          AddWarning('passwd 中发现重复用户，后续重复项已跳过：' + NamePart);
          Continue;
        end;
        Seen.Add(LowerCase(NamePart));

        Obj := TJSONObject.Create;
        Obj.Add('username', NamePart);
        Obj.Add('displayName', NamePart);
        Obj.Add('valid', IsSafeKey(NamePart, 2, 64));
        Obj.Add('existsInDb', UserExistsInDb(NamePart));
        Obj.Add('hashPreview', MaskSecret(ValuePart));
        Obj.Add('hashLength', Length(ValuePart));
        if AIncludeSecrets then
          Obj.Add('apachePassword', ValuePart);
        if not IsSafeKey(NamePart, 2, 64) then
          AddWarning('passwd 用户名不符合平台规则，导入时会跳过：' + NamePart);
        Users.Add(Obj);
      end;
    end;

    if not FileExists(FConfig.AuthzOutputPath) then
      AddWarning('authz 文件不存在或当前服务无权访问：' + FConfig.AuthzOutputPath)
    else
    begin
      Lines.Text := ReadTextFileUtf8(FConfig.AuthzOutputPath);
      SectionName := '';
      Seen.Clear;
      for LineNo := 0 to Lines.Count - 1 do
      begin
        LineText := Trim(Lines[LineNo]);
        if (LineText = '') or (Copy(LineText, 1, 1) = '#') or (Copy(LineText, 1, 1) = ';') then
          Continue;

        if (Copy(LineText, 1, 1) = '[') and (Copy(LineText, Length(LineText), 1) = ']') then
        begin
          SectionName := Trim(Copy(LineText, 2, Length(LineText) - 2));
          Continue;
        end;

        if SectionName = '' then
        begin
          AddWarning('authz 第 ' + IntToStr(LineNo + 1) + ' 行不属于任何 section，已跳过。');
          Continue;
        end;

        if not SplitConfigPair(LineText, NamePart, ValuePart) then
        begin
          AddWarning('authz 第 ' + IntToStr(LineNo + 1) + ' 行格式无法识别，已跳过。');
          Continue;
        end;

        if SameText(SectionName, 'groups') then
        begin
          Members := TJSONArray.Create;
          ParseMemberList(ValuePart, Members);
          Obj := TJSONObject.Create;
          Obj.Add('groupName', NamePart);
          Obj.Add('displayName', NamePart);
          Obj.Add('valid', IsSafeKey(NamePart, 2, 64));
          Obj.Add('existsInDb', GroupExistsInDb(NamePart));
          Obj.Add('members', Members);
          if not IsSafeKey(NamePart, 2, 64) then
            AddWarning('authz 用户组名不符合平台规则，导入时会跳过：' + NamePart);
          Groups.Add(Obj);
          Continue;
        end;

        if SameText(SectionName, 'aliases') then
        begin
          AddWarning('authz [aliases] 暂不导入，行 ' + IntToStr(LineNo + 1) + ' 已跳过。');
          Continue;
        end;

        AppliesAllRepos := False;
        RepoKey := '';
        RulePath := '';
        P := Pos(':', SectionName);
        if P > 0 then
        begin
          RepoKey := Trim(Copy(SectionName, 1, P - 1));
          RulePath := Trim(Copy(SectionName, P + 1, MaxInt));
        end
        else if Copy(SectionName, 1, 1) = '/' then
        begin
          AppliesAllRepos := True;
          RepoKey := '*';
          RulePath := SectionName;
        end
        else
        begin
          AddWarning('authz section [' + SectionName + '] 不是仓库路径权限，已跳过。');
          Continue;
        end;

        if (not AppliesAllRepos) and (not RepoKnownInScanOrDb(RepoKey)) then
          AddWarning('authz 引用了未扫描到且数据库未登记的仓库：' + RepoKey);

        if not NormalizeImportedAccess(ValuePart, AccessLevel) then
        begin
          AddWarning('authz 第 ' + IntToStr(LineNo + 1) + ' 行权限值不是 r/rw/空，已跳过：' + ValuePart);
          Continue;
        end;

        SubjectKey := Trim(NamePart);
        if SubjectKey = '*' then
        begin
          SubjectType := 'all';
          SubjectKey := '';
        end
        else if Copy(SubjectKey, 1, 1) = '@' then
        begin
          SubjectType := 'group';
          SubjectKey := Copy(SubjectKey, 2, MaxInt);
        end
        else if (Copy(SubjectKey, 1, 1) = '&') or (Copy(SubjectKey, 1, 1) = '~') then
        begin
          AddWarning('authz 第 ' + IntToStr(LineNo + 1) + ' 行使用 alias/反向主体，当前版本暂不导入：' + NamePart);
          Continue;
        end
        else
          SubjectType := 'user';

        if (SubjectType <> 'all') and (not IsSafeKey(SubjectKey, 2, 64)) then
        begin
          AddWarning('authz 第 ' + IntToStr(LineNo + 1) + ' 行主体名不符合平台规则，已跳过：' + NamePart);
          Continue;
        end;

        Obj := TJSONObject.Create;
        Obj.Add('section', SectionName);
        Obj.Add('repoKey', RepoKey);
        Obj.Add('appliesAllRepos', AppliesAllRepos);
        Obj.Add('path', NormalizeSvnPath(RulePath));
        Obj.Add('subjectType', SubjectType);
        Obj.Add('subjectKey', SubjectKey);
        Obj.Add('accessLevel', AccessLevel);
        Obj.Add('lineNo', LineNo + 1);
        Obj.Add('valid', True);
        Rules.Add(Obj);
      end;
    end;

    Counts := TJSONObject.Create;
    Counts.Add('repos', Repos.Count);
    Counts.Add('passwdUsers', Users.Count);
    Counts.Add('groups', Groups.Count);
    Counts.Add('rules', Rules.Count);
    Counts.Add('warnings', Warnings.Count);

    Result := TJSONObject.Create;
    Result.Add('repoRoot', RepoRoot);
    Result.Add('authzPath', FConfig.AuthzOutputPath);
    Result.Add('passwdPath', FConfig.PasswdOutputPath);
    Result.Add('repos', Repos);
    Repos := nil;
    Result.Add('passwdUsers', Users);
    Users := nil;
    Result.Add('groups', Groups);
    Groups := nil;
    Result.Add('rules', Rules);
    Rules := nil;
    Result.Add('warnings', Warnings);
    Warnings := nil;
    Result.Add('counts', Counts);
  finally
    Seen.Free;
    Parts.Free;
    Lines.Free;
    Warnings.Free;
    Rules.Free;
    Groups.Free;
    Users.Free;
    Repos.Free;
  end;
end;

function TDataStore.BuildSvnTakeoverPreview: TJSONObject;
begin
  { 预览接口不返回完整 passwd 哈希，避免页面和浏览器缓存中出现敏感内容。}
  Result := BuildSvnTakeoverData(False);
end;

function TDataStore.ImportExistingSvn(const AActor: string; const AImportRepos, AImportUsers, AImportAuthz, AOverwriteUserPasswords, AClearRules: Boolean): TJSONObject;
var
  Data, Item, RepoObj, UserObj, GroupObj: TJSONObject;
  Repos, Users, Groups, Rules, Members, AllRepos: TJSONArray;
  I, J, K, RepoId, GroupId: Integer;
  ImportedRepos, ImportedUsers, UpdatedUsers, ImportedGroups, ImportedMembers, ImportedRules, SkippedRules: Integer;
  UserName, GroupName, MemberCsv, SubjectType, SubjectKey, RepoKey: string;
  TmpObj: TJSONObject;

  function RepoIdByKey(const ARepoKey: string): Integer;
  begin
    Result := QueryInt('select id from svn_repository where lower(repo_key)=lower(' + QuotedStr(ARepoKey) + ') limit 1');
  end;

  function UserIdByName(const AUserName: string): Integer;
  begin
    Result := QueryInt('select id from sys_user where lower(username)=lower(' + QuotedStr(AUserName) + ') limit 1');
  end;

  function GroupIdByName(const AGroupName: string): Integer;
  begin
    Result := QueryInt('select id from sys_group where lower(group_name)=lower(' + QuotedStr(AGroupName) + ') limit 1');
  end;

  procedure UpsertImportedUser(const AUserName, AApachePassword, ASource: string);
  var
    ExistingId: Integer;
    Q: TSQLQuery;
    NowText, EffectiveApachePassword: string;
  begin
    if not IsSafeKey(AUserName, 2, 64) then
      Exit;

    ExistingId := UserIdByName(AUserName);
    EffectiveApachePassword := AApachePassword;
    if EffectiveApachePassword = '' then
      { 接管数据缺少 passwd 哈希时使用 Apache 不可登录标记，不能伪造一个
        无人知晓且算法薄弱的 SHA-1 密码。管理员后续重置即可生成 bcrypt。 }
      EffectiveApachePassword := '!';

    if ExistingId > 0 then
    begin
      if AOverwriteUserPasswords and (AApachePassword <> '') then
      begin
        Q := TSQLQuery.Create(nil);
        try
          Q.DataBase := FConn;
          Q.Transaction := FTrans;
          Q.SQL.Text := 'update sys_user set apache_password=:apache_password,updated_at=:updated_at where id=:id';
          Q.Params.ParamByName('apache_password').AsString := AApachePassword;
          Q.Params.ParamByName('updated_at').AsString := AppNowText;
          Q.Params.ParamByName('id').AsInteger := ExistingId;
          Q.ExecSQL;
          FTrans.Commit;
          FTrans.StartTransaction;
        finally
          Q.Free;
        end;
        Inc(UpdatedUsers);
      end;
      Exit;
    end;

    NowText := AppNowText;
    Q := TSQLQuery.Create(nil);
    try
      Q.DataBase := FConn;
      Q.Transaction := FTrans;
      Q.SQL.Text := 'insert into sys_user(username,display_name,email,status,role,password_hash,apache_password,created_at,updated_at,last_login_at) ' +
        'values(:username,:display_name,:email,:status,:role,:password_hash,:apache_password,:created_at,:updated_at,:last_login_at)';
      Q.Params.ParamByName('username').AsString := AUserName;
      Q.Params.ParamByName('display_name').AsString := AUserName;
      Q.Params.ParamByName('email').AsString := '';
      Q.Params.ParamByName('status').AsString := 'enabled';
      Q.Params.ParamByName('role').AsString := 'user';
      { 接管现有 SVN 用户时没有平台登录明文密码，因此生成随机不可知的平台密码。
        SVN 访问仍使用导入的 Apache passwd 哈希；平台登录需要管理员后续重置密码。}
      Q.Params.ParamByName('password_hash').AsString := BuildPlatformPasswordHash(NewSalt + NewSalt);
      Q.Params.ParamByName('apache_password').AsString := EffectiveApachePassword;
      Q.Params.ParamByName('created_at').AsString := NowText;
      Q.Params.ParamByName('updated_at').AsString := NowText;
      Q.Params.ParamByName('last_login_at').AsString := '';
      Q.ExecSQL;
      FTrans.Commit;
      FTrans.StartTransaction;
    finally
      Q.Free;
    end;
    Inc(ImportedUsers);
  end;

  procedure EnsureGroupExists(const AGroupName: string);
  begin
    if not IsSafeKey(AGroupName, 2, 64) then
      Exit;
    if GroupIdByName(AGroupName) > 0 then
      Exit;
    TmpObj := AddGroup(AActor, AGroupName, AGroupName, '从现有 authz 导入');
    try
      Inc(ImportedGroups);
    finally
      TmpObj.Free;
    end;
  end;

  procedure ApplyRuleToRepo(const ARule: TJSONObject; const ARepoId: Integer);
  begin
    SubjectType := JsonGetStr(ARule, 'subjectType', 'user');
    SubjectKey := JsonGetStr(ARule, 'subjectKey', '');
    if SubjectType = 'user' then
      UpsertImportedUser(SubjectKey, '', 'authz')
    else if SubjectType = 'group' then
      EnsureGroupExists(SubjectKey);

    try
      TmpObj := AddRule(AActor,
        ARepoId,
        JsonGetStr(ARule, 'path', '/'),
        SubjectType,
        SubjectKey,
        JsonGetStr(ARule, 'accessLevel', 'none'));
      try
        Inc(ImportedRules);
      finally
        TmpObj.Free;
      end;
    except
      on E: Exception do
        Inc(SkippedRules);
    end;
  end;

begin
  ImportedRepos := 0;
  ImportedUsers := 0;
  UpdatedUsers := 0;
  ImportedGroups := 0;
  ImportedMembers := 0;
  ImportedRules := 0;
  SkippedRules := 0;

  Data := BuildSvnTakeoverData(True);
  try
    if AImportRepos then
    begin
      Repos := TJSONArray(Data.Find('repos'));
      if Assigned(Repos) then
      begin
        for I := 0 to Repos.Count - 1 do
        begin
          RepoObj := Repos.Objects[I];
          if not JsonGetBool(RepoObj, 'valid', False) then
            Continue;
          if RepoIdByKey(JsonGetStr(RepoObj, 'repoKey', '')) > 0 then
            Continue;
          TmpObj := AddRepo(AActor,
            JsonGetStr(RepoObj, 'repoKey', ''),
            JsonGetStr(RepoObj, 'displayName', ''),
            JsonGetStr(RepoObj, 'repoPath', ''),
            '从现有 SVN 仓库目录导入');
          try
            Inc(ImportedRepos);
          finally
            TmpObj.Free;
          end;
        end;
      end;
    end;

    if AImportUsers then
    begin
      Users := TJSONArray(Data.Find('passwdUsers'));
      if Assigned(Users) then
      begin
        for I := 0 to Users.Count - 1 do
        begin
          UserObj := Users.Objects[I];
          if not JsonGetBool(UserObj, 'valid', False) then
            Continue;
          UpsertImportedUser(
            JsonGetStr(UserObj, 'username', ''),
            JsonGetStr(UserObj, 'apachePassword', ''),
            'passwd');
        end;
      end;
    end;

    if AImportAuthz then
    begin
      if AClearRules then
        ExecSQL('delete from svn_path_rule');

      Groups := TJSONArray(Data.Find('groups'));
      if Assigned(Groups) then
      begin
        for I := 0 to Groups.Count - 1 do
        begin
          GroupObj := Groups.Objects[I];
          GroupName := JsonGetStr(GroupObj, 'groupName', '');
          if not JsonGetBool(GroupObj, 'valid', False) then
            Continue;
          EnsureGroupExists(GroupName);
          GroupId := GroupIdByName(GroupName);
          if GroupId <= 0 then
            Continue;

          Members := TJSONArray(GroupObj.Find('members'));
          MemberCsv := '';
          if Assigned(Members) then
          begin
            for J := 0 to Members.Count - 1 do
            begin
              UserName := Members.Strings[J];
              UpsertImportedUser(UserName, '', 'authz_group_member');
              if MemberCsv <> '' then
                MemberCsv := MemberCsv + ',';
              MemberCsv := MemberCsv + UserName;
              Inc(ImportedMembers);
            end;
          end;
          TmpObj := SetGroupMembers(AActor, GroupId, MemberCsv);
          try
          finally
            TmpObj.Free;
          end;
        end;
      end;

      Rules := TJSONArray(Data.Find('rules'));
      if Assigned(Rules) then
      begin
        for I := 0 to Rules.Count - 1 do
        begin
          Item := Rules.Objects[I];
          if not JsonGetBool(Item, 'valid', False) then
            Continue;

          if JsonGetBool(Item, 'appliesAllRepos', False) then
          begin
            AllRepos := ListRepos;
            try
              for K := 0 to AllRepos.Count - 1 do
                ApplyRuleToRepo(Item, JsonGetInt(AllRepos.Objects[K], 'id', 0));
            finally
              AllRepos.Free;
            end;
          end
          else
          begin
            RepoKey := JsonGetStr(Item, 'repoKey', '');
            RepoId := RepoIdByKey(RepoKey);
            if RepoId <= 0 then
            begin
              Inc(SkippedRules);
              Continue;
            end;
            ApplyRuleToRepo(Item, RepoId);
          end;
        end;
      end;
    end;

    AddAudit(AActor, 'takeover.import_existing_svn', 'svn', FConfig.RepoRoot, 'success',
      '导入现有 SVN：仓库 ' + IntToStr(ImportedRepos) +
      '，用户 ' + IntToStr(ImportedUsers) +
      '，更新用户哈希 ' + IntToStr(UpdatedUsers) +
      '，用户组 ' + IntToStr(ImportedGroups) +
      '，权限规则 ' + IntToStr(ImportedRules));

    Result := TJSONObject.Create;
    Result.Add('importedRepos', ImportedRepos);
    Result.Add('importedUsers', ImportedUsers);
    Result.Add('updatedUsers', UpdatedUsers);
    Result.Add('importedGroups', ImportedGroups);
    Result.Add('importedMembers', ImportedMembers);
    Result.Add('importedRules', ImportedRules);
    Result.Add('skippedRules', SkippedRules);
    Result.Add('preview', BuildSvnTakeoverPreview);
  finally
    Data.Free;
  end;
end;

function TDataStore.AddRule(const AActor: string; const ARepoId: Integer; const APath, ASubjectType, ASubjectKey, AAccessLevel: string): TJSONObject;
var
  RepoObj, BeforeObj, SubjectObj: TJSONObject;
  Q: TSQLQuery;
  NowText, NormalizedPath, NormalizedSubjectKey, BeforeJson: string;
  RuleId: Integer;
  IsUpdate: Boolean;
begin
  RepoObj := FindObjectById('svn_repository', 'id', ARepoId);
  if not Assigned(RepoObj) then
    raise Exception.Create('仓库不存在。');
  RepoObj.Free;
  if (ASubjectType <> 'user') and (ASubjectType <> 'group') and (ASubjectType <> 'all') then
    raise Exception.Create('主体类型只能是 user、group、all。');
  if (AAccessLevel <> 'none') and (AAccessLevel <> 'r') and (AAccessLevel <> 'rw') then
    raise Exception.Create('权限只能是 none、r、rw。');
  if (ASubjectType <> 'all') and (ASubjectKey = '') then
    raise Exception.Create('主体不能为空。');
  if (ASubjectType = 'user') then
  begin
    SubjectObj := FindUserByName(ASubjectKey);
    try
      if not Assigned(SubjectObj) then
        raise Exception.Create('权限主体用户不存在：' + ASubjectKey);
    finally
      SubjectObj.Free;
    end;
  end;
  if (ASubjectType = 'group') and
     (QueryInt('select count(*) from sys_group where lower(group_name)=lower(' + QuotedStr(ASubjectKey) + ')') = 0) then
    raise Exception.Create('权限主体用户组不存在：' + ASubjectKey);

  NowText := AppNowText;
  NormalizedPath := NormalizeSvnPath(APath);
  if ASubjectType = 'all' then
    NormalizedSubjectKey := ''
  else
    NormalizedSubjectKey := ASubjectKey;
  RuleId := 0;
  IsUpdate := False;
  BeforeJson := '';
  BeforeObj := nil;

  Q := TSQLQuery.Create(nil);
  try
    Q.DataBase := FConn;
    Q.Transaction := FTrans;

    { 同一仓库、路径、主体只能保留一个当前规则。
      这样权限矩阵点选时是覆盖更新，不会生成多条互相冲突的 authz 行。}
    Q.SQL.Text := 'select id from svn_path_rule ' +
      'where repo_id=:repo_id and path=:path and subject_type=:subject_type ' +
      'and coalesce(subject_key,'''')=:subject_key order by id limit 1';
    Q.Params.ParamByName('repo_id').AsInteger := ARepoId;
    Q.Params.ParamByName('path').AsString := NormalizedPath;
    Q.Params.ParamByName('subject_type').AsString := ASubjectType;
    Q.Params.ParamByName('subject_key').AsString := NormalizedSubjectKey;
    Q.Open;
    if not Q.EOF then
    begin
      RuleId := Q.FieldByName('id').AsInteger;
      IsUpdate := True;
    end;
    Q.Close;
    if IsUpdate then
    begin
      BeforeObj := FindObjectById('svn_path_rule', 'id', RuleId);
      try
        if Assigned(BeforeObj) then
          BeforeJson := BeforeObj.AsJSON;
      finally
        BeforeObj.Free;
      end;
    end;

    if IsUpdate then
    begin
      Q.SQL.Text := 'update svn_path_rule set access_level=:access_level,enabled=:enabled,updated_at=:updated_at where id=:id';
      Q.Params.ParamByName('access_level').AsString := AAccessLevel;
      Q.Params.ParamByName('enabled').AsInteger := 1;
      Q.Params.ParamByName('updated_at').AsString := NowText;
      Q.Params.ParamByName('id').AsInteger := RuleId;
    end
    else
    begin
      Q.SQL.Text := 'insert into svn_path_rule(repo_id,path,subject_type,subject_key,access_level,enabled,created_at,updated_at) ' +
        'values(:repo_id,:path,:subject_type,:subject_key,:access_level,:enabled,:created_at,:updated_at)';
      Q.Params.ParamByName('repo_id').AsInteger := ARepoId;
      Q.Params.ParamByName('path').AsString := NormalizedPath;
      Q.Params.ParamByName('subject_type').AsString := ASubjectType;
      Q.Params.ParamByName('subject_key').AsString := NormalizedSubjectKey;
      Q.Params.ParamByName('access_level').AsString := AAccessLevel;
      Q.Params.ParamByName('enabled').AsInteger := 1;
      Q.Params.ParamByName('created_at').AsString := NowText;
      Q.Params.ParamByName('updated_at').AsString := NowText;
    end;
    Q.ExecSQL;
    FTrans.Commit;
    FTrans.StartTransaction;
    if not IsUpdate then
      RuleId := LastInsertId;
  finally
    Q.Free;
  end;

  { 兼容旧版本中已经存在的重复规则：保留当前规则，其余同格规则清理掉。}
  ExecSQL('delete from svn_path_rule where repo_id=' + IntToStr(ARepoId) +
    ' and path=' + QuotedStr(NormalizedPath) +
    ' and subject_type=' + QuotedStr(ASubjectType) +
    ' and coalesce(subject_key,'''')=' + QuotedStr(NormalizedSubjectKey) +
    ' and id<>' + IntToStr(RuleId));

  Result := FindObjectById('svn_path_rule', 'id', RuleId);
  if IsUpdate then
    AddAuditDetail(AActor, 'permission.update_rule', 'rule', IntToStr(RuleId), 'success', '更新权限规则', BeforeJson, Result.AsJSON)
  else
    AddAuditDetail(AActor, 'permission.add_rule', 'rule', IntToStr(RuleId), 'success', '新增权限规则', '', Result.AsJSON);
end;

procedure TDataStore.DeleteRule(const AActor: string; const ARuleId: Integer);
var
  BeforeObj: TJSONObject;
  BeforeJson: string;
  Q: TSQLQuery;
begin
  BeforeJson := '';
  BeforeObj := FindObjectById('svn_path_rule', 'id', ARuleId);
  try
    if Assigned(BeforeObj) then
      BeforeJson := BeforeObj.AsJSON;
  finally
    BeforeObj.Free;
  end;

  Q := TSQLQuery.Create(nil);
  try
    Q.DataBase := FConn;
    Q.Transaction := FTrans;
    Q.SQL.Text := 'delete from svn_path_rule where id=:id';
    Q.Params.ParamByName('id').AsInteger := ARuleId;
    Q.ExecSQL;
    if Q.RowsAffected = 0 then
      raise Exception.Create('权限规则不存在。');
    FTrans.Commit;
    FTrans.StartTransaction;
  finally
    Q.Free;
  end;
  AddAuditDetail(AActor, 'permission.delete_rule', 'rule', IntToStr(ARuleId), 'success', '删除权限规则', BeforeJson, '{}');
end;

function PathMatchesRule(const ARulePath, ATargetPath: string): Boolean;
var
  RulePath, TargetPath: string;
begin
  RulePath := NormalizeSvnPath(ARulePath);
  TargetPath := NormalizeSvnPath(ATargetPath);
  if RulePath = '/' then
    Exit(True);
  { SVN authz 路径始终使用 /，不能使用操作系统目录分隔符；
    否则在 Windows 本机编译验证时会误用反斜杠，导致模拟结果不一致。 }
  Result := (TargetPath = RulePath) or (Pos(RulePath + '/', TargetPath) = 1);
end;

function SubjectPriority(const ASubjectType: string): Integer;
begin
  if ASubjectType = 'user' then
    Result := 3
  else if ASubjectType = 'group' then
    Result := 2
  else
    Result := 1;
end;

function TDataStore.SimulatePermission(const AUserName: string; const ARepoId: Integer; const APath: string): TJSONObject;
var
  Groups, Rules, MatchedRules: TJSONArray;
  GroupObj, RuleObj, BestRule, UserObj, RepoObj, MatchObj: TJSONObject;
  UserGroups: TStringList;
  I, J, Score, BestScore: Integer;
  Members: TJSONArray;
  RuleType, RuleKey, FinalAccess, MatchReason: string;
begin
  if AUserName = '' then
    raise Exception.Create('用户名不能为空。');
  UserObj := FindUserByName(AUserName);
  try
    if not Assigned(UserObj) then
      raise Exception.Create('用户不存在：' + AUserName);
  finally
    UserObj.Free;
  end;
  RepoObj := GetRepoById(ARepoId);
  try
    if not Assigned(RepoObj) then
      raise Exception.Create('仓库不存在。');
  finally
    RepoObj.Free;
  end;

  UserGroups := TStringList.Create;
  Groups := ListGroups;
  Rules := ListRules;
  MatchedRules := TJSONArray.Create;
  BestRule := nil;
  try
    for I := 0 to Groups.Count - 1 do
    begin
      GroupObj := Groups.Objects[I];
      Members := TJSONArray(GroupObj.Find('members'));
      if Assigned(Members) then
      begin
        for J := 0 to Members.Count - 1 do
        begin
          if SameText(Members.Strings[J], AUserName) then
            UserGroups.Add(JsonGetStr(GroupObj, 'groupName', ''));
        end;
      end;
    end;

    BestScore := -1;
    FinalAccess := 'none';
    for I := 0 to Rules.Count - 1 do
    begin
      RuleObj := Rules.Objects[I];
      if JsonGetInt(RuleObj, 'repoId', 0) <> ARepoId then
        Continue;
      if not JsonGetBool(RuleObj, 'enabled', True) then
        Continue;
      if not PathMatchesRule(JsonGetStr(RuleObj, 'path', '/'), APath) then
        Continue;

      RuleType := JsonGetStr(RuleObj, 'subjectType', '');
      RuleKey := JsonGetStr(RuleObj, 'subjectKey', '');
      if (RuleType = 'user') and (not SameText(RuleKey, AUserName)) then
        Continue;
      if (RuleType = 'group') and (UserGroups.IndexOf(RuleKey) < 0) then
        Continue;
      if (RuleType <> 'user') and (RuleType <> 'group') and (RuleType <> 'all') then
        Continue;

      Score := Length(NormalizeSvnPath(JsonGetStr(RuleObj, 'path', '/'))) * 10 + SubjectPriority(RuleType);
      if RuleType = 'user' then
        MatchReason := '用户规则直接命中。'
      else if RuleType = 'group' then
        MatchReason := '用户属于用户组 ' + RuleKey + '，用户组规则命中。'
      else
        MatchReason := '所有人规则命中。';

      MatchObj := TJSONObject.Create;
      MatchObj.Add('ruleId', JsonGetInt(RuleObj, 'id', 0));
      MatchObj.Add('repoId', JsonGetInt(RuleObj, 'repoId', 0));
      MatchObj.Add('path', NormalizeSvnPath(JsonGetStr(RuleObj, 'path', '/')));
      MatchObj.Add('subjectType', RuleType);
      MatchObj.Add('subjectKey', RuleKey);
      MatchObj.Add('accessLevel', JsonGetStr(RuleObj, 'accessLevel', 'none'));
      MatchObj.Add('score', Score);
      MatchObj.Add('reason', MatchReason);
      MatchObj.Add('rule', TJSONObject(RuleObj.Clone));
      MatchedRules.Add(MatchObj);

      if Score >= BestScore then
      begin
        BestScore := Score;
        BestRule := RuleObj;
        FinalAccess := JsonGetStr(RuleObj, 'accessLevel', 'none');
      end;
    end;

    Result := TJSONObject.Create;
    Result.Add('username', AUserName);
    Result.Add('repoId', ARepoId);
    Result.Add('path', NormalizeSvnPath(APath));
    Result.Add('groups', UserGroups.CommaText);
    Result.Add('accessLevel', FinalAccess);
    if Assigned(BestRule) then
    begin
      Result.Add('matchedRuleId', JsonGetInt(BestRule, 'id', 0));
      Result.Add('matchedRule', TJSONObject(BestRule.Clone))
    end
    else
    begin
      Result.Add('matchedRuleId', 0);
      Result.Add('matchedRule', TJSONObject.Create);
    end;
    Result.Add('matchedRules', MatchedRules);
    MatchedRules := nil;
    if Assigned(BestRule) then
      Result.Add('explain', '最终权限来自得分最高的匹配规则 #' + IntToStr(JsonGetInt(BestRule, 'id', 0)) + '。')
    else
      Result.Add('explain', '没有命中任何启用规则，最终权限为 none。');
  finally
    MatchedRules.Free;
    Rules.Free;
    Groups.Free;
    UserGroups.Free;
  end;
end;

function TDataStore.BuildPermissionMatrix: TJSONObject;
var
  Users, Groups, Repos, Rules: TJSONArray;
  Rows, Columns, Cells: TJSONArray;
  ColumnKeys: TStringList;
  I, J, RuleId: Integer;
  RowObj, ColObj, RuleObj, CellObj: TJSONObject;
  AccessLevel: string;

  function RepoKeyById(const ARepoId: Integer): string;
  var
    RI: Integer;
    RepoObj: TJSONObject;
  begin
    Result := '';
    for RI := 0 to Repos.Count - 1 do
    begin
      RepoObj := Repos.Objects[RI];
      if JsonGetInt(RepoObj, 'id', 0) = ARepoId then
      begin
        Result := JsonGetStr(RepoObj, 'repoKey', '');
        Exit;
      end;
    end;
  end;

  procedure AddRow(const AType, AKey, ATitle: string);
  var
    Obj: TJSONObject;
  begin
    Obj := TJSONObject.Create;
    Obj.Add('type', AType);
    Obj.Add('key', AKey);
    Obj.Add('title', ATitle);
    Rows.Add(Obj);
  end;

  procedure AddColumn(const ARepoId: Integer; const APath: string);
  var
    Obj: TJSONObject;
    RepoKey, PathText, ColumnKey: string;
  begin
    RepoKey := RepoKeyById(ARepoId);
    if RepoKey = '' then
      Exit;

    PathText := NormalizeSvnPath(APath);
    ColumnKey := IntToStr(ARepoId) + ':' + PathText;
    if ColumnKeys.IndexOf(ColumnKey) >= 0 then
      Exit;
    ColumnKeys.Add(ColumnKey);

    Obj := TJSONObject.Create;
    Obj.Add('repoId', ARepoId);
    Obj.Add('repoKey', RepoKey);
    Obj.Add('path', PathText);
    Obj.Add('title', RepoKey + ':' + PathText);
    Columns.Add(Obj);
  end;

  procedure FindCellRule(const ARowType, ARowKey: string; const ARepoId: Integer;
    const APath: string; out ARuleId: Integer; out AAccessLevel: string);
  var
    RuleIndex: Integer;
  begin
    ARuleId := 0;
    AAccessLevel := '';
    for RuleIndex := 0 to Rules.Count - 1 do
    begin
      RuleObj := Rules.Objects[RuleIndex];
      if not JsonGetBool(RuleObj, 'enabled', True) then
        Continue;
      if JsonGetInt(RuleObj, 'repoId', 0) <> ARepoId then
        Continue;
      if NormalizeSvnPath(JsonGetStr(RuleObj, 'path', '/')) <> APath then
        Continue;
      if JsonGetStr(RuleObj, 'subjectType', '') <> ARowType then
        Continue;
      if (ARowType <> 'all') and (JsonGetStr(RuleObj, 'subjectKey', '') <> ARowKey) then
        Continue;

      { ListRules 按 ID 升序返回；继续向后扫可让最新规则覆盖旧重复规则。}
      ARuleId := JsonGetInt(RuleObj, 'id', 0);
      AAccessLevel := JsonGetStr(RuleObj, 'accessLevel', '');
    end;
  end;

begin
  Users := ListUsers;
  Groups := ListGroups;
  Repos := ListRepos;
  Rules := ListRules;
  Rows := TJSONArray.Create;
  Columns := TJSONArray.Create;
  Cells := TJSONArray.Create;
  ColumnKeys := TStringList.Create;
  Result := nil;
  try
    for I := 0 to Groups.Count - 1 do
      AddRow('group', JsonGetStr(Groups.Objects[I], 'groupName', ''),
        '@' + JsonGetStr(Groups.Objects[I], 'groupName', ''));
    for I := 0 to Users.Count - 1 do
      AddRow('user', JsonGetStr(Users.Objects[I], 'username', ''),
        JsonGetStr(Users.Objects[I], 'username', ''));
    AddRow('all', '*', '*');

    for I := 0 to Repos.Count - 1 do
      AddColumn(JsonGetInt(Repos.Objects[I], 'id', 0), '/');
    for I := 0 to Rules.Count - 1 do
      AddColumn(JsonGetInt(Rules.Objects[I], 'repoId', 0),
        JsonGetStr(Rules.Objects[I], 'path', '/'));

    for I := 0 to Rows.Count - 1 do
    begin
      RowObj := Rows.Objects[I];
      for J := 0 to Columns.Count - 1 do
      begin
        ColObj := Columns.Objects[J];
        FindCellRule(JsonGetStr(RowObj, 'type', ''),
          JsonGetStr(RowObj, 'key', ''),
          JsonGetInt(ColObj, 'repoId', 0),
          JsonGetStr(ColObj, 'path', '/'),
          RuleId,
          AccessLevel);

        CellObj := TJSONObject.Create;
        CellObj.Add('rowType', JsonGetStr(RowObj, 'type', ''));
        CellObj.Add('rowKey', JsonGetStr(RowObj, 'key', ''));
        CellObj.Add('repoId', JsonGetInt(ColObj, 'repoId', 0));
        CellObj.Add('path', JsonGetStr(ColObj, 'path', '/'));
        CellObj.Add('ruleId', RuleId);
        CellObj.Add('accessLevel', AccessLevel);
        Cells.Add(CellObj);
      end;
    end;

    Result := TJSONObject.Create;
    Result.Add('rows', Rows);
    Result.Add('columns', Columns);
    Result.Add('cells', Cells);
    Rows := nil;
    Columns := nil;
    Cells := nil;
  finally
    ColumnKeys.Free;
    Cells.Free;
    Columns.Free;
    Rows.Free;
    Rules.Free;
    Repos.Free;
    Groups.Free;
    Users.Free;
  end;
end;

function TDataStore.BuildRootJson: TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('users', ListUsersForConfig);
  Result.Add('groups', ListGroups);
  Result.Add('repos', ListRepos);
  Result.Add('rules', ListRules);
  Result.Add('audit', ListAudit);
end;

function TDataStore.BuildRuleSnapshotContent: TJSONObject;
var
  Users: TJSONArray;
  Q: TSQLQuery;
  Obj: TJSONObject;
begin
  { 结构化规则快照要能真正回滚平台配置，所以用户表需要保存完整字段。
    这里不会返回给普通 /api/users，只有快照管理接口可查看。 }
  Users := TJSONArray.Create;
  try
    Q := OpenQuery('select * from sys_user order by id');
    try
      while not Q.EOF do
      begin
        Obj := TJSONObject.Create;
        Obj.Add('id', Q.FieldByName('id').AsInteger);
        Obj.Add('username', Q.FieldByName('username').AsString);
        Obj.Add('displayName', Q.FieldByName('display_name').AsString);
        Obj.Add('email', Q.FieldByName('email').AsString);
        Obj.Add('status', Q.FieldByName('status').AsString);
        Obj.Add('role', Q.FieldByName('role').AsString);
        Obj.Add('passwordHash', Q.FieldByName('password_hash').AsString);
        Obj.Add('apachePassword', Q.FieldByName('apache_password').AsString);
        Obj.Add('createdAt', Q.FieldByName('created_at').AsString);
        Obj.Add('updatedAt', Q.FieldByName('updated_at').AsString);
        Obj.Add('lastLoginAt', Q.FieldByName('last_login_at').AsString);
        Users.Add(Obj);
        Q.Next;
      end;
    finally
      Q.Free;
    end;

    Result := TJSONObject.Create;
    Result.Add('schemaVersion', 1);
    Result.Add('createdAt', AppNowText);
    Result.Add('users', Users);
    Users := nil;
    Result.Add('groups', ListGroups);
    Result.Add('repos', ListRepos);
    Result.Add('rules', ListRules);
  finally
    Users.Free;
  end;
end;

function TDataStore.BuildAuthz: string;
var
  Root, Quality: TJSONObject;
begin
  Quality := BuildRuleQualityReport;
  try
    if JsonGetInt(Quality, 'errorCount', 0) > 0 then
      raise Exception.Create('权限规则存在错误，已阻止生成 authz。请先处理权限质量检查中的 error 项。');
  finally
    Quality.Free;
  end;

  Root := BuildRootJson;
  try
    Result := BuildAuthzText(Root);
  finally
    Root.Free;
  end;
end;

function TDataStore.BuildPasswd: string;
var
  Root: TJSONObject;
begin
  Root := BuildRootJson;
  try
    Result := BuildPasswdText(Root);
  finally
    Root.Free;
  end;
end;

function TDataStore.BuildGeneratedPreview: TJSONObject;
var
  AuthzText, PasswdText, OldAuthz, OldPasswd, SnapshotAt: string;
  HasSnapshot: Boolean;
  Quality: TJSONObject;

  procedure ReadLastSuccessfulSnapshot;
  var
    Q: TSQLQuery;
  begin
    HasSnapshot := False;
    OldAuthz := '';
    OldPasswd := '';
    SnapshotAt := '';
    Q := OpenQuery('select created_at,authz,passwd from svn_authz_snapshot where result=''success'' order by id desc limit 1');
    try
      if not Q.EOF then
      begin
        HasSnapshot := True;
        SnapshotAt := Q.FieldByName('created_at').AsString;
        OldAuthz := Q.FieldByName('authz').AsString;
        OldPasswd := Q.FieldByName('passwd').AsString;
      end;
    finally
      Q.Free;
    end;
  end;

  function BuildDiffObject(const AOldText, ANewText: string): TJSONObject;
  var
    OldLines, NewLines, DiffLines: TStringList;
    I, MaxCount, AddCount, DeleteCount, ChangeCount: Integer;
    OldLine, NewLine: string;
  begin
    OldLines := TStringList.Create;
    NewLines := TStringList.Create;
    DiffLines := TStringList.Create;
    try
      OldLines.Text := AOldText;
      NewLines.Text := ANewText;
      if OldLines.Count > NewLines.Count then
        MaxCount := OldLines.Count
      else
        MaxCount := NewLines.Count;

      AddCount := 0;
      DeleteCount := 0;
      ChangeCount := 0;
      for I := 0 to MaxCount - 1 do
      begin
        if I < OldLines.Count then
          OldLine := OldLines[I]
        else
          OldLine := '';
        if I < NewLines.Count then
          NewLine := NewLines[I]
        else
          NewLine := '';

        if (I < OldLines.Count) and (I < NewLines.Count) and (OldLine = NewLine) then
        begin
          DiffLines.Add('  ' + OldLine);
          Continue;
        end;

        if (I >= OldLines.Count) and (I < NewLines.Count) then
        begin
          Inc(AddCount);
          DiffLines.Add('+ ' + NewLine);
        end
        else if (I < OldLines.Count) and (I >= NewLines.Count) then
        begin
          Inc(DeleteCount);
          DiffLines.Add('- ' + OldLine);
        end
        else
        begin
          Inc(ChangeCount);
          DiffLines.Add('- ' + OldLine);
          DiffLines.Add('+ ' + NewLine);
        end;
      end;

      Result := TJSONObject.Create;
      Result.Add('text', DiffLines.Text);
      Result.Add('adds', AddCount);
      Result.Add('deletes', DeleteCount);
      Result.Add('changes', ChangeCount);
      Result.Add('changed', (AddCount + DeleteCount + ChangeCount) > 0);
    finally
      DiffLines.Free;
      NewLines.Free;
      OldLines.Free;
    end;
  end;

begin
  Quality := BuildRuleQualityReport;
  try
    ReadLastSuccessfulSnapshot;

    Result := TJSONObject.Create;
    Result.Add('quality', Quality);
    Result.Add('canGenerate', JsonGetInt(Quality, 'errorCount', 0) = 0);
    Quality := nil;
    if not JsonGetBool(Result, 'canGenerate', False) then
    begin
      Result.Add('authz', '');
      Result.Add('passwd', '');
      Result.Add('authzPath', FConfig.AuthzOutputPath);
      Result.Add('passwdPath', FConfig.PasswdOutputPath);
      Result.Add('hasSnapshot', HasSnapshot);
      Result.Add('lastSnapshotAt', SnapshotAt);
      Result.Add('authzDiff', BuildDiffObject('', ''));
      Result.Add('passwdDiff', BuildSafePasswdDiff('', ''));
      Result.Add('passwdRedacted', True);
      Result.Add('message', '权限规则存在错误，已阻止生成预览。');
      Exit;
    end;

    AuthzText := BuildAuthz;
    PasswdText := BuildPasswd;
    Result.Add('authz', AuthzText);
    Result.Add('passwd', RedactPasswdText(PasswdText));
    Result.Add('authzPath', FConfig.AuthzOutputPath);
    Result.Add('passwdPath', FConfig.PasswdOutputPath);
    Result.Add('hasSnapshot', HasSnapshot);
    Result.Add('lastSnapshotAt', SnapshotAt);
    Result.Add('authzDiff', BuildDiffObject(OldAuthz, AuthzText));
    Result.Add('passwdDiff', BuildSafePasswdDiff(OldPasswd, PasswdText));
    Result.Add('passwdRedacted', True);
  finally
    Quality.Free;
  end;
end;

function TDataStore.ListSnapshots: TJSONArray;
var
  Q: TSQLQuery;
  Obj: TJSONObject;
begin
  Result := TJSONArray.Create;
  Q := OpenQuery('select id,created_at,created_by,result,message from svn_authz_snapshot order by id desc');
  try
    while not Q.EOF do
    begin
      Obj := TJSONObject.Create;
      Obj.Add('id', Q.FieldByName('id').AsInteger);
      Obj.Add('createdAt', Q.FieldByName('created_at').AsString);
      Obj.Add('createdBy', Q.FieldByName('created_by').AsString);
      Obj.Add('result', Q.FieldByName('result').AsString);
      Obj.Add('message', Q.FieldByName('message').AsString);
      Result.Add(Obj);
      Q.Next;
    end;
  finally
    Q.Free;
  end;
end;

function TDataStore.GetSnapshot(const ASnapshotId: Integer): TJSONObject;
var
  Q: TSQLQuery;
begin
  Result := nil;
  Q := OpenQuery('select * from svn_authz_snapshot where id=' + IntToStr(ASnapshotId));
  try
    if Q.EOF then
      Exit;
    Result := TJSONObject.Create;
    Result.Add('id', Q.FieldByName('id').AsInteger);
    Result.Add('createdAt', Q.FieldByName('created_at').AsString);
    Result.Add('createdBy', Q.FieldByName('created_by').AsString);
    Result.Add('authz', Q.FieldByName('authz').AsString);
    Result.Add('passwd', Q.FieldByName('passwd').AsString);
    Result.Add('result', Q.FieldByName('result').AsString);
    Result.Add('message', Q.FieldByName('message').AsString);
  finally
    Q.Free;
  end;
end;

function TDataStore.GetSnapshotView(const ASnapshotId: Integer): TJSONObject;
begin
  Result := GetSnapshot(ASnapshotId);
  if not Assigned(Result) then
    Exit;
  { 快照内部仍保存完整 passwd 以支持真正回滚，API 视图只返回脱敏文本。 }
  JsonSetStr(Result, 'passwd',
    RedactPasswdText(JsonGetStr(Result, 'passwd', '')));
  Result.Add('passwdRedacted', True);
end;

function TDataStore.BuildSnapshotRollbackPreview(const ASnapshotId: Integer): TJSONObject;
var
  Snapshot, SafeSnapshot: TJSONObject;
  CurrentAuthz, CurrentPasswd, TargetAuthz, TargetPasswd: string;

  function BuildDiffObject(const AOldText, ANewText: string): TJSONObject;
  var
    OldLines, NewLines, DiffLines: TStringList;
    I, MaxCount, AddCount, DeleteCount, ChangeCount: Integer;
    OldLine, NewLine: string;
  begin
    OldLines := TStringList.Create;
    NewLines := TStringList.Create;
    DiffLines := TStringList.Create;
    try
      OldLines.Text := AOldText;
      NewLines.Text := ANewText;
      if OldLines.Count > NewLines.Count then
        MaxCount := OldLines.Count
      else
        MaxCount := NewLines.Count;

      AddCount := 0;
      DeleteCount := 0;
      ChangeCount := 0;
      for I := 0 to MaxCount - 1 do
      begin
        if I < OldLines.Count then
          OldLine := OldLines[I]
        else
          OldLine := '';
        if I < NewLines.Count then
          NewLine := NewLines[I]
        else
          NewLine := '';

        if (I < OldLines.Count) and (I < NewLines.Count) and (OldLine = NewLine) then
        begin
          DiffLines.Add('  ' + OldLine);
          Continue;
        end;

        if (I >= OldLines.Count) and (I < NewLines.Count) then
        begin
          Inc(AddCount);
          DiffLines.Add('+ ' + NewLine);
        end
        else if (I < OldLines.Count) and (I >= NewLines.Count) then
        begin
          Inc(DeleteCount);
          DiffLines.Add('- ' + OldLine);
        end
        else
        begin
          Inc(ChangeCount);
          DiffLines.Add('- ' + OldLine);
          DiffLines.Add('+ ' + NewLine);
        end;
      end;

      Result := TJSONObject.Create;
      Result.Add('text', DiffLines.Text);
      Result.Add('adds', AddCount);
      Result.Add('deletes', DeleteCount);
      Result.Add('changes', ChangeCount);
      Result.Add('changed', (AddCount + DeleteCount + ChangeCount) > 0);
    finally
      DiffLines.Free;
      NewLines.Free;
      OldLines.Free;
    end;
  end;

begin
  Snapshot := GetSnapshot(ASnapshotId);
  if not Assigned(Snapshot) then
    raise Exception.Create('快照不存在。');
  try
    CurrentAuthz := BuildAuthz;
    CurrentPasswd := BuildPasswd;
    TargetAuthz := JsonGetStr(Snapshot, 'authz', '');
    TargetPasswd := JsonGetStr(Snapshot, 'passwd', '');

    Result := TJSONObject.Create;
    SafeSnapshot := TJSONObject(Snapshot.Clone);
    JsonSetStr(SafeSnapshot, 'passwd', RedactPasswdText(TargetPasswd));
    SafeSnapshot.Add('passwdRedacted', True);
    Result.Add('snapshot', SafeSnapshot);
    Result.Add('authzDiff', BuildDiffObject(CurrentAuthz, TargetAuthz));
    Result.Add('passwdDiff', BuildSafePasswdDiff(CurrentPasswd, TargetPasswd));
    Result.Add('authzPath', FConfig.AuthzOutputPath);
    Result.Add('passwdPath', FConfig.PasswdOutputPath);
  finally
    Snapshot.Free;
  end;
end;

procedure TDataStore.RecordApplySnapshot(const AActor, AAuthz, APasswd, AResult, AMessage: string);
var
  Q: TSQLQuery;
begin
  Q := TSQLQuery.Create(nil);
  try
    Q.DataBase := FConn;
    Q.Transaction := FTrans;
    Q.SQL.Text := 'insert into svn_authz_snapshot(created_at,created_by,authz,passwd,result,message) ' +
      'values(:created_at,:created_by,:authz,:passwd,:result,:message)';
    Q.Params.ParamByName('created_at').AsString := AppNowText;
    Q.Params.ParamByName('created_by').AsString := AActor;
    Q.Params.ParamByName('authz').AsString := AAuthz;
    Q.Params.ParamByName('passwd').AsString := APasswd;
    Q.Params.ParamByName('result').AsString := AResult;
    Q.Params.ParamByName('message').AsString := AMessage;
    Q.ExecSQL;
    FTrans.Commit;
    FTrans.StartTransaction;
  finally
    Q.Free;
  end;
  AddAudit(AActor, 'permission.apply_generated_files', 'authz', 'current', AResult, AMessage);
end;

function TDataStore.ListRuleSnapshots: TJSONArray;
var
  Q: TSQLQuery;
  Obj: TJSONObject;
begin
  Result := TJSONArray.Create;
  Q := OpenQuery('select id,created_at,created_by,message,user_count,group_count,repo_count,rule_count ' +
    'from svn_rule_snapshot order by id desc');
  try
    while not Q.EOF do
    begin
      Obj := TJSONObject.Create;
      Obj.Add('id', Q.FieldByName('id').AsInteger);
      Obj.Add('createdAt', Q.FieldByName('created_at').AsString);
      Obj.Add('createdBy', Q.FieldByName('created_by').AsString);
      Obj.Add('message', Q.FieldByName('message').AsString);
      Obj.Add('userCount', Q.FieldByName('user_count').AsInteger);
      Obj.Add('groupCount', Q.FieldByName('group_count').AsInteger);
      Obj.Add('repoCount', Q.FieldByName('repo_count').AsInteger);
      Obj.Add('ruleCount', Q.FieldByName('rule_count').AsInteger);
      Result.Add(Obj);
      Q.Next;
    end;
  finally
    Q.Free;
  end;
end;

function TDataStore.CreateRuleSnapshot(const AActor, AMessage: string): TJSONObject;
var
  Content: TJSONObject;
  Q: TSQLQuery;
  NewId: Integer;

  function JsonArrayCount(const AName: string): Integer;
  var
    Data: TJSONData;
  begin
    Result := 0;
    Data := Content.Find(AName);
    if Assigned(Data) and (Data.JSONType = jtArray) then
      Result := TJSONArray(Data).Count;
  end;

begin
  Content := BuildRuleSnapshotContent;
  try
    Q := TSQLQuery.Create(nil);
    try
      Q.DataBase := FConn;
      Q.Transaction := FTrans;
      Q.SQL.Text := 'insert into svn_rule_snapshot(created_at,created_by,message,content_json,' +
        'user_count,group_count,repo_count,rule_count) ' +
        'values(:created_at,:created_by,:message,:content_json,:user_count,:group_count,:repo_count,:rule_count)';
      Q.Params.ParamByName('created_at').AsString := AppNowText;
      Q.Params.ParamByName('created_by').AsString := AActor;
      Q.Params.ParamByName('message').AsString := AMessage;
      Q.Params.ParamByName('content_json').AsString := Content.AsJSON;
      Q.Params.ParamByName('user_count').AsInteger := JsonArrayCount('users');
      Q.Params.ParamByName('group_count').AsInteger := JsonArrayCount('groups');
      Q.Params.ParamByName('repo_count').AsInteger := JsonArrayCount('repos');
      Q.Params.ParamByName('rule_count').AsInteger := JsonArrayCount('rules');
      Q.ExecSQL;
      FTrans.Commit;
      FTrans.StartTransaction;
      NewId := LastInsertId;
    finally
      Q.Free;
    end;
  finally
    Content.Free;
  end;

  AddAudit(AActor, 'permission.rule_snapshot_create', 'rule_snapshot',
    IntToStr(NewId), 'success', '创建结构化规则快照');
  Result := GetRuleSnapshotView(NewId);
end;

function TDataStore.GetRuleSnapshot(const ASnapshotId: Integer): TJSONObject;
var
  Q: TSQLQuery;
  ContentData: TJSONData;
  ContentText: string;
begin
  Result := nil;
  Q := OpenQuery('select * from svn_rule_snapshot where id=' + IntToStr(ASnapshotId));
  try
    if Q.EOF then
      Exit;

    ContentText := Q.FieldByName('content_json').AsString;
    Result := TJSONObject.Create;
    Result.Add('id', Q.FieldByName('id').AsInteger);
    Result.Add('createdAt', Q.FieldByName('created_at').AsString);
    Result.Add('createdBy', Q.FieldByName('created_by').AsString);
    Result.Add('message', Q.FieldByName('message').AsString);
    Result.Add('userCount', Q.FieldByName('user_count').AsInteger);
    Result.Add('groupCount', Q.FieldByName('group_count').AsInteger);
    Result.Add('repoCount', Q.FieldByName('repo_count').AsInteger);
    Result.Add('ruleCount', Q.FieldByName('rule_count').AsInteger);
    Result.Add('contentJson', ContentText);
    ContentData := GetJSON(ContentText);
    if ContentData.JSONType = jtObject then
      Result.Add('content', ContentData)
    else
      ContentData.Free;
  finally
    Q.Free;
  end;
end;

function TDataStore.GetRuleSnapshotView(const ASnapshotId: Integer): TJSONObject;
begin
  Result := GetRuleSnapshot(ASnapshotId);
  if not Assigned(Result) then
    Exit;
  { 结构化快照要保留哈希才能回滚，但页面只需要账号、角色、组、仓库和规则。
    递归脱敏同时处理 content 与序列化的 contentJson。 }
  RedactJsonSecrets(Result);
  Result.Add('secretsRedacted', True);
end;

function TDataStore.BuildRuleSnapshotRollbackPreview(const ASnapshotId: Integer): TJSONObject;
var
  Snapshot, CurrentContent, TargetContent, SafeSnapshot, SafeCurrent,
  SafeTarget: TJSONObject;
  RepoData: TJSONData;
  CurrentJson, TargetJson: string;

  function BuildDiffObject(const AOldText, ANewText: string): TJSONObject;
  var
    OldLines, NewLines, DiffLines: TStringList;
    I, MaxCount, AddCount, DeleteCount, ChangeCount: Integer;
    OldLine, NewLine: string;
  begin
    OldLines := TStringList.Create;
    NewLines := TStringList.Create;
    DiffLines := TStringList.Create;
    try
      OldLines.Text := AOldText;
      NewLines.Text := ANewText;
      if OldLines.Count > NewLines.Count then
        MaxCount := OldLines.Count
      else
        MaxCount := NewLines.Count;

      AddCount := 0;
      DeleteCount := 0;
      ChangeCount := 0;
      for I := 0 to MaxCount - 1 do
      begin
        if I < OldLines.Count then
          OldLine := OldLines[I]
        else
          OldLine := '';
        if I < NewLines.Count then
          NewLine := NewLines[I]
        else
          NewLine := '';

        if (I < OldLines.Count) and (I < NewLines.Count) and (OldLine = NewLine) then
        begin
          DiffLines.Add('  ' + OldLine);
          Continue;
        end;

        if (I >= OldLines.Count) and (I < NewLines.Count) then
        begin
          Inc(AddCount);
          DiffLines.Add('+ ' + NewLine);
        end
        else if (I < OldLines.Count) and (I >= NewLines.Count) then
        begin
          Inc(DeleteCount);
          DiffLines.Add('- ' + OldLine);
        end
        else
        begin
          Inc(ChangeCount);
          DiffLines.Add('- ' + OldLine);
          DiffLines.Add('+ ' + NewLine);
        end;
      end;

      Result := TJSONObject.Create;
      Result.Add('text', DiffLines.Text);
      Result.Add('adds', AddCount);
      Result.Add('deletes', DeleteCount);
      Result.Add('changes', ChangeCount);
      Result.Add('changed', (AddCount + DeleteCount + ChangeCount) > 0);
    finally
      DiffLines.Free;
      NewLines.Free;
      OldLines.Free;
    end;
  end;

begin
  Snapshot := GetRuleSnapshot(ASnapshotId);
  if not Assigned(Snapshot) then
    raise Exception.Create('结构化规则快照不存在。');
  CurrentContent := BuildRuleSnapshotContent;
  try
    TargetContent := TJSONObject(Snapshot.Find('content'));
    if not Assigned(TargetContent) then
      raise Exception.Create('结构化规则快照内容损坏。');
    RepoData := TargetContent.Find('repos');
    if Assigned(RepoData) and (RepoData.JSONType = jtArray) then
      ValidateRepositoryArray(TJSONArray(RepoData), '结构化规则快照');
    SafeSnapshot := TJSONObject(Snapshot.Clone);
    SafeCurrent := TJSONObject(CurrentContent.Clone);
    SafeTarget := TJSONObject(TargetContent.Clone);
    RedactJsonSecrets(SafeSnapshot);
    RedactJsonSecrets(SafeCurrent);
    RedactJsonSecrets(SafeTarget);
    CurrentJson := SafeCurrent.AsJSON;
    TargetJson := SafeTarget.AsJSON;

    Result := TJSONObject.Create;
    SafeSnapshot.Add('secretsRedacted', True);
    Result.Add('snapshot', SafeSnapshot);
    Result.Add('current', SafeCurrent);
    Result.Add('target', SafeTarget);
    Result.Add('diff', BuildDiffObject(CurrentJson, TargetJson));
  finally
    CurrentContent.Free;
    Snapshot.Free;
  end;
end;

function TDataStore.RollbackRuleSnapshot(const AActor: string; const ASnapshotId: Integer): TJSONObject;
var
  Snapshot, Content, BeforeContent: TJSONObject;
  Users, Groups, Members, Repos, Rules: TJSONArray;
  Q: TSQLQuery;
  I, J: Integer;
  Obj: TJSONObject;
  BeforeJson, AfterJson: string;

  function FindArray(AObj: TJSONObject; const AName: string): TJSONArray;
  var
    Data: TJSONData;
  begin
    Result := nil;
    if not Assigned(AObj) then
      Exit;
    Data := AObj.Find(AName);
    if Assigned(Data) and (Data.JSONType = jtArray) then
      Result := TJSONArray(Data);
  end;

  procedure ExecRollbackSQL(const ASQL: string);
  begin
    Q.Close;
    Q.SQL.Text := ASQL;
    Q.ExecSQL;
  end;

  function CountArray(AArray: TJSONArray): Integer;
  begin
    if Assigned(AArray) then
      Result := AArray.Count
    else
      Result := 0;
  end;

begin
  Snapshot := GetRuleSnapshot(ASnapshotId);
  if not Assigned(Snapshot) then
    raise Exception.Create('结构化规则快照不存在。');
  BeforeContent := BuildRuleSnapshotContent;
  try
    Content := TJSONObject(Snapshot.Find('content'));
    if not Assigned(Content) then
      raise Exception.Create('结构化规则快照内容损坏。');

    Users := FindArray(Content, 'users');
    Groups := FindArray(Content, 'groups');
    Repos := FindArray(Content, 'repos');
    Rules := FindArray(Content, 'rules');
    { 必须在删除当前配置前完成整份快照的仓库路径校验。校验失败时
      原数据库保持不变，快照中的越界路径也不会进入运行表。 }
    ValidateRepositoryArray(Repos, '结构化规则快照');
    BeforeJson := BeforeContent.AsJSON;
    AfterJson := Content.AsJSON;

    Q := TSQLQuery.Create(nil);
    try
      Q.DataBase := FConn;
      Q.Transaction := FTrans;
      try
        { 只恢复结构化配置表，审计日志和两类快照表继续保留。 }
        ExecRollbackSQL('delete from login_failure');
        ExecRollbackSQL('delete from sys_group_member');
        ExecRollbackSQL('delete from svn_path_rule');
        ExecRollbackSQL('delete from svn_repository');
        ExecRollbackSQL('delete from sys_group');
        ExecRollbackSQL('delete from sys_user');

        if Assigned(Users) then
        begin
          for I := 0 to Users.Count - 1 do
          begin
            Obj := Users.Objects[I];
            ExecRollbackSQL('insert into sys_user(id,username,display_name,email,status,role,password_hash,apache_password,created_at,updated_at,last_login_at) values (' +
              IntToStr(JsonGetInt(Obj, 'id', 0)) + ',' +
              QuotedStr(JsonGetStr(Obj, 'username', '')) + ',' +
              QuotedStr(JsonGetStr(Obj, 'displayName', '')) + ',' +
              QuotedStr(JsonGetStr(Obj, 'email', '')) + ',' +
              QuotedStr(JsonGetStr(Obj, 'status', 'enabled')) + ',' +
              QuotedStr(JsonGetStr(Obj, 'role', 'user')) + ',' +
              QuotedStr(JsonGetStr(Obj, 'passwordHash', '')) + ',' +
              QuotedStr(JsonGetStr(Obj, 'apachePassword', '')) + ',' +
              QuotedStr(JsonGetStr(Obj, 'createdAt', AppNowText)) + ',' +
              QuotedStr(JsonGetStr(Obj, 'updatedAt', AppNowText)) + ',' +
              QuotedStr(JsonGetStr(Obj, 'lastLoginAt', '')) + ')');
          end;
        end;

        if Assigned(Groups) then
        begin
          for I := 0 to Groups.Count - 1 do
          begin
            Obj := Groups.Objects[I];
            ExecRollbackSQL('insert into sys_group(id,group_name,display_name,description,status,created_at,updated_at) values (' +
              IntToStr(JsonGetInt(Obj, 'id', 0)) + ',' +
              QuotedStr(JsonGetStr(Obj, 'groupName', '')) + ',' +
              QuotedStr(JsonGetStr(Obj, 'displayName', '')) + ',' +
              QuotedStr(JsonGetStr(Obj, 'description', '')) + ',' +
              QuotedStr(JsonGetStr(Obj, 'status', 'enabled')) + ',' +
              QuotedStr(JsonGetStr(Obj, 'createdAt', AppNowText)) + ',' +
              QuotedStr(JsonGetStr(Obj, 'updatedAt', AppNowText)) + ')');

            Members := FindArray(Obj, 'members');
            if Assigned(Members) then
            begin
              for J := 0 to Members.Count - 1 do
                ExecRollbackSQL('insert into sys_group_member(group_id,username) values (' +
                  IntToStr(JsonGetInt(Obj, 'id', 0)) + ',' +
                  QuotedStr(Members.Strings[J]) + ')');
            end;
          end;
        end;

        if Assigned(Repos) then
        begin
          for I := 0 to Repos.Count - 1 do
          begin
            Obj := Repos.Objects[I];
            ExecRollbackSQL('insert into svn_repository(id,repo_key,display_name,repo_path,description,status,created_at,updated_at) values (' +
              IntToStr(JsonGetInt(Obj, 'id', 0)) + ',' +
              QuotedStr(JsonGetStr(Obj, 'repoKey', '')) + ',' +
              QuotedStr(JsonGetStr(Obj, 'displayName', '')) + ',' +
              QuotedStr(JsonGetStr(Obj, 'repoPath', '')) + ',' +
              QuotedStr(JsonGetStr(Obj, 'description', '')) + ',' +
              QuotedStr(JsonGetStr(Obj, 'status', 'enabled')) + ',' +
              QuotedStr(JsonGetStr(Obj, 'createdAt', AppNowText)) + ',' +
              QuotedStr(JsonGetStr(Obj, 'updatedAt', AppNowText)) + ')');
          end;
        end;

        if Assigned(Rules) then
        begin
          for I := 0 to Rules.Count - 1 do
          begin
            Obj := Rules.Objects[I];
            ExecRollbackSQL('insert into svn_path_rule(id,repo_id,path,subject_type,subject_key,access_level,enabled,created_at,updated_at) values (' +
              IntToStr(JsonGetInt(Obj, 'id', 0)) + ',' +
              IntToStr(JsonGetInt(Obj, 'repoId', 0)) + ',' +
              QuotedStr(JsonGetStr(Obj, 'path', '/')) + ',' +
              QuotedStr(JsonGetStr(Obj, 'subjectType', 'user')) + ',' +
              QuotedStr(JsonGetStr(Obj, 'subjectKey', '')) + ',' +
              QuotedStr(JsonGetStr(Obj, 'accessLevel', 'none')) + ',' +
              IntToStr(Ord(JsonGetBool(Obj, 'enabled', True))) + ',' +
              QuotedStr(JsonGetStr(Obj, 'createdAt', AppNowText)) + ',' +
              QuotedStr(JsonGetStr(Obj, 'updatedAt', AppNowText)) + ')');
          end;
        end;

        FTrans.Commit;
        FTrans.StartTransaction;
      except
        if FTrans.Active then
          FTrans.Rollback;
        FTrans.StartTransaction;
        raise;
      end;
    finally
      Q.Free;
    end;

    AddAuditDetail(AActor, 'permission.rule_snapshot_rollback', 'rule_snapshot',
      IntToStr(ASnapshotId), 'success', '已回滚结构化规则快照', BeforeJson, AfterJson);

    Result := TJSONObject.Create;
    Result.Add('snapshotId', ASnapshotId);
    Result.Add('userCount', CountArray(Users));
    Result.Add('groupCount', CountArray(Groups));
    Result.Add('repoCount', CountArray(Repos));
    Result.Add('ruleCount', CountArray(Rules));
    Result.Add('generated', BuildGeneratedPreview);
  finally
    BeforeContent.Free;
    Snapshot.Free;
  end;
end;

function TDataStore.ListAudit: TJSONArray;
var
  Q: TSQLQuery;
  Obj: TJSONObject;
begin
  Result := TJSONArray.Create;
  Q := OpenQuery('select * from audit_log order by id');
  try
    while not Q.EOF do
    begin
      Obj := TJSONObject.Create;
      Obj.Add('id', Q.FieldByName('id').AsInteger);
      Obj.Add('createdAt', Q.FieldByName('created_at').AsString);
      Obj.Add('actor', Q.FieldByName('actor').AsString);
      Obj.Add('action', Q.FieldByName('action').AsString);
      Obj.Add('targetType', Q.FieldByName('target_type').AsString);
      Obj.Add('targetId', Q.FieldByName('target_id').AsString);
      Obj.Add('result', Q.FieldByName('result').AsString);
      Obj.Add('message', Q.FieldByName('message').AsString);
      Obj.Add('clientIp', Q.FieldByName('client_ip').AsString);
      Obj.Add('userAgent', Q.FieldByName('user_agent').AsString);
      Obj.Add('beforeJson',
        RedactJsonText(Q.FieldByName('before_json').AsString));
      Obj.Add('afterJson',
        RedactJsonText(Q.FieldByName('after_json').AsString));
      Result.Add(Obj);
      Q.Next;
    end;
  finally
    Q.Free;
  end;
end;

procedure TDataStore.AddAudit(const AActor, AAction, ATargetType, ATargetId, AResult, AMessage: string);
begin
  AddAuditDetail(AActor, AAction, ATargetType, ATargetId, AResult, AMessage, '', '');
end;

procedure TDataStore.AddAuditDetail(const AActor, AAction, ATargetType, ATargetId, AResult, AMessage, ABeforeJson, AAfterJson: string);
var
  Q: TSQLQuery;
begin
  Q := TSQLQuery.Create(nil);
  try
    Q.DataBase := FConn;
    Q.Transaction := FTrans;
    Q.SQL.Text := 'insert into audit_log(created_at,actor,action,target_type,target_id,result,message,client_ip,user_agent,before_json,after_json) ' +
      'values(:created_at,:actor,:action,:target_type,:target_id,:result,:message,:client_ip,:user_agent,:before_json,:after_json)';
    Q.Params.ParamByName('created_at').AsString := AppNowText;
    Q.Params.ParamByName('actor').AsString := AActor;
    Q.Params.ParamByName('action').AsString := AAction;
    Q.Params.ParamByName('target_type').AsString := ATargetType;
    Q.Params.ParamByName('target_id').AsString := ATargetId;
    Q.Params.ParamByName('result').AsString := AResult;
    Q.Params.ParamByName('message').AsString := AMessage;
    Q.Params.ParamByName('client_ip').AsString := FClientIp;
    Q.Params.ParamByName('user_agent').AsString := FUserAgent;
    { 审计记录也不能成为密码哈希的旁路存储。写入前和读取时各脱敏一次，
      兼容旧版本已经落库的敏感 before/after JSON。 }
    Q.Params.ParamByName('before_json').AsString :=
      RedactJsonText(ABeforeJson);
    Q.Params.ParamByName('after_json').AsString :=
      RedactJsonText(AAfterJson);
    Q.ExecSQL;
    FTrans.Commit;
    FTrans.StartTransaction;
  finally
    Q.Free;
  end;
end;

function TDataStore.ExportData: TJSONObject;
var
  Users, Snapshots, RuleSnapshots: TJSONArray;
  Q: TSQLQuery;
  Obj: TJSONObject;
begin
  Users := TJSONArray.Create;
  Q := OpenQuery('select * from sys_user order by id');
  try
    while not Q.EOF do
    begin
      Obj := TJSONObject.Create;
      Obj.Add('id', Q.FieldByName('id').AsInteger);
      Obj.Add('username', Q.FieldByName('username').AsString);
      Obj.Add('displayName', Q.FieldByName('display_name').AsString);
      Obj.Add('email', Q.FieldByName('email').AsString);
      Obj.Add('status', Q.FieldByName('status').AsString);
      Obj.Add('role', Q.FieldByName('role').AsString);
      Obj.Add('passwordHash', Q.FieldByName('password_hash').AsString);
      Obj.Add('apachePassword', Q.FieldByName('apache_password').AsString);
      Obj.Add('createdAt', Q.FieldByName('created_at').AsString);
      Obj.Add('updatedAt', Q.FieldByName('updated_at').AsString);
      Obj.Add('lastLoginAt', Q.FieldByName('last_login_at').AsString);
      Users.Add(Obj);
      Q.Next;
    end;
  finally
    Q.Free;
  end;

  Snapshots := TJSONArray.Create;
  Q := OpenQuery('select * from svn_authz_snapshot order by id');
  try
    while not Q.EOF do
    begin
      Obj := TJSONObject.Create;
      Obj.Add('id', Q.FieldByName('id').AsInteger);
      Obj.Add('createdAt', Q.FieldByName('created_at').AsString);
      Obj.Add('createdBy', Q.FieldByName('created_by').AsString);
      Obj.Add('authz', Q.FieldByName('authz').AsString);
      Obj.Add('passwd', Q.FieldByName('passwd').AsString);
      Obj.Add('result', Q.FieldByName('result').AsString);
      Obj.Add('message', Q.FieldByName('message').AsString);
      Snapshots.Add(Obj);
      Q.Next;
    end;
  finally
    Q.Free;
  end;

  RuleSnapshots := TJSONArray.Create;
  Q := OpenQuery('select * from svn_rule_snapshot order by id');
  try
    while not Q.EOF do
    begin
      Obj := TJSONObject.Create;
      Obj.Add('id', Q.FieldByName('id').AsInteger);
      Obj.Add('createdAt', Q.FieldByName('created_at').AsString);
      Obj.Add('createdBy', Q.FieldByName('created_by').AsString);
      Obj.Add('message', Q.FieldByName('message').AsString);
      Obj.Add('contentJson', Q.FieldByName('content_json').AsString);
      Obj.Add('userCount', Q.FieldByName('user_count').AsInteger);
      Obj.Add('groupCount', Q.FieldByName('group_count').AsInteger);
      Obj.Add('repoCount', Q.FieldByName('repo_count').AsInteger);
      Obj.Add('ruleCount', Q.FieldByName('rule_count').AsInteger);
      RuleSnapshots.Add(Obj);
      Q.Next;
    end;
  finally
    Q.Free;
  end;

  Result := TJSONObject.Create;
  Result.Add('format', 'LiangliangSVN-Migration');
  Result.Add('version', 1);
  Result.Add('exportedAt', AppNowText);
  Result.Add('sourceDriver', FConfig.DatabaseDriver);
  Obj := BuildRootJson;
  JsonReplace(Obj, 'users');
  Obj.Add('users', Users);
  Result.Add('data', Obj);
  Result.Add('snapshots', Snapshots);
  Result.Add('ruleSnapshots', RuleSnapshots);
end;

function TDataStore.ImportData(const AActor: string; AImportData: TJSONObject; const AReplace: Boolean): TJSONObject;
var
  DataRoot: TJSONObject;
  Arr, Members: TJSONArray;
  Obj: TJSONObject;
  I, J, TotalRows: Integer;

  function ImportRoot: TJSONObject;
  var
    Found: TJSONData;
  begin
    Result := AImportData;
    Found := AImportData.Find('data');
    if Assigned(Found) and (Found.JSONType = jtObject) then
      Result := TJSONObject(Found);
  end;

  function SourceArray(const AName: string): TJSONArray;
  var
    Found: TJSONData;
  begin
    Result := nil;
    Found := DataRoot.Find(AName);
    if Assigned(Found) and (Found.JSONType = jtArray) then
      Result := TJSONArray(Found);
    if Assigned(Result) then
      Exit;
    Found := AImportData.Find(AName);
    if Assigned(Found) and (Found.JSONType = jtArray) then
      Result := TJSONArray(Found);
  end;

begin
  if not Assigned(AImportData) then
    raise Exception.Create('导入数据不能为空。');

  TotalRows :=
    QueryInt('select count(*) from sys_user') +
    QueryInt('select count(*) from sys_group') +
    QueryInt('select count(*) from svn_repository') +
    QueryInt('select count(*) from svn_path_rule') +
    QueryInt('select count(*) from svn_authz_snapshot') +
    QueryInt('select count(*) from svn_rule_snapshot') +
    QueryInt('select count(*) from audit_log');
  if (TotalRows > 0) and (not AReplace) then
    raise Exception.Create('当前数据库不是空库。请确认后使用 replace=true 导入。');

  DataRoot := ImportRoot;

  { 迁移导入是全量替换操作，先验证所有仓库路径，再清空任何现有表。 }
  ValidateRepositoryArray(SourceArray('repos'), '迁移数据');

  ExecSQL('delete from login_failure');
  ExecSQL('delete from sys_group_member');
  ExecSQL('delete from svn_path_rule');
  ExecSQL('delete from svn_repository');
  ExecSQL('delete from sys_group');
  ExecSQL('delete from sys_user');
  ExecSQL('delete from svn_authz_snapshot');
  ExecSQL('delete from svn_rule_snapshot');
  ExecSQL('delete from audit_log');

  Arr := SourceArray('users');
  if Assigned(Arr) then
  begin
    for I := 0 to Arr.Count - 1 do
    begin
      Obj := Arr.Objects[I];
      ExecSQL('insert into sys_user(id,username,display_name,email,status,role,password_hash,apache_password,created_at,updated_at,last_login_at) values (' +
        IntToStr(JsonGetInt(Obj, 'id', 0)) + ',' +
        QuotedStr(JsonGetStr(Obj, 'username', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'displayName', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'email', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'status', 'enabled')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'role', 'user')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'passwordHash', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'apachePassword', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'createdAt', AppNowText)) + ',' +
        QuotedStr(JsonGetStr(Obj, 'updatedAt', AppNowText)) + ',' +
        QuotedStr(JsonGetStr(Obj, 'lastLoginAt', '')) + ')');
    end;
  end;

  Arr := SourceArray('groups');
  if Assigned(Arr) then
  begin
    for I := 0 to Arr.Count - 1 do
    begin
      Obj := Arr.Objects[I];
      ExecSQL('insert into sys_group(id,group_name,display_name,description,status,created_at,updated_at) values (' +
        IntToStr(JsonGetInt(Obj, 'id', 0)) + ',' +
        QuotedStr(JsonGetStr(Obj, 'groupName', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'displayName', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'description', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'status', 'enabled')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'createdAt', AppNowText)) + ',' +
        QuotedStr(JsonGetStr(Obj, 'updatedAt', AppNowText)) + ')');

      Members := TJSONArray(Obj.Find('members'));
      if Assigned(Members) then
      begin
        for J := 0 to Members.Count - 1 do
          ExecSQL('insert into sys_group_member(group_id,username) values (' +
            IntToStr(JsonGetInt(Obj, 'id', 0)) + ',' +
            QuotedStr(Members.Strings[J]) + ')');
      end;
    end;
  end;

  Arr := SourceArray('repos');
  if Assigned(Arr) then
  begin
    for I := 0 to Arr.Count - 1 do
    begin
      Obj := Arr.Objects[I];
      ExecSQL('insert into svn_repository(id,repo_key,display_name,repo_path,description,status,created_at,updated_at) values (' +
        IntToStr(JsonGetInt(Obj, 'id', 0)) + ',' +
        QuotedStr(JsonGetStr(Obj, 'repoKey', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'displayName', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'repoPath', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'description', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'status', 'enabled')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'createdAt', AppNowText)) + ',' +
        QuotedStr(JsonGetStr(Obj, 'updatedAt', AppNowText)) + ')');
    end;
  end;

  Arr := SourceArray('rules');
  if Assigned(Arr) then
  begin
    for I := 0 to Arr.Count - 1 do
    begin
      Obj := Arr.Objects[I];
      ExecSQL('insert into svn_path_rule(id,repo_id,path,subject_type,subject_key,access_level,enabled,created_at,updated_at) values (' +
        IntToStr(JsonGetInt(Obj, 'id', 0)) + ',' +
        IntToStr(JsonGetInt(Obj, 'repoId', 0)) + ',' +
        QuotedStr(JsonGetStr(Obj, 'path', '/')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'subjectType', 'user')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'subjectKey', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'accessLevel', 'none')) + ',' +
        IntToStr(Ord(JsonGetBool(Obj, 'enabled', True))) + ',' +
        QuotedStr(JsonGetStr(Obj, 'createdAt', AppNowText)) + ',' +
        QuotedStr(JsonGetStr(Obj, 'updatedAt', AppNowText)) + ')');
    end;
  end;

  Arr := SourceArray('snapshots');
  if Assigned(Arr) then
  begin
    for I := 0 to Arr.Count - 1 do
    begin
      Obj := Arr.Objects[I];
      ExecSQL('insert into svn_authz_snapshot(id,created_at,created_by,authz,passwd,result,message) values (' +
        IntToStr(JsonGetInt(Obj, 'id', 0)) + ',' +
        QuotedStr(JsonGetStr(Obj, 'createdAt', AppNowText)) + ',' +
        QuotedStr(JsonGetStr(Obj, 'createdBy', 'migration')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'authz', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'passwd', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'result', 'success')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'message', '')) + ')');
    end;
  end;

  Arr := SourceArray('ruleSnapshots');
  if Assigned(Arr) then
  begin
    for I := 0 to Arr.Count - 1 do
    begin
      Obj := Arr.Objects[I];
      ExecSQL('insert into svn_rule_snapshot(id,created_at,created_by,message,content_json,user_count,group_count,repo_count,rule_count) values (' +
        IntToStr(JsonGetInt(Obj, 'id', 0)) + ',' +
        QuotedStr(JsonGetStr(Obj, 'createdAt', AppNowText)) + ',' +
        QuotedStr(JsonGetStr(Obj, 'createdBy', 'migration')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'message', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'contentJson', '{}')) + ',' +
        IntToStr(JsonGetInt(Obj, 'userCount', 0)) + ',' +
        IntToStr(JsonGetInt(Obj, 'groupCount', 0)) + ',' +
        IntToStr(JsonGetInt(Obj, 'repoCount', 0)) + ',' +
        IntToStr(JsonGetInt(Obj, 'ruleCount', 0)) + ')');
    end;
  end;

  Arr := SourceArray('audit');
  if Assigned(Arr) then
  begin
    for I := 0 to Arr.Count - 1 do
    begin
      Obj := Arr.Objects[I];
      ExecSQL('insert into audit_log(id,created_at,actor,action,target_type,target_id,result,message,client_ip,user_agent,before_json,after_json) values (' +
        IntToStr(JsonGetInt(Obj, 'id', 0)) + ',' +
        QuotedStr(JsonGetStr(Obj, 'createdAt', AppNowText)) + ',' +
        QuotedStr(JsonGetStr(Obj, 'actor', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'action', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'targetType', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'targetId', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'result', 'success')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'message', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'clientIp', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'userAgent', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'beforeJson', '')) + ',' +
        QuotedStr(JsonGetStr(Obj, 'afterJson', '')) + ')');
    end;
  end;

  ResetAutoSequences;
  AddAudit(AActor, 'migration.import_data', 'database', FConfig.DatabaseDriver, 'success', '已导入 LiangliangSVN 迁移数据');

  Result := TJSONObject.Create;
  Result.Add('users', QueryInt('select count(*) from sys_user'));
  Result.Add('groups', QueryInt('select count(*) from sys_group'));
  Result.Add('repos', QueryInt('select count(*) from svn_repository'));
  Result.Add('rules', QueryInt('select count(*) from svn_path_rule'));
  Result.Add('snapshots', QueryInt('select count(*) from svn_authz_snapshot'));
  Result.Add('ruleSnapshots', QueryInt('select count(*) from svn_rule_snapshot'));
  Result.Add('audit', QueryInt('select count(*) from audit_log'));
end;

end.
