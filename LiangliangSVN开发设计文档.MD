# LiangliangSVN 开发设计文档

## 1. 项目定位

LiangliangSVN 是一个面向 Linux SVN 服务端的统一管理平台，用 FPC/Delphi 技术栈开发服务端核心，提供现代化 Web UI，用于替代分散的 WebSVN、iF.SVNAdmin、手工编辑 `authz/passwd`、命令行 `svnadmin` 等管理方式。

平台目标不是简单复制 WebSVN 或 SVNAdmin，而是做成一个“SVN 服务端控制台”：

- 仓库浏览、提交历史、文件查看、差异查看集中在同一个 Web UI。
- 用户、用户组、仓库管理员、审计员统一管理。
- 可视化维护 SVN 权限，自动生成并校验 `authz` 配置。
- 支持仓库创建、导入、备份、恢复、钩子管理、访问审计。
- 针对 Linux 生产环境设计，强调权限隔离、配置可回滚、操作可审计。

## 2. 建设目标

### 2.1 核心目标

1. 提供现代化 Web 管理界面，替代传统 WebSVN 与 iF.SVNAdmin 的割裂体验。
2. 支持 SVN 仓库全生命周期管理，包括创建、归档、浏览、权限、备份和钩子。
3. 支持用户、用户组、角色、仓库级权限和路径级权限管理。
4. 支持 Apache `mod_dav_svn` 模式下的 `passwd/authz` 管理。
5. 设计时保留 `svnserve` 模式兼容空间，但第一阶段优先支持 Apache HTTP(S) 模式。
6. 后端核心使用 FPC，目标部署系统为 Linux。
7. 所有高风险操作必须可审计、可预览、可回滚。

### 2.2 非目标

第一阶段不建议一开始就做完整的 SVN 协议服务端，也不建议替代 Apache 或 svnserve 本身。LiangliangSVN 应该作为管理控制台存在，通过安全封装调用 SVN 原生命令和管理配置文件。

第一阶段也不建议直接实现复杂的 SVN C API 绑定。FPC 调用 `svnadmin`、`svnlook`、`svn` 等成熟命令更稳妥，后续再按性能瓶颈决定是否引入 libsvn 绑定。

## 3. 推荐技术架构

### 3.1 总体架构

```mermaid
flowchart LR
    Browser["现代 Web UI"] --> Nginx["Nginx / HTTPS"]
    Nginx --> App["LiangliangSVN Server<br/>FPC Linux Service"]
    App --> DB["SQLite"]
    App --> Worker["SVN 管理执行器"]
    Worker --> SVNAdmin["svnadmin / svnlook / svn / htpasswd"]
    Worker --> Files["repositories / authz / passwd / hooks"]
    App --> Audit["审计日志"]
    Apache["Apache mod_dav_svn"] --> Repos["SVN Repositories"]
    Apache --> Authz["authz/passwd"]
```

### 3.2 后端技术建议

后端建议采用 FPC 作为主语言，部署为 Linux systemd 服务。

推荐组合：

- FPC 3.2.x 或更新稳定版。
- Lazarus 可作为本地开发 IDE，但服务端代码尽量保持纯 FPC 工程结构。
- Web 服务框架优先考虑 `fphttpserver/fcl-web` 或 mORMot2。
- 当前主线使用 SQLite，满足单机 Linux 部署和源码包开箱运行；PostgreSQL 作为未来企业增强版单独设计。
- JSON 处理使用 FPC 标准 `fpjson/jsonparser`，或由 mORMot2 统一处理。
- 命令执行封装使用 `TProcess`，禁止拼接 shell 字符串。
- 配置文件写入采用临时文件 + 校验 + 原子替换。

架构选择建议：

| 方案 | 优点 | 风险 | 建议 |
| --- | --- | --- | --- |
| `fcl-web/fphttpserver` | FPC 原生、依赖少、容易部署 | 需要自己封装路由、中间件、鉴权 | 适合轻量第一版 |
| mORMot2 | 性能好、REST/ORM/JSON 能力强、支持 FPC | 学习成本较高 | 适合正式平台长期演进 |
| Brook Framework | Web 开发体验较现代 | 生态和维护情况需验证 | 可作为备选 |

推荐结论：如果目标是稳定可控，第一版可以使用 `fcl-web + 自研轻量路由`；如果希望从一开始就有更完整的 REST/ORM 能力，可以选 mORMot2。

### 3.3 前端技术建议

虽然服务端使用 FPC/Delphi 技术栈，但现代 UI 不建议用服务端模板硬写 HTML。建议采用独立前端 SPA：

- Vue 3 + TypeScript + Vite。
- Element Plus 或 Naive UI 作为组件库。
- Pinia 管理前端状态。
- Monaco Editor 用于文件查看、diff、authz 预览。
- ECharts 用于访问统计、仓库趋势、用户活跃度。

前端最终构建为静态文件，由 FPC 服务直接托管，或由 Nginx 托管。

## 4. 系统模块设计

### 4.1 控制台首页

首页应提供运维人员最关心的信息：

- 仓库数量、用户数量、用户组数量。
- 最近提交记录。
- 最近权限变更记录。
- 仓库磁盘占用排行。
- 最近失败登录、权限拒绝、备份失败等告警。
- SVN 服务状态、Apache 状态、磁盘剩余空间。

设计重点：不要做成营销型首页，应做成密集但清晰的运维工作台。

### 4.2 仓库管理

功能：

- 新建仓库。
- 仓库列表、搜索、标签、负责人。
- 仓库基础信息：路径、UUID、创建时间、最后版本号、磁盘占用。
- 仓库归档、禁用、恢复。
- 仓库备份、下载备份、恢复备份。
- 仓库钩子管理：`pre-commit`、`post-commit`、`pre-revprop-change` 等。
- 仓库配置检查：目录权限、hooks 权限、Apache 可访问性。

实现建议：

- 新建仓库调用 `svnadmin create`。
- 仓库信息通过 `svnlook youngest`、`svnlook uuid`、文件系统统计获取。
- 删除仓库不做物理删除，第一阶段仅支持禁用或归档。
- 真正物理删除需要二次确认、审计记录、备份检查。

### 4.3 仓库浏览器

替代 WebSVN 的核心体验：

- 树形目录浏览。
- 文件内容查看。
- 提交历史查看。
- 单文件版本历史。
- 两版本 diff。
- blame/annotate。
- 下载单文件。
- 下载指定路径的压缩包。
- Markdown、代码文件语法高亮。

实现建议：

- 第一阶段通过 `svnlook tree`、`svnlook cat`、`svnlook log`、`svnlook changed` 获取本地仓库内容。
- 对大文件设置预览限制，例如默认 2 MB 内可在线查看，超过则提示下载。
- 二进制文件仅显示元信息和下载按钮。
- diff 可调用 `svn diff file://...`，或者使用临时 checkout/cache 方案。

### 4.4 用户管理

功能：

- 用户新增、编辑、禁用、删除。
- 修改密码、强制重置密码。
- 用户所属组管理。
- 用户仓库权限总览。
- 用户登录记录、操作记录。
- 支持备注、邮箱、手机号、部门等扩展字段。

认证方式建议：

第一阶段支持本地账号，即平台数据库保存用户元数据，SVN HTTP 认证文件保存密码摘要。

密码文件策略：

- Apache 模式下生成 `htpasswd` 兼容文件。
- 不在平台数据库保存明文密码。
- 平台可保存密码更新时间、是否强制重置等状态。
- 密码写入时先生成临时 passwd 文件，通过校验后原子替换。

后续扩展：

- LDAP/AD 登录。
- OAuth2/OIDC 单点登录。
- 企业微信/钉钉登录。

### 4.5 用户组管理

功能：

- 用户组新增、编辑、删除。
- 成员维护。
- 组负责人。
- 组权限总览。
- 组嵌套策略。

建议第一阶段不要支持组嵌套。SVN authz 的组嵌套容易造成权限解释复杂，第一版应保持简单透明：

- 用户可以属于多个组。
- 权限计算结果可视化展示。
- 如果后续确实需要组嵌套，必须增加循环引用检测和权限解释器。

### 4.6 权限管理

这是平台最重要的模块。

SVN `authz` 权限模型核心：

- 支持全局组定义 `[groups]`。
- 支持仓库路径段 `[repo:/path]`。
- 权限值包括空、`r`、`rw`。
- `*` 表示所有用户。
- `@group` 表示用户组。
- 路径权限具有继承和覆盖关系。

平台 UI 应避免让管理员直接编辑 authz 文本，而是提供可视化矩阵：

