# LiangliangSVN Linux 部署运维手册

## 1. 部署目标

本文面向 Linux 单机 SQLite 主线版本。部署后由 LiangliangSVN 负责：

- 平台用户、用户组和角色管理。
- SVN 仓库登记、浏览、备份和 Hook 管理。
- SVN `authz/passwd` 生成、预览、应用和回滚。
- SQLite 本机数据库持久化。

PostgreSQL 不属于当前 v1.x SQLite 主线，后续作为企业增强版单独设计。

## 2. 系统依赖

Debian/Ubuntu：

```bash
sudo apt update
sudo apt install -y fpc build-essential binutils libc6-dev libsqlite3-dev sqlite3 subversion curl ca-certificates apache2-utils
```

RHEL/CentOS/Rocky：

```bash
sudo dnf install -y fpc gcc binutils glibc-devel sqlite-devel sqlite subversion curl ca-certificates httpd-tools
```

openSUSE/SLES：

```bash
sudo zypper --non-interactive install fpc gcc binutils glibc-devel sqlite3-devel sqlite3 subversion curl ca-certificates apache2-utils
```

最小依赖：

- `fpc`：把 Pascal 源码编译为目标文件。
- `gcc/binutils/glibc 开发包`：提供 Linux 最终链接所需的 `ld`、`crti.o/crtn.o` 和 `crtbegin.o/crtend.o`。
- SQLite3 开发/运行库：运行 SQLite 存储。
- `subversion`：提供 `svnadmin/svnlook/svn/svnauthz`。其中仓库创建依赖 `svnadmin`，仓库浏览依赖 `svnlook`，Blame 依赖官方 `svn` 客户端。
- `apache2-utils/httpd-tools`：提供 `htpasswd`，平台新增和重置 SVN 用户密码时用它生成 bcrypt。
- `curl`：供 `start.sh` 做 HTTP 健康检查。

## 2.1 安装官方最新版 svnauthz

Apache Subversion 官方只发布源码包；如果需要官方推荐 LTS 版本的 `svnauthz`，可以使用项目自带脚本从 Apache 官方源码构建安装：

```bash
cd LiangliangSVN
INSTALL_DEPS=1 bash install_svnauthz_latest.sh
```

默认安装 Apache Subversion 1.14.5 LTS 到：

```text
/opt/subversion-1.14.5/bin/svnauthz
```

安装成功后修改 `conf/app.ini`：

```ini
[svn]
svnauthz_bin=/opt/subversion-1.14.5/bin/svnauthz
enable_authz_validate=1
```

然后重启：

```bash
bash restart.sh
```

如果未来官方发布新 LTS 版本，可覆盖版本号：

```bash
SUBVERSION_VERSION=新版本号 bash install_svnauthz_latest.sh
```

## 3. 解压与编译

源码包解压后的目录必须是：

```text
LiangliangSVN/
```

编译：

```bash
cd LiangliangSVN
bash build.sh
```

全新服务器已经安装 FPC，但尚未安装本机链接工具链时，可以显式安装依赖并继续编译：

```bash
bash build.sh --install-deps
```

该参数会调用 apt/dnf/yum/zypper，需要 root 或 sudo 权限。普通 `bash build.sh` 只做依赖检查，不会安装软件包。

需要清理旧编译输出时：

```bash
bash build.sh --clean
```

安装依赖并清理重编译可以组合使用：

```bash
bash build.sh --clean --install-deps
```

编译成功后生成：

```text
bin/liangliangsvn
```

## 4. 基础配置

配置文件：

```text
conf/app.ini
```

常用配置：

```ini
[server]
host=127.0.0.1
port=8080

[database]
driver=sqlite
sqlite_path=data/liangliangsvn.db

[security]
login_fail_limit=5
login_lock_minutes=10
session_timeout_minutes=120
cookie_secure=1
enable_raw_hook_editor=0
raw_hook_max_bytes=262144

[initializer]
enable_execute=0
script_dir=data/initializer
bash_bin=/usr/bin/bash
max_log_bytes=524288

[svn]
repo_root=/var/svn
authz_output_path=data/generated/liangliangsvn.authz
passwd_output_path=data/generated/liangliangsvn.passwd
svnadmin_bin=/usr/bin/svnadmin
svnlook_bin=/usr/bin/svnlook
svn_bin=/usr/bin/svn
svnauthz_bin=/usr/bin/svnauthz
htpasswd_bin=/usr/bin/htpasswd
htpasswd_bcrypt_cost=12
enable_authz_validate=1
public_base_url=https://svn.example.com/svn
repo_owner=apache
repo_group=apache
repo_chmod=ug+rwX,o-rwx
```

