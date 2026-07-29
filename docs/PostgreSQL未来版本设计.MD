# PostgreSQL 未来版本设计

## 1. 定位

PostgreSQL 不再作为当前 SQLite 主线的完成目标。

未来版本中，PostgreSQL 适合面向以下场景：

- 多管理员并发较高。
- 审计日志和权限历史数据量较大。
- 需要统一数据库备份、监控和容灾。
- 企业已有 PostgreSQL 运维体系。

## 2. 当前主线处理方式

当前源码包只要求：

- FPC。
- SQLite3 开发/运行库。
- Subversion 命令行工具。

当前源码不依赖 `pqconnection`，避免 Linux 编译环境因为缺少 PostgreSQL FPC 单元而失败。

## 3. 未来版本建议目标

未来 PostgreSQL 版本建议单独完成：

- 数据库连接抽象层。
- SQLite/PostgreSQL SQL 方言适配。
- PostgreSQL 初始化 SQL。
- SQLite 到 PostgreSQL 迁移工具。
- PostgreSQL 连接探测和系统检查。
- Linux 实机部署文档。
- 压测和并发验证。

## 4. 迁移思路

建议未来版本保留当前迁移 JSON：

1. SQLite 环境导出迁移 JSON。
2. PostgreSQL 环境初始化空库。
3. 导入迁移 JSON。
4. 校验用户、组、仓库、权限规则、快照和审计数量。
5. 生成 authz/passwd 进行文本对比。

## 5. 风险点

- PostgreSQL 自增主键和 SQLite 不同，需要统一序列重置逻辑。
- `insert or ignore` 等 SQLite 语法不能直接复用。
- 大文本字段、时间格式和事务隔离要单独验证。
- Linux 发行版上 FPC PostgreSQL 单元包名不统一，部署文档需要按发行版拆分。

## 6. 建议版本

建议在 SQLite 主线 v1.0 稳定后，再以 v2.x 或企业增强版方式推进 PostgreSQL。