| 仓库 | 路径 | 主体类型 | 主体 | 权限 | 继承来源 | 状态 |
| --- | --- | --- | --- | --- | --- | --- |
| project-a | `/` | 用户组 | `dev` | `rw` | 当前路径 | 生效 |
| project-a | `/tags` | 用户组 | `dev` | `r` | 当前路径 | 覆盖 |
| project-a | `/secret` | 用户 | `zhangsan` | 空 | 当前路径 | 拒绝 |

功能：

- 仓库级权限配置。
- 路径级权限配置。
- 用户/组权限矩阵。
- 权限模拟：选择用户和路径，显示最终权限。
- 冲突检测：同一路径同一主体重复配置、无效组、无效用户。
- 变更预览：保存前展示将生成的 authz diff。
- 一键回滚到上一个 authz 版本。

实现建议：

- 数据库保存结构化权限规则。
- 服务端生成 `authz` 文件，不以 `authz` 文件作为唯一数据源。
- 每次生成前做内部权限解释校验。
- 每次生成后调用 `svnauthz validate`；如果目标环境没有该命令，则提供内置解析器校验。
- 原 `authz` 文件保留版本快照。

### 4.7 平台角色与后台权限

SVN 访问权限和 LiangliangSVN 平台管理权限必须分开。

建议内置角色：

| 角色 | 说明 |
| --- | --- |
| 超级管理员 | 系统配置、所有仓库、所有用户、所有权限 |
| 系统管理员 | 管理用户、组、系统任务，但不能越权查看敏感仓库内容 |
| 仓库管理员 | 管理指定仓库的用户授权、钩子、备份 |
| 审计员 | 只读查看配置、权限和操作日志 |
| 普通用户 | 浏览自己有权限的仓库和个人信息 |

平台后台权限建议采用 RBAC：

- `system.config.read/write`
- `repo.create`
- `repo.read`
- `repo.admin`
- `repo.backup`
- `user.manage`
- `group.manage`
- `authz.manage`
- `audit.read`

### 4.8 审计日志

所有管理类操作必须审计：

- 登录、退出、登录失败。
- 新增/禁用/删除用户。
- 修改用户组。
- 修改仓库权限。
- 创建、归档、恢复仓库。
- 备份、恢复。
- 修改 hook。
- 修改系统配置。

审计字段：

| 字段 | 说明 |
| --- | --- |
| id | 日志 ID |
| actor_user_id | 操作人 |
| action | 操作类型 |
| target_type | 对象类型 |
| target_id | 对象 ID |
| client_ip | 客户端 IP |
| user_agent | 浏览器信息 |
| before_json | 修改前 |
| after_json | 修改后 |
| result | 成功/失败 |
| error_message | 错误信息 |
| created_at | 时间 |

审计日志只允许追加，不允许普通管理员删除。可提供归档功能。

### 4.9 备份与恢复

备份类型：

- 仓库热备份：`svnadmin hotcopy`。
- 仓库 dump：`svnadmin dump`。
- 配置备份：`authz/passwd/hooks/平台配置`。
- 数据库备份：SQLite 文件备份。

建议第一阶段实现：

- 手动备份。
- 定时备份。
- 备份文件列表。
- 备份下载。
- 备份校验。
- 恢复前预检查。

恢复策略：

1. 停止目标仓库访问或切换为只读。
2. 备份当前状态。
3. 恢复目标备份。
4. 校验仓库 UUID、最新版本、目录权限。
5. 重新加载 Apache。
6. 写入审计日志。

### 4.10 Hook 管理

Hook 是 SVN 管理平台很容易做出差异化体验的地方。

功能：

- 在线启用/禁用 hook。
- 模板化 hook。
- 提交备注校验。
- 文件大小限制。
- 禁止提交指定扩展名。
- 提交后 Webhook 通知。
- 提交后同步到镜像目录。

安全策略：

- Hook 脚本不能由普通仓库管理员随意写任意 shell。
- 第一阶段建议只允许从平台内置模板生成。
- 如果开放自定义脚本，必须限制角色并记录审计。
- Hook 文件写入后必须检查执行权限和 shebang。

### 4.11 系统配置管理

需要支持的配置项：

- SVN 仓库根目录，例如 `/var/svn/repos`。
- Apache SVN 访问根路径，例如 `/svn`。
- `authz` 文件路径。
- `passwd` 文件路径。
- 备份目录。
- 临时目录。
- 日志目录。
- Apache reload 命令。
- SVN 命令路径。
- 平台访问地址。
- 邮件/通知配置。

配置应保存在平台数据库和配置文件中。敏感信息需要单独加密保存。

## 5. Linux 部署模型

### 5.1 推荐目录

```text
/opt/liangliangsvn/
  bin/
    liangliangsvn
  web/
    index.html
    assets/
  conf/
    app.ini
  data/
    liangliangsvn.db
  logs/
  backups/
  tmp/

/var/svn/repos/
  project-a/
  project-b/

/etc/subversion/
  liangliangsvn.authz
  liangliangsvn.passwd
```

### 5.2 systemd 服务

```ini
[Unit]
Description=LiangliangSVN Management Server
After=network.target

[Service]
Type=simple
User=liangliangsvn
Group=liangliangsvn
ExecStart=/opt/liangliangsvn/bin/liangliangsvn -c /opt/liangliangsvn/conf/app.ini
Restart=on-failure
WorkingDirectory=/opt/liangliangsvn
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
```

### 5.3 权限隔离

建议创建独立 Linux 用户：

```text
liangliangsvn
```

该用户不直接拥有系统全部权限，只通过明确授权访问：

- 平台自身目录。
- SVN 仓库目录的必要读写权限。
- `authz/passwd` 文件的写权限。
- 备份目录写权限。
- 通过 sudoers 允许有限命令，例如 reload Apache。

sudoers 示例思路：

```text
liangliangsvn ALL=(root) NOPASSWD: /usr/bin/systemctl reload apache2
liangliangsvn ALL=(root) NOPASSWD: /usr/bin/systemctl reload httpd
```

实际部署时应按发行版选择 `apache2` 或 `httpd`。

## 6. 数据库设计草案

### 6.1 主要表

```text
sys_user
sys_group
sys_user_group
sys_role
sys_user_role
svn_repository
svn_path_rule
svn_authz_snapshot
svn_password_account
svn_hook
backup_job
backup_file
audit_log
system_config
```

### 6.2 用户表

```sql
create table sys_user (
  id integer primary key autoincrement,
  username varchar(100) not null unique,
  display_name varchar(100),
  email varchar(200),
  mobile varchar(50),
  status varchar(20) not null,
  is_admin integer not null default 0,
  password_updated_at datetime,
  last_login_at datetime,
  created_at datetime not null,
  updated_at datetime not null
);
```

### 6.3 用户组表

```sql
create table sys_group (
  id integer primary key autoincrement,
  group_name varchar(100) not null unique,
  display_name varchar(100),
  description text,
  status varchar(20) not null,
  created_at datetime not null,
  updated_at datetime not null
);
```

### 6.4 仓库表

```sql
create table svn_repository (
  id integer primary key autoincrement,
  repo_key varchar(100) not null unique,
  display_name varchar(200),
  repo_path varchar(500) not null,
  uuid varchar(100),
  status varchar(20) not null,
  owner_user_id integer,
  description text,
  created_at datetime not null,
  updated_at datetime not null
);
```

### 6.5 权限规则表

```sql
create table svn_path_rule (
  id integer primary key autoincrement,
  repo_id integer not null,
  path varchar(1000) not null,
  subject_type varchar(20) not null,
  subject_key varchar(100) not null,
  access_level varchar(10) not null,
  priority integer not null default 0,
  enabled integer not null default 1,
  created_at datetime not null,
  updated_at datetime not null
);
```

字段说明：

- `subject_type`: `user`、`group`、`anonymous`、`all`。
- `subject_key`: 用户名、组名、`*`。
- `access_level`: `none`、`r`、`rw`。
- `path`: SVN 路径，例如 `/`、`/trunk`、`/branches/product-a`。

### 6.6 authz 快照表

```sql
create table svn_authz_snapshot (
  id integer primary key autoincrement,
  version_no integer not null,
  content text not null,
  content_hash varchar(100) not null,
  created_by integer not null,
  created_at datetime not null,
  apply_result varchar(20) not null,
  error_message text
);
```

### 6.7 结构化规则快照表

v0.11.0 增加结构化规则快照，用于回滚数据库中的用户、用户组、仓库和权限规则。

```sql
create table svn_rule_snapshot (
  id integer primary key autoincrement,
  created_at text not null,
  created_by text not null,
  message text,
  content_json text not null,
  user_count integer not null,
  group_count integer not null,
  repo_count integer not null,
  rule_count integer not null
);
```

说明：

- `content_json` 保存用户、用户组、仓库、权限规则的结构化版本。
- 结构化回滚不删除审计日志和快照表，避免丢失操作历史。
- 结构化回滚后重新生成 `authz/passwd` 预览，实际写入仍走“应用生成文件”流程。

