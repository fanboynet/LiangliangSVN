unit u_config;

{$mode objfpc}{$H+}
{$codepage UTF8}

interface

uses
  SysUtils, IniFiles, u_common;

type
  { TAppConfig 保存运行期配置。
    配置项都支持相对路径，脚本以项目根目录启动时会自动解析到正确位置。 }
  TAppConfig = class
  public
    AppRoot: string;
    Host: string;
    Port: Integer;
    DataDir: string;
    WebRoot: string;
    DatabaseDriver: string;
    SQLitePath: string;
    LegacyStoreFile: string;
    AuthzOutputPath: string;
    PasswdOutputPath: string;
    ConfigBackupDir: string;
    RepoBackupDir: string;
    RepoRoot: string;
    SvnAdminBin: string;
    SvnAuthzBin: string;
    SvnLookBin: string;
    SvnBin: string;
    HtpasswdBin: string;
    HtpasswdBcryptCost: Integer;
    SvnPublicBaseUrl: string;
    RepoOwner: string;
    RepoGroup: string;
    RepoChmod: string;
    EnableAuthzValidate: Boolean;
    EnableApacheReload: Boolean;
    ApacheReloadBin: string;
    ApacheReloadArgs: string;
    BrowserMaxTextBytes: Integer;
    LoginFailLimit: Integer;
    LoginLockMinutes: Integer;
    SessionTimeoutMinutes: Integer;
    CookieSecure: Boolean;
    EnableRawHookEditor: Boolean;
    RawHookMaxBytes: Integer;
    LogDir: string;
    BootstrapAdmin: string;
    BootstrapPassword: string;
    ConfigFile: string;
    InitializerEnableExecute: Boolean;
    InitializerScriptDir: string;
    InitializerBashBin: string;
    InitializerPowerShellBin: string;
    InitializerMaxLogBytes: Integer;
    constructor Create;
    procedure LoadFromFile(const AFileName: string);
  end;

implementation

constructor TAppConfig.Create;
begin
  AppRoot := ExpandFileName(GetCurrentDir);
  { 默认只监听回环地址，由 Apache/Nginx HTTPS 反向代理对外提供服务。
    运维必须显式修改 host 才能让内置明文 HTTP 服务直接暴露到网卡。 }
  Host := '127.0.0.1';
  Port := 8080;
  DataDir := JoinPathSafe(AppRoot, 'data');
  WebRoot := JoinPathSafe(AppRoot, 'web');
  DatabaseDriver := 'sqlite';
  SQLitePath := JoinPathSafe(DataDir, 'liangliangsvn.db');
  LegacyStoreFile := JoinPathSafe(DataDir, 'store.json');
  AuthzOutputPath := JoinPathSafe(DataDir, 'generated/liangliangsvn.authz');
  PasswdOutputPath := JoinPathSafe(DataDir, 'generated/liangliangsvn.passwd');
  ConfigBackupDir := JoinPathSafe(DataDir, 'backups/config');
  RepoBackupDir := JoinPathSafe(DataDir, 'repo_backups');
  RepoRoot := '/var/svn';
  SvnAdminBin := '/usr/bin/svnadmin';
  SvnAuthzBin := '/usr/bin/svnauthz';
  SvnLookBin := '/usr/bin/svnlook';
  SvnBin := '/usr/bin/svn';
  HtpasswdBin := '/usr/bin/htpasswd';
  HtpasswdBcryptCost := 12;
  SvnPublicBaseUrl := '';
  RepoOwner := '';
  RepoGroup := '';
  RepoChmod := '';
  EnableAuthzValidate := True;
  EnableApacheReload := False;
  ApacheReloadBin := '/usr/bin/systemctl';
  ApacheReloadArgs := 'reload apache2';
  BrowserMaxTextBytes := 1024 * 1024;
  LoginFailLimit := 5;
  LoginLockMinutes := 10;
  SessionTimeoutMinutes := 120;
  CookieSecure := True;
  EnableRawHookEditor := False;
  RawHookMaxBytes := 256 * 1024;
  LogDir := JoinPathSafe(AppRoot, 'logs');
  BootstrapAdmin := 'admin';
  BootstrapPassword := '';
  ConfigFile := JoinPathSafe(AppRoot, 'conf/app.ini');
  InitializerEnableExecute := False;
  InitializerScriptDir := JoinPathSafe(DataDir, 'initializer');
  InitializerBashBin := '/usr/bin/bash';
  InitializerPowerShellBin := 'powershell.exe';
  InitializerMaxLogBytes := 512 * 1024;
end;

procedure TAppConfig.LoadFromFile(const AFileName: string);
var
  Ini: TIniFile;
  ConfigFilePath: string;