生产环境接入 Apache `mod_dav_svn` 时，再把 `authz_output_path/passwd_output_path` 改到真实配置路径。
如果希望仓库浏览里生成 Apache SVN 访问地址，把 `public_base_url` 改为当前 SVN 根地址，例如 `https://svn.ciec.com/svn`。

如果 LiangliangSVN 以 root 创建仓库，而 Apache `mod_dav_svn` 以独立用户访问仓库，需要配置仓库创建后的属主和权限修正。

CentOS/RHEL 常见配置：

```ini
[svn]
repo_owner=apache
repo_group=apache
repo_chmod=ug+rwX,o-rwx
```

Debian/Ubuntu 常见配置：

```ini
[svn]
repo_owner=www-data
repo_group=www-data
repo_chmod=ug+rwX,o-rwx
```

留空则不自动执行 `chown/chmod`，适合已经通过运行用户、ACL 或外部脚本管理仓库权限的环境。

`session_timeout_minutes` 表示登录后连续多少分钟没有有效请求就自动退出，必须大于 0。未配置时默认 120 分钟；服务端采用滑动超时，每次通过身份和 CSRF 校验的请求都会刷新活动时间。

## 5. 启停服务

启动：

```bash
bash start.sh
```

停止：

```bash
bash stop.sh
```

重启：

```bash
bash restart.sh
```

运行文件：

```text
run/liangliangsvn.pid
logs/server.out
```

`start.sh` 会在启动后检查进程是否存活，并在安装了 `curl` 时访问：

```text
http://127.0.0.1:端口/api/health
```

可通过环境变量调整等待秒数：

```bash
LLSVN_START_TIMEOUT=30 bash start.sh
LLSVN_STOP_TIMEOUT=30 bash stop.sh
```

需要临时使用其他配置文件时：

```bash
LLSVN_CONF=/opt/liangliangsvn/conf/app.prod.ini bash start.sh
```

## 6. 首次登录

空库首次启动会创建超级管理员，默认用户名为 `admin`，密码由系统安全随机源生成。执行 `bash start.sh` 后，终端会显示一次：

```text
LiangliangSVN 首次管理员账号已创建
用户名: admin
密码: 随机生成的 20 位密码
```

`start.sh` 显示后会删除权限为 `0600` 的临时凭据文件，密码不会长期进入 `logs/server.out`。已有数据库再次启动时不会重复生成。

首次密码遗失时不能从 SQLite 哈希反查明文。使用离线恢复命令：

```bash
bash stop.sh
bin/liangliangsvn -c conf/app.ini --reset-admin-password
bash start.sh
```

恢复命令会把 `[bootstrap] admin_user` 指定账号恢复为启用的 `super`，重置平台密码和 Apache 密码哈希，但不启动 Web 服务；新密码只显示在当前终端。

上线后立即完成：

- 修改管理员密码。
- 按实际安全要求设置 `session_timeout_minutes`，例如内网管理平台可使用 30 到 120 分钟。
- 检查 `conf/app.ini` 中的 SVN 命令路径，尤其是 `svnadmin_bin/svnlook_bin/svn_bin/svnauthz_bin`。
- 如需在仓库浏览中复制 Apache SVN 地址，检查 `public_base_url` 是否与 Apache `Location /svn` 对外地址一致。
- 如需 Apache 直接访问平台创建的新仓库，检查 `repo_owner/repo_group/repo_chmod` 是否匹配当前 Apache 运行用户。
- 检查 `repo_root` 和输出文件目录权限。
- 在系统页确认 SQLite、SVN 命令、目录和 Hook 状态。

### 6.1 普通用户和会话边界

- 平台角色为 `user` 的普通用户可以正常登录，但 Web UI 只显示“仓库浏览”。
- 普通用户只能调用个人信息、退出和 `/api/repos/browser/*` 接口。
- 可见仓库和路径由平台中的 SVN 用户、用户组和路径权限规则计算，不能仅依赖前端菜单隐藏。
- 最近访问和收藏保存在浏览器本地，并按登录账号隔离。
- 会话不写入 SQLite，只保存在当前服务进程内；执行 `bash restart.sh` 后所有账号都需要重新登录。
- 主动点击“退出”会调用服务端注销接口，旧 Cookie 不能继续访问。