## 7. API 设计草案

### 7.1 认证

```text
POST /api/login
POST /api/logout
GET  /api/me
POST /api/me/password
```

### 7.2 仓库

```text
GET    /api/repos
POST   /api/repos
GET    /api/repos/{repoId}
PUT    /api/repos/{repoId}
POST   /api/repos/{repoId}/archive
POST   /api/repos/{repoId}/restore
GET    /api/repos/{repoId}/stats
```

### 7.3 仓库浏览

```text
GET /api/repos/browser/repos
GET /api/repos/browser/youngest?repoId=1
GET /api/repos/browser/info?repoId=1&path=/trunk&rev=HEAD
GET /api/repos/browser/tree?repoId=1&path=/trunk&rev=HEAD
GET /api/repos/browser/file?repoId=1&path=/trunk/a.pas&rev=HEAD
GET /api/repos/browser/raw?repoId=1&path=/trunk/a.pas&rev=HEAD
GET /api/repos/browser/history?repoId=1&path=/trunk/a.pas&rev=HEAD&limit=40
GET /api/repos/browser/search?repoId=1&path=/trunk&rev=HEAD&q=readme&limit=200
GET /api/repos/browser/search?repoId=1&path=/trunk&rev=HEAD&q=关键字&type=content
GET /api/repos/browser/log?repoId=1&rev=HEAD
GET /api/repos/browser/changed?repoId=1&rev=HEAD&path=/trunk
GET /api/repos/browser/commit?repoId=1&rev=20&path=/trunk
GET /api/repos/browser/blame?repoId=1&path=/trunk/a.pas&rev=20
GET /api/repos/browser/diff?repoId=1&rev=HEAD
GET /api/repos/browser/diff?repoId=1&path=/trunk/a.pas&rev=20
```

浏览权限由 SQLite 中的结构化权限规则决定：

- `super/sysadmin/repo_admin` 可浏览全部已登记仓库。
- 普通用户只能看到命中 `r/rw` 的仓库和路径。
- 当用户只拥有深层路径权限时，父目录允许显示用于导航，但未授权兄弟目录和文件会被裁剪。
- 全仓库 `log/changed/diff` 需要仓库根路径可读，避免泄露未授权路径内容。
- `search` 结果也按权限裁剪，避免普通用户通过搜索探测未授权文件名。
- `search type=content` 会按扫描文件数、单文件大小和结果数限制全文搜索成本，并继续按权限裁剪。
- `history` 要求目标路径本身可读，避免对无权限路径进行版本追踪。
- `commit` 提交详情中的 changed 和 diff 只返回当前路径授权范围内的内容。
- `blame` 只允许对已授权可读的单个文件执行。
- `diff` 传入 `path` 时只返回目标路径命中的 diff 段；未命中时返回空 diff，避免误返回全仓库差异。

### 7.4 用户和用户组

```text
GET    /api/users
POST   /api/users
GET    /api/users/{userId}
PUT    /api/users/{userId}
POST   /api/users/{userId}/disable
POST   /api/users/{userId}/password/reset

GET    /api/groups
POST   /api/groups
GET    /api/groups/{groupId}
PUT    /api/groups/{groupId}
POST   /api/groups/{groupId}/members
DELETE /api/groups/{groupId}/members/{userId}
```

### 7.5 权限

```text
GET  /api/repos/{repoId}/permissions
POST /api/repos/{repoId}/permissions/rules
PUT  /api/repos/{repoId}/permissions/rules/{ruleId}
DELETE /api/repos/{repoId}/permissions/rules/{ruleId}

POST /api/permissions/simulate
POST /api/permissions/preview-authz
POST /api/permissions/apply-authz
GET  /api/permissions/authz-snapshots
POST /api/permissions/authz-snapshots/{snapshotId}/rollback
```

### 7.6 备份

```text
GET  /api/backups
POST /api/repos/{repoId}/backup
POST /api/repos/{repoId}/restore-backup
GET  /api/backups/{backupId}/download
```

### 7.7 审计

```text
GET /api/audit-logs
GET /api/audit-logs/{id}
```

## 8. 关键后端服务设计

### 8.1 命令执行服务

所有外部命令统一通过 `CommandRunner` 执行：

- 使用参数数组，不经过 shell。
- 固定命令白名单。
- 记录命令、参数、退出码、耗时。
- 捕获 stdout/stderr。
- 设置超时时间。
- 大输出写入临时文件，避免内存暴涨。

禁止：

```pascal
ExecuteProcess('/bin/sh', ['-c', UserInput]);
```

推荐：

```pascal
RunCommand('/usr/bin/svnlook', ['youngest', RepoPath]);
```

### 8.2 authz 生成服务

流程：

1. 从数据库读取用户组和权限规则。
2. 生成内存中的 authz 文本。
3. 运行内置 parser 检查语法。
4. 如果系统存在 `svnauthz`，调用 `svnauthz validate` 二次校验。
5. 生成 diff 供前端预览。
6. 用户确认后写入临时文件。
7. 原子替换目标 authz。
8. reload Apache。
9. 写入快照和审计日志。

### 8.3 passwd 生成服务

流程：

1. 用户新增或改密时生成 Apache htpasswd 兼容密码摘要。
2. 更新平台用户状态。
3. 重新生成 passwd 临时文件。
4. 校验格式。
5. 原子替换目标 passwd。
6. reload Apache 或让 Apache 自动读取新文件。
7. 写入审计日志。

### 8.4 仓库服务

功能封装：

- `CreateRepository`
- `GetRepositoryInfo`
- `ListRepositoryTree`
- `ReadFileAtRevision`
- `GetLog`
- `GetChangedFiles`
- `BackupRepository`
- `RestoreRepository`

第一版优先调用 SVN 官方命令，不直接解析仓库内部文件。

### 8.5 任务服务

备份、恢复、统计扫描等耗时操作不应阻塞 HTTP 请求。建议加入轻量任务系统：

- 任务表记录状态。
- 后台线程或独立 worker 执行。
- 前端轮询任务状态。
- 任务日志可查看。

任务状态：

```text
pending
running
success
failed
cancelled
```

## 9. UI 设计建议

### 9.1 整体风格

目标用户是运维人员、开发负责人、配置管理员。UI 应该是安静、清晰、信息密度较高的后台系统，不要做成大幅宣传页。

建议布局：

- 顶部：系统名、全局搜索、通知、当前用户。
- 左侧：一级导航。
- 主区域：列表、表单、权限矩阵、仓库浏览。
- 右侧抽屉：详情、审计、权限解释。

### 9.2 导航结构

```text
工作台
仓库
  仓库列表
  仓库浏览
  备份恢复
用户与权限
  用户
  用户组
  权限矩阵
  权限模拟
审计
  操作日志
  登录日志
系统
  系统配置
  服务检查
  任务中心
```

### 9.3 关键页面

#### 仓库列表页

- 表格列：仓库名、地址、最新版本、大小、负责人、状态、最后提交、操作。
- 操作：浏览、权限、备份、设置。
- 支持按状态、负责人、标签过滤。

#### 仓库浏览页

- 左侧列出当前账号可浏览的仓库，支持搜索和分页。
- 主区域顶部显示仓库、当前路径、版本胶囊、作者、时间和提交说明。
- 版本胶囊默认显示最新版本号，支持切换最新版本、打开历史或手工输入修订号。
- 面包屑导航支持从根目录逐级进入路径。
- 目录表格只显示当前目录直接子项，并区分目录/文件。
- 文件点击后在页面下方预览，过大或二进制内容会阻止在线展示。
- 原始文件入口用于源码和文本文档下载，下载名使用 SVN 路径中的真实文件名。
- 搜索框在当前路径下递归查找文件名、路径或受限文本内容，结果可直接打开。
- 历史按钮展示路径历史版本，可跳转到历史版本查看，也可进入提交详情。
- 提交详情展示提交说明、变更路径和当前路径授权范围内的 diff。
- 目录中存在 `README.md/README.txt/README` 时自动预览。
- 文件预览区支持当前文件差异查看、Blame、行号和轻量关键字高亮。
- 文件预览自动识别 UTF-8、UTF-8 BOM 和 GBK 文本编码。
- 配置 `public_base_url` 后，目录和文件可打开或复制 Apache SVN 外链。
- 左侧栏保存收藏路径和最近访问路径，便于回到常用目录或文件。

#### 权限矩阵页

这是最能体现平台价值的页面。

- 行：用户或用户组。
- 列：仓库路径。
- 单元格：无权限、只读、读写。
- 点击单元格弹出权限编辑。
- 支持“查看最终权限”和“查看配置来源”。
- 保存前弹出 authz diff。

#### 权限模拟页

输入：

- 用户。
- 仓库。
- 路径。