begin
  ConfigFilePath := ExpandFileName(AFileName);
  ConfigFile := ConfigFilePath;
  if not FileExists(ConfigFilePath) then
    Exit;

  Ini := TIniFile.Create(ConfigFilePath);
  try
    AppRoot := ExpandFileName(Ini.ReadString('app', 'root', AppRoot));
    Host := Trim(Ini.ReadString('server', 'host', Host));
    if Host = '' then
      Host := '127.0.0.1';
    Port := Ini.ReadInteger('server', 'port', Port);
    if (Port < 1) or (Port > 65535) then
      Port := 8080;

    DataDir := JoinPathSafe(AppRoot, Ini.ReadString('path', 'data_dir', 'data'));
    WebRoot := JoinPathSafe(AppRoot, Ini.ReadString('path', 'web_root', 'web'));
    AuthzOutputPath := JoinPathSafe(AppRoot, Ini.ReadString('svn', 'authz_output_path', 'data/generated/liangliangsvn.authz'));
    PasswdOutputPath := JoinPathSafe(AppRoot, Ini.ReadString('svn', 'passwd_output_path', 'data/generated/liangliangsvn.passwd'));
    ConfigBackupDir := JoinPathSafe(AppRoot, Ini.ReadString('svn', 'config_backup_dir', 'data/backups/config'));
    RepoRoot := Ini.ReadString('svn', 'repo_root', RepoRoot);
    SvnAdminBin := Ini.ReadString('svn', 'svnadmin_bin', SvnAdminBin);
    SvnAuthzBin := Ini.ReadString('svn', 'svnauthz_bin', SvnAuthzBin);
    SvnLookBin := Ini.ReadString('svn', 'svnlook_bin', SvnLookBin);
    SvnBin := Ini.ReadString('svn', 'svn_bin', SvnBin);
    HtpasswdBin := Ini.ReadString('svn', 'htpasswd_bin', HtpasswdBin);
    HtpasswdBcryptCost := Ini.ReadInteger('svn', 'htpasswd_bcrypt_cost',
      HtpasswdBcryptCost);
    if (HtpasswdBcryptCost < 4) or (HtpasswdBcryptCost > 17) then
      HtpasswdBcryptCost := 12;
    SvnPublicBaseUrl := Trim(Ini.ReadString('svn', 'public_base_url', SvnPublicBaseUrl));
    RepoOwner := Trim(Ini.ReadString('svn', 'repo_owner', RepoOwner));
    RepoGroup := Trim(Ini.ReadString('svn', 'repo_group', RepoGroup));
    RepoChmod := Trim(Ini.ReadString('svn', 'repo_chmod', RepoChmod));
    EnableAuthzValidate := Ini.ReadBool('svn', 'enable_authz_validate', EnableAuthzValidate);
    LogDir := JoinPathSafe(AppRoot, Ini.ReadString('path', 'log_dir', 'logs'));

    EnableApacheReload := Ini.ReadBool('apache', 'enable_reload', EnableApacheReload);
    ApacheReloadBin := Ini.ReadString('apache', 'reload_bin', ApacheReloadBin);
    ApacheReloadArgs := Ini.ReadString('apache', 'reload_args', ApacheReloadArgs);

    RepoBackupDir := JoinPathSafe(AppRoot, Ini.ReadString('backup', 'repo_backup_dir', 'data/repo_backups'));

    DatabaseDriver := LowerCase(Ini.ReadString('database', 'driver', DatabaseDriver));
    SQLitePath := JoinPathSafe(AppRoot, Ini.ReadString('database', 'sqlite_path', 'data/liangliangsvn.db'));
    LegacyStoreFile := JoinPathSafe(AppRoot, Ini.ReadString('database', 'legacy_json_store', 'data/store.json'));

    BrowserMaxTextBytes := Ini.ReadInteger('browser', 'max_text_bytes', BrowserMaxTextBytes);

    LoginFailLimit := Ini.ReadInteger('security', 'login_fail_limit', LoginFailLimit);
    LoginLockMinutes := Ini.ReadInteger('security', 'login_lock_minutes', LoginLockMinutes);
    SessionTimeoutMinutes := Ini.ReadInteger('security', 'session_timeout_minutes', SessionTimeoutMinutes);
    CookieSecure := Ini.ReadBool('security', 'cookie_secure', CookieSecure);
    EnableRawHookEditor := Ini.ReadBool('security', 'enable_raw_hook_editor',
      EnableRawHookEditor);
    RawHookMaxBytes := Ini.ReadInteger('security', 'raw_hook_max_bytes',
      RawHookMaxBytes);
    if (RawHookMaxBytes < 1024) or (RawHookMaxBytes > 1024 * 1024) then
      RawHookMaxBytes := 256 * 1024;
    { 会话超时必须为正数，避免错误配置意外形成永久会话。 }
    if SessionTimeoutMinutes < 1 then
      SessionTimeoutMinutes := 120;

    BootstrapAdmin := Ini.ReadString('bootstrap', 'admin_user', BootstrapAdmin);
    BootstrapPassword := Ini.ReadString('bootstrap', 'admin_password', BootstrapPassword);

    { 初始化器始终允许生成脚本，但系统命令执行默认关闭，必须由运维显式开启。 }
    InitializerEnableExecute := Ini.ReadBool('initializer', 'enable_execute', InitializerEnableExecute);
    InitializerScriptDir := JoinPathSafe(AppRoot,
      Ini.ReadString('initializer', 'script_dir', 'data/initializer'));
    InitializerBashBin := Ini.ReadString('initializer', 'bash_bin', InitializerBashBin);
    InitializerPowerShellBin := Ini.ReadString('initializer', 'powershell_bin', InitializerPowerShellBin);
    InitializerMaxLogBytes := Ini.ReadInteger('initializer', 'max_log_bytes', InitializerMaxLogBytes);
    if InitializerMaxLogBytes < 65536 then
      InitializerMaxLogBytes := 65536;
    if InitializerMaxLogBytes > 8 * 1024 * 1024 then
      InitializerMaxLogBytes := 8 * 1024 * 1024;
  finally
    Ini.Free;
  end;
end;

end.
