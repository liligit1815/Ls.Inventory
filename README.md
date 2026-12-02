# LS进销存轻量版

面向个体商户和单店的库存管理工具。店主可以在同一张工作台上登记商品出入库，查看每日数量和当前结存，并在清点实物后确认盘库差异。

## 功能

| 模块 | 可以做什么 |
| --- | --- |
| 出入库工作台 | 按商品和日期查看每天的出库量、入库量和当前库存。支持按类目或多个商品筛选，查看最近 1～367 天。在商品行内即可录入数量，提交前可预览结存，库存不足时会阻止出库。 |
| 商品档案 | 维护商品编码、名称、类目、规格、单位、备注和启停用状态。修改前可对照新旧资料，保存后可按时间查看变更及当时的库存。 |
| Excel 导入 | 使用[商品及现有库存模板](商品信息及现有库存模板.xlsx)预览并导入商品、备注和期初库存。已有商品自动跳过，表内重复的新商品由操作者选择保留哪一行。 |
| 库存预警 | 为单个或多个商品设置预警数量。启用商品的库存低于阈值时，工作台会标记对应商品。 |
| 盘库 | 按账面库存生成盘点清单，跨页填写实盘数量，核对差异后更新库存，并保留盘库记录。 |
| 数据看板 | 按日期、类目和商品查询出入库趋势、库存状态和逐笔流水。同单位商品可汇总数量，不同单位按操作次数展示趋势。 |
| 账号与日志 | 提供登录、首次改密和退出功能。操作日志可查询操作人、时间、动作和来源地址。 |

## 开发

后端位于 `src/Ls.Inventory.Api`，使用 .NET 10、ASP.NET Core、EF Core 和 PostgreSQL。前端位于 `src/Ls.Inventory.Web`，使用 Vue 3、TypeScript、Vite、Element Plus 和 ECharts。

### 本地运行

安装 [global.json](global.json) 指定的兼容 .NET 10 SDK、Node.js 22.12 或更高版本和 PostgreSQL。在仓库根目录运行以下命令还原依赖。

```powershell
dotnet restore Ls.Inventory.slnx
npm ci --prefix src/Ls.Inventory.Web
```

创建开发数据库 `ls_inventory`，连接该库并创建 `lite` schema。以下示例使用本机 PostgreSQL 的 15432 端口，请替换为实际的端口、账号和密钥。开发账号需要有权在该 schema 中建表。

```powershell
dotnet user-secrets set 'ConnectionStrings:Inventory' 'Host=127.0.0.1;Port=15432;Database=ls_inventory;Username=postgres;Password=<开发库密码>;Search Path=lite' --project src/Ls.Inventory.Api
dotnet user-secrets set 'Jwt:SigningKey' '<至少32字节的随机密钥>' --project src/Ls.Inventory.Api
dotnet user-secrets set 'BootstrapAdmin:Password' '<至少12位的初始密码>' --project src/Ls.Inventory.Api
.\启动系统.cmd
```

开发脚本启动 API 和前端后会打开 `http://127.0.0.1:5173`。首次启动会初始化表结构，使用 `admin` 登录后按提示修改密码。运行 `停止系统.cmd` 可关闭开发服务。

### 测试与构建

以下命令在仓库根目录运行，分别执行前端测试、前端构建和后端冒烟测试。

```powershell
npm test --prefix src/Ls.Inventory.Web
npm run build --prefix src/Ls.Inventory.Web
dotnet test Ls.Inventory.slnx -c Release --filter FullyQualifiedName~ApplicationSmokeTests
```

完整后端测试位于 `tests/Ls.Inventory.IntegrationTests`。将 `LS_TEST_ADMIN_CONNECTION` 指向允许创建 schema 的专用测试库，再运行 `dotnet test Ls.Inventory.slnx -c Release`。集成测试会创建并清理独立的测试 schema。