输出：

- 最终权限：无、读、读写。
- 命中的规则。
- 继承路径。
- 所属用户组。
- 可能冲突。

### 9.4 视觉建议

- 主色不要过度使用蓝紫渐变，后台系统以清爽、克制、可读为主。
- 使用明确的状态颜色：成功、警告、危险、禁用。
- 权限矩阵中用图标和短标签表示：无、R、RW。
- 高危操作使用二次确认和差异预览。
- 文件浏览支持代码字体、行号、复制路径、复制文件内容。

## 10. 安全设计

### 10.1 输入安全

- 仓库登记路径必须严格等于 `repo_root/repoKey`，只允许配置根目录的直属子目录。
- 仓库、备份、关键 SVN 目录和 Hook 目录拒绝符号链接，避免跟随到受管目录外。
- 备份恢复源必须来自 `repo_backup_dir` 的直属有效 hotcopy，不能提交任意本机路径。
- 禁止路径中出现目录跳转、控制字符或非法 UTF-8。
- 命令参数必须使用数组传入。
- 文件名、仓库名、组名、用户名设置明确规则。
- Hook 模板参数使用正向字符白名单；原始 Hook 编辑默认关闭且仅限超级管理员。

建议命名规则：

```text
username:   [a-zA-Z0-9._-]{2,64}
group_name: [a-zA-Z0-9._-]{2,64}
repo_key:   [a-zA-Z0-9._-]{2,100}
```

### 10.2 鉴权安全

- Session 与 CSRF 分别使用 256 位操作系统 CSPRNG 随机值。
- 平台 session 使用 `HttpOnly; SameSite=Strict; Secure` Cookie。
- 不接受 URL `?token=`，所有认证写请求都必须通过独立 CSRF 校验。
- 登录失败限流。
- API 采用逐接口、逐 HTTP 方法 RBAC 白名单，未知接口默认拒绝。
- 高危操作可要求再次输入密码。
- 普通用户采用 API 白名单，只允许个人信息、主动退出和仓库浏览，不能读取管理数据。
- 仓库浏览必须在服务端按用户、用户组和路径规则裁剪，不能把前端菜单隐藏当作权限控制。
- 会话使用可配置的滑动空闲超时，配置键为 `[security] session_timeout_minutes`，默认 120 分钟。
- 会话、CSRF token 和最后活动时间只保存在当前进程内；服务重启后全部失效。
- 主动注销和超时必须同时删除服务端会话并清除浏览器 Cookie。
- 平台密码使用 PBKDF2-HMAC-SHA256；Apache 密码由官方 `htpasswd` 生成 bcrypt。
- 用户、权限预览、快照和审计 API 不返回密码哈希；完整迁移导出仅允许 `super` 通过 POST + CSRF 获取。

### 10.3 文件写入安全

- 所有配置写入先写临时文件。
- 临时文件 fsync 后再原子 rename。
- 替换前备份原文件。
- 替换后校验服务可用性。
- 失败时自动回滚。

### 10.4 最小权限

- 平台进程不使用 root 运行。
- 只对必要目录授予写权限。
- reload Apache 通过 sudoers 白名单。
- 不允许 UI 输入任意系统命令。

## 11. 配置文件设计

示例 `app.ini`：

```ini
[server]
host=127.0.0.1
port=8080

[database]
driver=sqlite
sqlite_path=/opt/liangliangsvn/data/liangliangsvn.db

[svn]
repo_root=/var/svn/repos
authz_path=/etc/subversion/liangliangsvn.authz
passwd_path=/etc/subversion/liangliangsvn.passwd
svnadmin_bin=/usr/bin/svnadmin
svnlook_bin=/usr/bin/svnlook
svn_bin=/usr/bin/svn
svnauthz_bin=/usr/bin/svnauthz
htpasswd_bin=/usr/bin/htpasswd
htpasswd_bcrypt_cost=12
public_base_url=https://svn.example.com/svn
repo_owner=apache
repo_group=apache
repo_chmod=ug+rwX,o-rwx
enable_authz_validate=1

[apache]
enable_reload=0
reload_bin=/usr/bin/systemctl
reload_args=reload apache2

[backup]
repo_backup_dir=/opt/liangliangsvn/backups

[security]
session_timeout_minutes=120
login_fail_limit=5
login_lock_minutes=10
cookie_secure=1
enable_raw_hook_editor=0
raw_hook_max_bytes=262144
```

## 12. Apache SVN 配置建议

示例：

```apache
<Location /svn>
  DAV svn
  SVNParentPath /var/svn/repos
  AuthType Basic
  AuthName "LiangliangSVN"
  AuthUserFile /etc/subversion/liangliangsvn.passwd
  AuthzSVNAccessFile /etc/subversion/liangliangsvn.authz
  Require valid-user
</Location>
```

如果需要匿名只读，可由平台系统配置控制，不建议管理员直接改 Apache 配置。

## 13. 开发阶段规划

### 13.1 第一期：最小可用版本

目标：替代 iF.SVNAdmin 的核心用户、组、权限管理，并提供基础仓库浏览。

范围：

- 登录和平台管理员。
- 用户管理。
- 用户组管理。
- 仓库登记和仓库信息读取。
- 权限规则维护。
- authz 生成、预览、应用、快照、回滚。
- passwd 生成。
- 基础仓库浏览：目录、文件、日志。
- 审计日志。
- Linux systemd 部署。

### 13.2 第二期：运维增强

范围：

- 仓库创建。
- 仓库备份和恢复。
- 任务中心。
- Hook 模板。
- 权限模拟。
- 服务检查。
- 仓库大小统计。

### 13.3 第三期：企业增强

范围：

- LDAP/AD。
- 邮件和 Webhook 通知。
- 多 SVN 节点管理。
- 企业数据库支持，PostgreSQL 作为未来版本单独设计。
- 更强的报表。
- 镜像仓库。
- 权限审批流程。

## 14. 推荐工程结构

```text
LiangliangSVN/
  backend/
    src/
      app.lpr
      core/
      http/
      modules/
        auth/
        users/
        groups/
        repos/
        permissions/
        audit/
        backup/
        system/
      infra/
        db/
        svn/
        command/
        config/
        logging/
    tests/
    liangliangsvn.lpi
  frontend/
    src/
      api/
      components/
      layouts/
      pages/
      stores/
      router/
    package.json
    vite.config.ts
  deploy/
    systemd/
    nginx/
    apache/
  docs/
```

## 15. 关键风险与应对

| 风险 | 说明 | 应对 |
| --- | --- | --- |
| authz 权限解释错误 | 可能导致越权或误拒绝 | 内置权限模拟、生成前校验、快照回滚 |
| 命令注入 | 用户输入进入系统命令 | TProcess 参数数组、命令白名单、路径净化 |
| 文件写坏导致 SVN 不可用 | authz/passwd 写入失败 | 临时文件、校验、原子替换、自动回滚 |
| 平台权限和 SVN 权限混淆 | 管理员误以为有平台权限就有仓库权限 | 两套权限模型明确分离 |
| 大仓库浏览性能差 | svnlook 输出量大 | 分页、大小限制、缓存、异步任务 |
| Hook 自定义带来系统风险 | Hook 可以执行任意脚本 | 模板化、角色限制、审计、禁用任意脚本 |
| Linux 发行版差异 | apache2/httpd 路径不同 | 安装向导检测命令和配置 |

## 16. 验收标准

第一期可按以下标准验收：

1. 管理员可以在 Web UI 中创建用户、修改密码、禁用用户。
2. 管理员可以创建用户组，并维护成员。
3. 管理员可以登记已有 SVN 仓库并读取最新版本号。
4. 管理员可以通过 UI 给用户或用户组配置仓库路径权限。
5. 保存权限前可以看到 authz diff。
6. 应用权限后，实际 SVN HTTP 访问结果与 UI 展示一致。
7. authz 修改失败时不会破坏旧配置。
8. 管理员可以回滚到上一版 authz。
9. 普通用户只能浏览自己有权限的仓库。
10. 所有用户、组、权限、仓库操作都有审计记录。

## 17. 个人建议

我建议 LiangliangSVN 的第一版不要贪大，先把“权限管理”做到非常可靠、直观、可解释。因为 SVN 管理平台最核心的痛点不是页面能不能列文件，而是管理员经常不敢改 `authz`，改完也不知道最终权限是否真的符合预期。

产品差异化重点可以放在三个地方：

1. 权限矩阵：让管理员像看 Excel 一样看 SVN 权限。
2. 权限模拟：输入用户和路径，明确告诉他最终是无权限、只读还是读写，以及原因。
3. 配置变更可回滚：每次保存都能看到 diff，失败不影响线上服务。