### 6.2 系统初始化页面

“系统初始化”仅对 `super` 超级管理员显示，后端 API 同样执行角色校验。页面支持：

- 自动识别 Debian/Ubuntu、RHEL/CentOS/Rocky/Alma、openSUSE/SLES。
- 手工指定目标平台并生成其他服务器可用的脚本。
- 选择仅 SVN 工具、svnserve、Apache HTTP/HTTPS 三种模式。
- 配置仓库根目录、初始仓库、服务用户、端口、认证文件、证书、防火墙和 SELinux。
- 先生成脚本并审阅，再进行二次确认执行。
- 后台轮询安装日志和退出码，安装成功后同步 `app.ini` 推荐配置。

默认配置：

```ini
[initializer]
enable_execute=0
script_dir=data/initializer
bash_bin=/usr/bin/bash
powershell_bin=powershell.exe
max_log_bytes=524288
```

`enable_execute=0` 时脚本生成和复制仍可用，但执行按钮不可用。确需页面执行时：

1. 确认当前服务器处于初始化维护窗口。
2. 确认 LiangliangSVN 服务进程以 `root` 运行。
3. 将 `enable_execute` 临时改为 `1` 并执行 `bash restart.sh`。
4. 在页面完整审阅脚本，输入 `INSTALL` 二次确认。
5. 安装和配置同步完成后恢复 `enable_execute=0`，再次重启服务。

脚本和日志目录：

```text
data/initializer/scripts/
data/initializer/logs/
```

一次只允许执行一个任务。页面不提供强制取消包管理器操作，避免中断 `apt/dnf/yum/zypper/rpm` 后损坏系统软件包状态。

Apache 模式与平台现有 `authz/passwd` 模型完整兼容。svnserve 的 `password-db` 是明文 INI，不能使用 Apache htpasswd 哈希，因此脚本使用独立的 `svnserve-passwd`，账号需单独维护。

## 7. 反向代理建议

建议生产环境使用 Nginx/Apache 反向代理到 `127.0.0.1:8080`，并在代理层启用 HTTPS。

Nginx 示例：

```nginx
location / {
    proxy_pass http://127.0.0.1:8080;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
}
```

## 8. 日常运维检查

建议上线后定期检查：

- `logs/server.out` 是否存在启动异常。
- Web UI 系统页的命令、目录、SQLite 和 Hook 状态。
- `data/liangliangsvn.db` 是否纳入备份。
- `data/backups/config` 是否保留足够的 authz/passwd 变更备份。
- SVN 仓库 hotcopy 备份目录是否有独立磁盘空间。
- 随机抽查普通用户，确认只能看到已授权仓库和路径，直接访问管理 API 返回 HTTP `403`。
- 调整 `session_timeout_minutes` 后执行 `bash restart.sh`，并确认旧会话返回 HTTP `401`。

## 9. v1.2.2 生产安全基线

生产环境建议保持以下配置：

```ini
[server]
host=127.0.0.1

[svn]
htpasswd_bin=/usr/bin/htpasswd
htpasswd_bcrypt_cost=12
enable_authz_validate=1

[security]
cookie_secure=1
enable_raw_hook_editor=0
raw_hook_max_bytes=262144
```

- 由 Apache/Nginx 在同机反向代理 `127.0.0.1:8080`，对外只提供 HTTPS。
- 不要为了远程访问直接把 `host` 改成 `0.0.0.0`；确有跨机代理需求时，应配合内网防火墙和 TLS。
- `cookie_secure=1` 时浏览器只通过 HTTPS 发送登录 Cookie，这是预期行为。
- `enable_authz_validate=1` 时，`svnauthz` 缺失或校验失败会阻止覆盖 authz，而不是降级跳过。
- 原始 Hook 内容等价于服务端代码执行能力。保持编辑器关闭，日常只使用受约束模板；临时开启后应在维护结束立即关闭并重启。
- 新增或接管仓库必须位于 `repo_root` 的直属子目录；恢复只能选择页面列出的 `repo_backup_dir` 直属备份。