技术上建议采用“FPC 后端管理核心 + Vue 现代前端 + Linux 命令安全封装”的路线。这条路线既尊重你希望使用 FPC/Delphi 的方向，又不会牺牲 Web UI 的现代体验，也能充分复用 SVN 官方工具的稳定性。

## 18. 当前实施状态

### 18.1 v0.1.0 已完成

- FPC Web 服务端。
- 内置静态 Web UI。
- 用户、用户组、仓库登记。
- 权限规则维护。
- `authz/passwd` 预览和生成。
- 审计日志。
- Linux 编译和启停脚本。

### 18.2 v0.2.0 已完成

- 持久层迁移为 SQLite。
- 默认数据库文件为 `data/liangliangsvn.db`。
- 保留第一版 `data/store.json` 自动导入能力。
- 用户列表接口不再暴露密码哈希字段。
- 源码包解压目录固定为 `LiangliangSVN/`。

### 18.3 v0.3.0 已完成

- `authz/passwd` 临时文件、校验、原子替换和回滚。
- 可选 `svnauthz validate` 校验。
- 配置文件旧版本备份。
- 外部命令执行封装。

### 18.4 下一步重点

- HttpOnly Cookie + CSRF 会话安全。
- `svnlook` 仓库浏览：最新版本、目录树、文件内容、提交日志。

### 18.5 下一步重点

- Apache reload 可选执行。
- 仓库物理创建接口。
- `svnlook changed/diff`。
- 权限模拟 API 和 UI。

### 18.6 下一步重点

- `svnadmin hotcopy` 仓库备份。
- 备份列表和恢复到新仓库。
- 基础 Hook 模板：提交备注不能为空。

### 18.7 下一步重点

- Hook 模板扩展：文件大小限制、禁止扩展名、post-commit Webhook。
- 仓库浏览增强：大文件预览限制、二进制内容阻止预览、changed 结构化显示。
- 系统检查页。
- 企业数据库能力预研，当前交付仍以 SQLite 为主。

### 18.8 v0.8.0 已完成

- SQLite 持久层继续增强，并完成企业数据库方向预研。
- v0.11.0 起当前主线收敛为 SQLite-only，PostgreSQL 不再作为本轮全局目标。
- 登录失败限流持久化，达到阈值后短期锁定并返回 HTTP `429`。
- 权限矩阵 API：`GET /api/permissions/matrix`。
- 权限矩阵 UI：按用户/用户组与仓库路径交叉查看并快速更新 `none/r/rw`。
- 权限规则保存改为同格覆盖更新，避免重复规则影响 authz 输出。
### 18.9 v0.9.0 已完成
- 应用 `authz/passwd` 前展示与最近成功快照的 diff 预览。
- 预览接口返回新增、删除、变更行统计。
- 审计日志增强：记录客户端 IP 和 User-Agent。
- 权限规则新增、更新、删除记录变更前后 JSON。
- 系统检查增强：目录写权限和 Apache reload 配置就绪状态。

### 18.10 v0.10.0 已完成
- authz/passwd 快照列表、历史内容查看和回滚预览。
- 指定快照安全回滚，复用临时文件、校验、备份、替换流程。
- 迁移 JSON 导出，覆盖用户、用户组、仓库、权限、审计和快照。
- 迁移 JSON replace 导入，适合 SQLite 实例之间迁移或重建。
- Web UI 增加快照管理和迁移工具。

### 18.11 v0.11.0 已完成
- 当前源码主线收敛为 SQLite-only，移除 PostgreSQL 编译依赖。
- `svn_rule_snapshot` 结构化规则快照表。
- 结构化快照保存用户、用户组、仓库和权限规则。
- 结构化快照列表、查看、回滚预览和回滚 API。
- Web UI 增加结构化规则快照管理。
- 迁移 JSON 覆盖结构化规则快照。

### 18.12 v0.12.0 已完成
- 平台 RBAC 基础权限。
- 内置 `super/sysadmin/repo_admin/auditor/user` 五类角色。
- 登录和 `/api/me` 返回角色与权限能力位。
- 后端统一拦截写接口，审计员和普通用户默认只读。
- 超级管理员可修改用户平台角色。
- 系统管理员不能分配角色，避免自我提权。
- Web UI 按角色隐藏写操作入口。

### 18.13 v0.13.0 已完成
- Hook 管理页面。
- 展示每个仓库的 `pre-commit/post-commit` 文件状态。
- 支持查看 Hook 内容。
- 支持禁用 Hook，禁用时重命名为 `.disabled.时间戳` 备份。
- 支持重新应用已有 Hook 模板。
- Hook 操作写入审计日志。

### 18.14 v0.14.0 已完成
- 系统检查页摘要区。
- `svnadmin/svnlook/svnauthz/Apache reload` 命令版本探测。
- SQLite 数据库文件大小和修改时间检查。
- Apache reload sudo dry-run 命令建议。
- 汇总已登记仓库的 Hook 文件状态。
- 目录检查继续返回存在和写权限。

### 18.15 v0.15.0 已完成
- 权限规则质量检查 API：`GET /api/permissions/quality`。
- 检测无效仓库、无效用户、无效用户组、空主体、非法权限值和重复规则。
- 父子路径规则覆盖关系进入提示信息，方便管理员判断权限继承效果。
- 生成 `authz/passwd` 前阻断存在 error 的权限规则。
- 权限模拟结果返回命中规则链路：`matchedRules/matchedRuleId/explain`。
- Web UI 权限页新增质量检查面板，生成配置页同步展示阻断原因。

### 18.16 v0.16.0 已完成
- `build.sh` 支持依赖探测、可选 `--clean` 清理和编译产物校验。
- `start.sh` 支持 PID 复用保护、配置文件检查、启动后进程检查和可选 HTTP 健康检查。
- `stop.sh` 停止前确认 PID 属于当前服务，避免误杀其他进程。
- `restart.sh` 复用增强后的停止和启动逻辑。
- 新增 `docs/Linux部署运维手册.MD`。
- 新增 `docs/升级与备份说明.MD`。
- 新增 `docs/常见问题排查.MD`。
- 新增 `docs/源码包清理规则.MD`。

### 18.17 v1.0.0 最终验收已完成
- 全量 FPC 编译验证通过。
- `build.sh/start.sh/stop.sh/restart.sh` 静态语法检查通过。
- API 主流程验证通过：登录、用户、用户组、仓库、权限、质量检查、模拟、生成预览、应用生成、快照、矩阵、系统状态和迁移导出。
- Web UI 主流程验证通过：真实浏览器登录、权限页、生成配置页、系统页，无 console error 和 page error。
- 源码包根目录和清理规则验证通过。
- 最终验收总结：`docs/v1.0最终验收总结.MD`。
- 最终功能清单：`docs/v1.0功能清单.MD`。

### 18.18 v1.0.1 维护修复已完成
- 修复默认管理员显示名的历史 UTF-8 mojibake 显示问题。
- 前端增加常见 UTF-8 mojibake 显示修正。
- 新增 `install_svnauthz_latest.sh`，用于从 Apache Subversion 官方源码构建安装 `svnauthz`。

### 18.19 v1.0.2 维护修复已完成
- HTTP JSON body、JSON 响应、UTF-8 文件读写和外部命令输出统一按 UTF-8 标记，避免 Linux 非 UTF-8 locale 下中文保存为 `??`。
- SQLite 连接显式使用 UTF-8 字符集。
- `svnadmin/svnlook/svnauthz` 命令查找支持绝对路径和 PATH 命令名，系统检查与实际业务调用保持一致。
- 仓库创建支持填写服务器路径，目标仍限制在 `repo_root` 下。
- 仓库新增删除登记能力，仅删除平台记录和关联权限规则，不删除磁盘 SVN 仓库目录。
- Hook 新增删除能力，活动 Hook 重命名为 `.deleted.时间戳` 备份。
- 前端补充全局异步错误提示，避免按钮操作失败时表现为无响应。
- 维护总结：`docs/v1.0.2修复总结.MD`。

### 18.20 v1.0.3 维护修复已完成
- 前端提交 JSON 时将字符串包装为 UTF-8 Base64，后端在 `ParseBodyObject` 中统一还原，规避非 UTF-8 locale 在 HTTP 请求入口处损坏中文。
- 新增用户编辑和删除，删除用户时同步清理用户组成员关系、用户权限规则和登录失败记录。
- 新增用户组编辑和删除，删除用户组时同步清理成员关系和用户组权限规则。
- 新增仓库登记编辑，仓库删除登记继续只删除平台记录和关联权限规则，不删除磁盘 SVN 仓库目录。
- 页面、系统检查、`/api/health` 和 `/api/system/status` 显示版本号 `v1.0.3`。
- 前端静态资源引用增加版本参数，避免浏览器缓存旧脚本。
- 维护总结：`docs/v1.0.3修复总结.MD`。

### 18.21 v1.0.4 UI 交互优化已完成
- 用户、用户组、仓库新增入口改为工具栏按钮，表单在内部窗口中填写。
- 用户编辑、用户组编辑、仓库编辑改为内部窗口。
- 用户角色分配改为下拉列表，避免手工录入角色编码。
- 用户组成员维护改为用户列表多选，支持全选和清空。
- 用户组删除增加前后端校验，组下有成员时不允许删除。
- 仓库列表显示实体目录状态，已登记仓库可在列表操作中创建实体仓库。
- 仓库删除登记增加前后端保护，实体目录存在时不允许删除登记。
- 用户、用户组、仓库、权限规则、权限质量、权限矩阵、审计、备份、Hook 和快照列表接入分页，每页 50 行。
- 维护总结：`docs/v1.0.4开发总结.MD`。

### 18.22 v1.0.5 Hook 和权限交互优化已完成
- Hook 管理列表新增编辑入口，点击后在内部窗口中查看和修改 `pre-commit/post-commit` 内容。
- 新增 Hook 保存接口：`POST /api/repos/hooks/save`，保存后 Linux 环境自动恢复脚本可执行权限。
- Hook 页面移除底部常驻内容区，避免管理员不知道应先选中哪个 Hook。
- 权限页重做为“左侧仓库列表 + 右侧用户组/用户权限分配”工作台。
- 权限配置改为按钮选择：无权限、只读、读写，不再要求管理员手工录入 `none/r/rw`。
- 用户权限视图展示用户组继承权限提示，帮助管理员理解用户通过组获得访问能力的原因。
- 维护总结：`docs/v1.0.5开发总结.MD`。

### 18.23 v1.0.6 现有 SVN 接管导入已完成
- 新增接管导入页面，支持系统管理员扫描当前配置中的 `repo_root`、`authz_output_path` 和 `passwd_output_path`。
- 新增接管预览接口：`GET /api/takeover/preview`，返回仓库、passwd 用户、authz 用户组、权限规则和警告信息。
- 新增接管导入接口：`POST /api/takeover/import`，支持按选项导入仓库、用户、用户组和权限规则。
- 仓库扫描会识别包含 `format/db/conf` 的 SVN 仓库目录，适配 Apache `SVNParentPath /var/svn` 场景。
- passwd 导入保留原 Apache htpasswd 哈希，平台登录密码生成随机不可知值，后续由管理员在平台重置。
- authz 导入支持 `[groups]`、`[repo:/path]` 和 `[/path]` 全仓库 section；暂不导入嵌套组、alias 和反向主体。
- 接管导入只写 SQLite，不直接覆盖 Apache 正在使用的 `/etc/svn/authz` 和 `/etc/svn/passwd`。
- 默认 `repo_root` 调整为 `/var/svn`。
- 维护总结：`docs/v1.0.6开发总结.MD`。

### 18.24 v1.0.7 类 VisualSVN Web Interface 已完成
- 仓库浏览页面重做为“左侧仓库列表 + 右侧目录浏览工作区”。
- 新增可浏览仓库接口：`GET /api/repos/browser/repos`，按当前登录账号和结构化权限规则过滤。
- 新增修订信息接口：`GET /api/repos/browser/info`，返回作者、时间、提交说明和原始 info 输出。
- 新增原始文件接口：`GET /api/repos/browser/raw`，用于源码和文本文档查看。
- 目录接口改为返回当前目录直接子项，并在后端按权限裁剪未授权路径。
- 普通用户只显示命中 `r/rw` 的仓库和路径；对只有深层路径权限的用户保留父目录导航。
- Web UI 新增面包屑、父目录返回、文件/目录类型标识、文件预览、原始文件入口、版本变更和版本差异弹窗。
- 全仓库 `log/changed/diff` 对普通用户要求仓库根路径可读，降低未授权路径泄露风险。
- 维护总结：`docs/v1.0.7开发总结.MD`。

### 18.25 v1.0.8 仓库浏览体验增强已完成
- 新增路径历史接口：`GET /api/repos/browser/history`，返回版本、作者、时间、路径和提交说明。
- 新增仓库路径搜索接口：`GET /api/repos/browser/search`，按文件名或路径关键字递归搜索当前目录。
- 搜索结果继续按当前账号权限裁剪，普通用户不能通过搜索看到未授权路径。
- 仓库浏览工具栏新增搜索框、搜索按钮和路径历史按钮。
- 文件预览区新增历史按钮，方便查看当前文件变更轨迹。
- 搜索弹窗支持直接打开目录或预览文件。
- 历史弹窗支持跳转历史版本查看。
- 目录中存在 `README.md/README.txt/README` 时自动预览。
- 维护总结：`docs/v1.0.8开发总结.MD`。

### 18.26 v1.0.9 文件查看和差异增强已完成
- `GET /api/repos/browser/diff` 新增 `path` 参数，支持文件或目录级 diff 裁剪。
- 后端对 svnlook 全仓库 diff 进行段落过滤，只返回目标路径命中的 diff 内容。
- 文件预览区新增差异入口。
- 差异弹窗对新增、删除和 hunk 行做基础着色。
- 文件预览新增行号和轻量关键字高亮，提升源码阅读体验。
- 浏览器本地记录最近访问路径，支持一键返回目录或文件。
- 维护总结：`docs/v1.0.9开发总结.MD`。

### 18.27 v1.1.0 仓库浏览体验重构已完成
- 仓库浏览去掉外露 `HEAD` 输入框，改为 `最新 rX` 版本胶囊和版本菜单。
- 浏览、历史、提交详情、搜索结果和 Blame 改为页面内主视图。
- 新增提交详情聚合接口：`GET /api/repos/browser/commit`。
- 提交详情中的 changed 和 diff 第一版只显示当前路径授权范围内的内容。
- 新增文件 Blame 接口：`GET /api/repos/browser/blame`，通过官方 `svn` 客户端访问本机 `file://` 仓库。
- `GET /api/repos/browser/search` 支持 `type=content`，实现带扫描上限的内容全文搜索。
- 保留最近访问路径，并新增收藏路径，二者均保存到浏览器本地 `localStorage`。
- 系统检查新增 `svn` 客户端版本探测，便于部署排查 Blame 能力。
- 维护总结：`docs/v1.1.0开发总结.MD`。

### 18.28 v1.1.1 仓库浏览链接和编码修复已完成
- 新增 `public_base_url` 配置，用于生成 Apache `mod_dav_svn` 对外访问地址。
- 仓库浏览目录和文件视图新增打开、复制 SVN 地址能力。
- 原始文件下载响应增加 `Content-Disposition`，文件名使用 SVN 路径中的真实文件名。
- `svnlook cat` 文件内容读取改为保留原始字节，并在预览前自动识别 UTF-8、UTF-8 BOM 和 GBK。
- 文件预览返回 `encoding` 字段，前端显示当前识别编码。
- 维护总结：`docs/v1.1.1开发总结.MD`。

### 18.29 v1.1.2 原始文件下载和仓库权限修复已完成
- 原始文件下载 URL 调整为 `/api/repos/browser/raw/实际文件名?...`，避免浏览器默认使用 `raw` 作为保存名。
- 后端继续输出 `Content-Disposition`，作为真实文件名下载的兼容保障。
- 新增仓库创建后权限修正配置：`repo_owner/repo_group/repo_chmod`。
- 创建实体仓库后可自动执行 `chown -R owner:group 仓库路径` 和 `chmod -R ug+rwX,o-rwx 仓库路径`。
- 该能力用于适配 CentOS `apache`、Debian/Ubuntu `www-data` 等 Apache `mod_dav_svn` 运行用户。
- 默认配置留空不执行属主/权限修改，避免影响已有部署。
- 维护总结：`docs/v1.1.2开发总结.MD`。

### 18.30 v1.1.3 普通用户访问与会话控制已完成
- 普通用户可使用本地平台账号登录，登录后默认进入仓库浏览。
- 普通用户前端只保留仓库浏览导航，服务端 API 收敛为 `/api/me`、`/api/logout` 和 `/api/repos/browser/*`。
- 普通用户访问仓库、目录、文件、历史、搜索、提交详情、Blame 和 diff 时继续执行服务端 SVN 路径权限过滤。
- 新增 `session_timeout_minutes` 配置，使用进程单调时钟记录最后活动时间并执行滑动超时。
- 新增 `POST /api/logout`，销毁服务端会话、CSRF token、活动时间记录和浏览器 Cookie。
- 会话保持内存存储，服务重启后所有旧 Cookie 返回 HTTP `401`。
- 前端统一处理 HTTP `401` 并返回登录页，避免服务重启后停留在失效页面。
- 最近访问和收藏按账号使用独立 `localStorage` 键，避免同一浏览器切换账号时泄露路径名称。
- 仓库浏览工具栏改为可换行布局，普通用户移动端导航改为单列。
- 维护总结：`docs/v1.1.3开发总结.MD`。

### 18.31 v1.2.0 系统环境初始化已完成
- 空库首次启动生成 20 位安全随机超级管理员密码，`start.sh` 在启动终端显示一次后删除临时凭据文件。
- 新增超级管理员专属系统初始化页面和 `/api/initializer/*` API。
- 支持 Debian/Ubuntu、RHEL 系、openSUSE/SLES 安装脚本生成。
- 支持仅 SVN 工具、svnserve、Apache HTTP/HTTPS 三种部署模式。
- 支持自签名或已有证书、仓库根目录、初始仓库、服务账号、认证文件、防火墙和 SELinux。
- Windows 提供实验性的 PowerShell、Chocolatey 和 svnserve 服务方案。
- 安装脚本必须先生成和审阅，页面实际执行默认关闭。
- 后台安装任务一次只执行一个，页面轮询显示日志、退出码和最终状态。
- 安装成功后可备份并同步 `app.ini` 推荐配置。
- 维护总结：`docs/v1.2.0开发总结.MD`。

### 18.32 v1.2.1 Debian 12 编译工具链修复已完成
- 明确 Linux FPC 最终链接仍依赖 GNU `ld`、glibc CRT 对象和 GCC 运行时对象。
- `build.sh` 新增 `--install-deps`，支持 apt、dnf、yum 和 zypper。
- 编译前检查 `ld`、GCC、`crti.o/crtbegin.o/crtend.o/crtn.o` 和 SQLite 开发链接文件。
- 将 GCC 定位出的实际目录去重后作为 `-Fl` 参数传给 FPC，避免手工安装的 FPC 配置缺少当前 GCC 版本路径。
- 缺少依赖时提前停止并输出精确修复命令，避免在最终链接阶段只看到 FPC 底层错误。
- 维护总结：`docs/v1.2.1修复总结.MD`。

### 18.33 后续方向
- 当前 SQLite 单机主线规划已完成。
- PostgreSQL、LDAP/AD、多 SVN 节点、审批流和高级报表进入未来版本独立规划。

## 19. v1.2.0 系统初始化详细设计

### 19.1 目标和边界

系统初始化用于新服务器第一次部署 SVN 基础环境，覆盖“检测、选项、生成、审阅、执行、日志、配置同步”完整流程。

本版本边界：

- Linux 是稳定支持目标，Windows 标记为实验性。
- Linux Apache 模式与现有平台 `authz/passwd` 用户权限体系完整联动。
- Windows 不自动配置 Apache，避免依赖未经统一验证的第三方发行包目录和配置结构。
- svnserve 的明文 `password-db` 与 Apache htpasswd 哈希分开，不能混用。
- 不提供任意命令输入和包管理器强制取消。
- PostgreSQL 不进入本版本目标，继续使用本机 SQLite。

### 19.2 页面流程

```mermaid
flowchart LR
  A["检测环境"] --> B["选择平台与部署模式"]
  B --> C["填写受控参数"]
  C --> D["服务端生成脚本"]
  D --> E["管理员审阅脚本"]
  E --> F{"允许页面执行?"}
  F -- "否" --> G["复制脚本后人工执行"]
  F -- "是" --> H["输入 INSTALL 二次确认"]
  H --> I["后台启动安装任务"]
  I --> J["轮询状态与日志"]
  J --> K{"执行成功?"}
  K -- "否" --> L["保留日志并人工排查"]
  K -- "是" --> M["备份并同步 app.ini"]
```

页面固定为四个工作区：

1. 运行环境：操作系统、包管理器、系统权限、命令状态。
2. 安装方案：平台、部署模式、仓库、服务、证书和安全选项。
3. 脚本审阅：脚本路径、风险提示、完整内容和推荐配置。
4. 执行状态：任务状态、开始/结束时间、退出码、日志和配置同步。

### 19.3 支持矩阵

| 平台 | 包管理器 | SVN 工具 | svnserve | Apache HTTP/HTTPS |
| --- | --- | --- | --- | --- |
| Debian / Ubuntu | apt | 支持 | 支持 | 支持 `libapache2-mod-svn` |
| RHEL / CentOS / Rocky / Alma | dnf/yum | 支持 | 支持 | 支持 `httpd/mod_dav_svn` |
| openSUSE / SLES | zypper | 支持 | 支持 | 支持 `apache2-mod_dav_svn` |
| Windows | Chocolatey | 实验性 | 实验性 Windows 服务 | 本版不支持 |

Apache HTTPS 支持：

- 生成 RSA 3072 位自签名证书，包含主机名 SAN。
- 使用已有证书和私钥，脚本执行时检查文件存在性。
- HTTP 模式不写 TLS 指令。

### 19.4 后端模块

新增 `backend/src/u_initializer.pas`，由 `TSystemInitializer` 负责：

```text
DetectEnvironment       检测当前平台、权限、包管理器和命令
BuildPreview            校验参数、生成脚本并保存最新计划
StartInstall            校验计划和脚本一致性后非阻塞启动
GetStatus               返回状态、退出码和受限日志尾部
ApplyRecommendedConfig  备份 app.ini 并同步安装结果
```

任务状态机：

```text
idle -> running -> succeeded
                -> failed
```

同一进程一次只允许一个 `running` 任务。新预览只能在上一任务结束后生成。

### 19.5 API

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| GET | `/api/initializer/detect` | 检测环境和执行策略 |
| POST | `/api/initializer/preview` | 校验选项并生成脚本 |
| POST | `/api/initializer/execute` | 执行当前已审阅计划 |
| GET | `/api/initializer/status` | 获取任务状态和日志尾部 |
| POST | `/api/initializer/apply-config` | 安装成功后同步推荐配置 |

所有接口只允许 `super`。非法参数返回 HTTP `400`，执行策略禁止返回 `403`，任务或计划冲突返回 `409`。

### 19.6 安全设计

- 前端菜单隐藏不作为安全边界，`IsAllowedApi` 对 `/api/initializer/*` 统一要求 `super`。
- 部署模式、平台、协议和证书模式只能使用固定枚举。
- 路径、端口、主机名、仓库名和系统账号分别执行严格格式校验。
- 不接收附加参数、脚本片段、包名或任意命令。
- 预览后只允许执行最新 `planId`，磁盘脚本必须与内存中的已审阅内容逐字一致。
- Linux 页面执行要求服务进程 EUID 为 0；Windows 脚本执行前检查管理员令牌。
- `[initializer] enable_execute=0` 是默认值，关闭时仍可生成脚本。
- 安装日志最多向页面返回 `max_log_bytes` 指定的尾部内容，范围 64 KiB 到 8 MiB。
- 不提供强制终止按钮，避免破坏 apt/dnf/yum/zypper/rpm 状态。
- 脚本和日志保存在 `data/initializer/`，不进入源码交付包。

### 19.7 首次管理员凭据

- `conf/app.ini` 的 `admin_password` 默认留空。
- 只有 `sys_user` 表真正为空时才创建首个超级管理员。
- Linux 从 `/dev/urandom` 获取安全随机字节；Windows 使用 `BCryptGenRandom`。
- 使用拒绝采样从无歧义字符集中生成 20 位密码。
- SQLite 只保存平台密码哈希和 Apache 密码哈希，不保存初始明文。
- `start.sh` 设置一次性凭据文件环境变量，文件权限为 `0600`。
- 健康检查完成后，`start.sh` 把凭据显示到当前终端并删除文件。
- 直接运行二进制时才把凭据输出到当前控制台。
- 已有数据库重启不会再次生成或显示密码。
- 首次凭据遗失时，运维停止服务后使用 `--reset-admin-password` 离线恢复启用的 `super` 并生成新随机密码，命令不会启动 HTTP 服务。

### 19.8 推荐配置同步

安装成功后同步以下配置：

- `repo_root`
- `svn_bin/svnadmin_bin/svnlook_bin/svnauthz_bin`
- `authz_output_path/passwd_output_path`
- `public_base_url`
- `repo_owner/repo_group/repo_chmod`
- `enable_authz_validate`
- Apache reload 命令和服务名

写入前将旧 `app.ini` 备份到 `config_backup_dir`。写入后同步当前进程中的 `TAppConfig`，后续仓库创建和外链生成不必等待重启。

### 19.9 已知限制

- Linux 真实软件包名称和服务行为仍需在目标发行版的干净服务器执行最终验收。
- 自签名证书需要客户端人工信任，生产环境建议使用受信任 CA。
- svnserve 明文密码库不由当前 Apache 哈希用户管理模块维护。
- Windows Apache 自动配置、VisualSVN Server 集成和证书绑定不属于本版稳定范围。
- 服务重启后内存任务对象不会恢复，正在运行的系统脚本不被强制终止，日志文件仍会保留。

## 20. v1.2.1 Linux 编译依赖预检设计

### 20.1 问题背景

FPC 可以在缺少完整 C 开发工具链时完成 Pascal 单元编译，因此错误会延迟到最终链接阶段。全新 Debian 12 只安装精简 FPC 包时，典型错误包括：

```text
Warning: "crti.o" not found
Warning: "crtbegin.o" not found
Warning: "crtend.o" not found
Warning: "crtn.o" not found
Error: Util ld not found
```

这些文件的发行版归属并不相同：

| 依赖 | Debian/Ubuntu 主要软件包 | 用途 |
| --- | --- | --- |
| `ld` | `binutils` | 把 FPC 目标文件链接为 Linux ELF 可执行文件 |
| `crti.o/crtn.o` | `libc6-dev` | glibc 进程初始化和结束代码 |
| `crtbegin.o/crtend.o` | GCC / `build-essential` | GCC 运行时构造和析构边界 |
| `libsqlite3.so` | `libsqlite3-dev` | SQLite 开发链接文件 |

### 20.2 编译脚本行为

`build.sh` 支持三个可组合入口：

```text
bash build.sh                         只检查依赖并编译
bash build.sh --clean                 清理项目编译产物后编译
bash build.sh --clean --install-deps  显式安装依赖、清理并编译
```

不传 `--install-deps` 时不得调用系统包管理器。传入该参数后：

1. 识别 apt、dnf、yum 或 zypper。
2. 要求 root，非 root 时仅通过已安装的 sudo 执行包管理命令。
3. 安装 GCC、binutils、glibc 开发包、SQLite 开发/运行包、curl 和 CA 证书。
4. 回到统一预检流程，再执行 FPC 编译。

### 20.3 预检规则

- `command -v ld` 必须返回可执行路径。
- `command -v gcc` 必须返回可执行路径。
- `gcc -print-file-name=<对象名>` 必须返回存在的实际文件，不能只返回输入文件名。
- `gcc -print-file-name=libsqlite3.so` 必须返回存在的开发链接文件。
- CRT 和 SQLite 文件所在目录去重后以 `-Fl<目录>` 传给 FPC，不依赖硬编码 CPU 架构或 GCC 版本号。
- 任一检查失败时在调用 FPC 编译项目前停止，并打印 Debian 12 修复命令和 `--install-deps` 入口。

该预检只验证构建所需文件是否存在，不修改 FPC 配置文件，也不假设固定的 CPU 架构或 `/usr/lib/x86_64-linux-gnu` 路径。

## 21. v1.2.2 安全加固详细设计

### 21.1 威胁模型与边界

本版本重点防止已登录低权限账号、恶意请求参数、历史危险数据库记录和本机符号链接造成越权、秘密泄露、目录逃逸或服务端命令执行。

安全边界分为四层：

1. 网络层：内置 HTTP 默认只绑定回环地址，由同机 HTTPS 反向代理对外服务。
2. 会话层：HttpOnly Cookie 保存 Session，独立 CSRF 保护所有认证写请求。
3. 授权层：逐接口、逐方法 RBAC 白名单；仓库浏览再执行路径级 authz。
4. 文件层：仓库和备份采用配置根目录直属子目录模型，并拒绝关键符号链接。

### 21.2 网络与会话

- 通过 `TBoundFPHTTPServer` 公开 FPC 3.2.2 受保护的 `Address`，激活服务前设置 `[server] host`。
- 默认 `host=127.0.0.1`；不把已废弃的 TLS `HostName` 误当监听地址。
- Session 和 CSRF 分别调用 Windows CNG 或 Linux `/dev/urandom` 生成 32 字节随机值。
- 只从 `LLSVN_SESSION` Cookie 读取会话，不接受 query token 或 Bearer 兼容旁路。
- Cookie 属性为 `HttpOnly; SameSite=Strict`，生产默认追加 `Secure`。
- API 返回 `Cache-Control: no-store`，通用响应增加 `nosniff`、`DENY` 和 `no-referrer`。
- FPC `CustomHeaders` 必须通过 `Values[Name]` 写入，避免形成空名称非法 HTTP 头。

### 21.3 密码与秘密

- 平台新密码格式为 `$llsvn2$210000$salt$digest`，算法为 PBKDF2-HMAC-SHA256。
- 历史 `$llsvn1$` 只用于一次兼容校验，登录成功立即升级。
- Apache 哈希调用 `htpasswd -niB -C 12`，明文密码经 stdin 输入，不进入命令行或审计日志。
- 历史 `{SHA}`、`$apr1$` 和禁用标记在掌握正确明文密码的登录/重置流程中升级。
- `/api/users` 只返回密码方案和是否需要重置，不返回平台或 Apache 哈希。
- passwd 预览、快照视图、回滚 diff 和审计 before/after JSON 均在服务端脱敏。
- 完整迁移数据仍需保留哈希用于灾备，但只能由 `super` 使用 POST + CSRF 导入导出。

### 21.4 仓库与备份路径

统一解析函数 `ResolveManagedChildDirectory(root, childName, requestedPath, mustExist)` 执行：

- `childName` 必须满足安全标识规则且不能为 `.`/`..`。
- 受管根目录不能直接配置为文件系统根目录。
- 候选路径必须严格等于 `root/childName`，并确认父目录等于 `root`，不用字符串前缀判断。
- 已存在目录项不能是符号链接，非目录占用和 broken symlink 也拒绝。
- 仓库新增、编辑、接管、旧 JSON 迁移、全量迁移和结构化快照回滚共用该校验。
- 启动时修复历史记录；无法安全规范化的记录清除危险路径并标记 `blocked`。
- 恢复源只能来自 `repo_backup_dir` 下页面列出的直属完整 hotcopy。
- 执行 `svnadmin` 前后复查仓库 `format/db/conf` 结构及关键符号链接。

### 21.5 Hook 执行边界

- 原始 Hook 读取和保存只允许 `super`，并由 `enable_raw_hook_editor=0` 默认关闭。
- Hook 名固定为 `pre-commit` 或 `post-commit`，`hooks` 目录和活动 Hook 文件不能是符号链接。
- 保存内容拒绝 NUL、空内容、非绝对路径 shebang、超长 shebang、超长单行和超限文件。
- 写入前统一 CRLF/CR 为 LF，Linux 写入后恢复可执行权限。
- 结构化模板可由仓库管理员使用，但每种参数都必须按业务类型解析。
- 禁止扩展名模板只接受 1 到 50 个白名单扩展名，杜绝 `$()`、反引号、变量、通配符和引号注入。
- Webhook 模板仍只允许 `super`，因为它具备主动访问服务端网络的能力。

### 21.6 RBAC 白名单

`IsAllowedApi` 默认返回拒绝，仅对明确路径、HTTP 方法和角色放行：

- `user`：个人信息、注销和仓库浏览。
- `auditor`：只读且脱敏的管理摘要、权限质量和审计。
- `repo_admin`：仓库、结构化权限和受约束 Hook 模板管理。
- `sysadmin`：用户组及常规系统管理，但不能分配角色、导出迁移秘密或编辑原始 Hook。
- `super`：系统初始化、角色分配、迁移和显式开启后的原始 Hook 编辑。

前端按钮隐藏只改善交互，不构成授权边界；每个请求都由服务端重新读取当前角色。

### 21.7 默认配置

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

系统初始化推荐配置与 `conf/app.ini` 使用同一组安全默认值。`build.sh --install-deps` 和初始化脚本会按发行版安装 `apache2-utils` 或 `httpd-tools`。

### 21.8 验证策略

- `security_crypto_test.pas`：PBKDF2 标准向量、强哈希校验、旧哈希迁移标记和 CSPRNG 唯一性。
- `security_path_hook_test.pas`：路径越界、根目录、符号链接、Hook shebang/NUL/大小/LF 及模板命令注入。
- `security_api_test.ps1`：实际 HTTP 监听、响应头、Cookie、URL token、CSRF、RBAC、脱敏、仓库路径和备份路径。
- Linux 目标机还需实跑符号链接分支、`bash build.sh --clean`、启停脚本和 `ss -lntp` 监听检查。

### 21.9 剩余风险

- 当前路径安全采用“检查后操作”，尚未使用 Linux `openat/O_NOFOLLOW` 完全消除本机高权限并发替换竞态。
- 内置 HTTP 不直接提供 TLS，生产必须通过可信 HTTPS 反向代理；跨机明文代理不在安全默认范围。
- `X-Forwarded-For` 默认按同机可信代理使用；未来版本应增加可信代理来源配置。
- 历史迁移文件和 SQLite 内仍包含密码哈希，必须按敏感备份管理并限制文件权限。
