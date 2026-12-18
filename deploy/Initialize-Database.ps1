# Requires Windows PowerShell 5.1 and the PostgreSQL command-line client.
[CmdletBinding()]
param(
    [string]$SitePath = $PSScriptRoot,
    [string]$PsqlPath
)

function Get-InventorySetting($Documents, [string]$Section, [string]$Name) {
    $value = $null
    foreach ($document in $Documents) {
        $sectionProperty = $document.PSObject.Properties[$Section]
        if ($null -ne $sectionProperty -and $null -ne $sectionProperty.Value) {
            $property = $sectionProperty.Value.PSObject.Properties[$Name]
            if ($null -ne $property) { $value = [string]$property.Value }
        }
    }
    $override = [Environment]::GetEnvironmentVariable($Section + '__' + $Name)
    if (-not [string]::IsNullOrEmpty($override)) { $value = $override }
    return $value
}

function Get-InventoryConnection([string]$ConnectionString) {
    $builder = New-Object System.Data.Common.DbConnectionStringBuilder
    try { $builder.set_ConnectionString($ConnectionString) }
    catch { throw '数据库连接字符串格式错误，请检查引号及分号；不要把真实密码发送给他人。' }
    $values = @{}
    foreach ($key in $builder.Keys) { $values[$key.ToLowerInvariant().Replace(' ', '')] = [string]$builder[$key] }
    $aliases = @{
        host = @('host', 'server'); port = @('port'); database = @('database', 'initialcatalog')
        username = @('username', 'userid', 'uid'); password = @('password', 'pwd')
        searchpath = @('searchpath'); sslmode = @('sslmode'); rootcertificate = @('rootcertificate')
    }
    $result = @{}
    foreach ($name in $aliases.Keys) {
        $result[$name] = ''
        foreach ($alias in $aliases[$name]) {
            if ($values.ContainsKey($alias)) { $result[$name] = $values[$alias]; break }
        }
    }
    if (-not $result.port) { $result.port = '5432' }
    if (-not $result.searchpath) { $result.searchpath = 'lite' }
    foreach ($name in @('host', 'database', 'username', 'password')) {
        if ([string]::IsNullOrWhiteSpace($result[$name]) -or $result[$name].StartsWith('REPLACE_', [StringComparison]::OrdinalIgnoreCase)) {
            throw "数据库连接缺少 $name，或者仍保留示例占位值。请先修改 appsettings.Production.json。"
        }
    }
    if ($result.database -in @('postgres', 'template0', 'template1')) { throw '请使用专用项目数据库 ls_inventory，不能在 PostgreSQL 系统数据库中初始化。' }
    if ($result.searchpath.Trim() -cne 'lite') { throw '本脚本用于 Search Path=lite 的部署，请核对连接配置。' }
    if ($result.host.Contains(',')) { throw '本脚本需要单个数据库地址，不支持多主机连接字符串。' }
    $portNumber = 0
    if (-not [int]::TryParse($result.port, [ref]$portNumber) -or $portNumber -lt 1 -or $portNumber -gt 65535) { throw '数据库端口无效。' }
    $sslModes = @{ '' = 'prefer'; disable = 'disable'; allow = 'allow'; prefer = 'prefer'; require = 'require'; verifyca = 'verify-ca'; verifyfull = 'verify-full' }
    $sslKey = $result.sslmode.ToLowerInvariant().Replace(' ', '').Replace('-', '')
    if (-not $sslModes.ContainsKey($sslKey)) { throw '无法识别数据库 SSL Mode 配置。' }
    $result.sslmode = $sslModes[$sslKey]
    return $result
}

function Find-InventoryPsql([string]$Path) {
    if ($Path) {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf) -or [IO.Path]::GetFileName($Path) -ine 'psql.exe') {
            throw '指定的 PsqlPath 不是有效的 psql.exe 文件。'
        }
        return (Get-Item -LiteralPath $Path).FullName
    }
    $command = Get-Command psql.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }
    $candidates = @()
    foreach ($base in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if (-not $base) { continue }
        $postgresRoot = Join-Path $base 'PostgreSQL'
        if (Test-Path -LiteralPath $postgresRoot) {
            $candidates += @(Get-ChildItem -LiteralPath $postgresRoot -Directory | ForEach-Object {
                $candidate = Join-Path $_.FullName 'bin\psql.exe'
                if (Test-Path -LiteralPath $candidate -PathType Leaf) { Get-Item -LiteralPath $candidate }
            })
        }
    }
    if ($candidates.Count -gt 0) { return ($candidates | Sort-Object LastWriteTime -Descending | Select-Object -First 1).FullName }
    $entered = Read-Host '未找到 PostgreSQL 客户端，请输入 psql.exe 的完整路径（例如 C:\Program Files\PostgreSQL\18\bin\psql.exe）'
    if ([string]::IsNullOrWhiteSpace($entered)) { throw '需要 PostgreSQL 安装程序中的 Command Line Tools。请安装后重新运行。' }
    return Find-InventoryPsql -Path $entered.Trim().Trim('"')
}

function Protect-InventoryOutput([string]$Text, [string[]]$Secrets) {
    foreach ($secret in $Secrets) {
        if (-not [string]::IsNullOrEmpty($secret)) { $Text = $Text.Replace($secret, '[已隐藏]') }
    }
    return $Text
}

function Invoke-InventoryProcess {
    param([string]$FilePath, [string]$Arguments, [string]$WorkingDirectory,
        [hashtable]$Environment, [string]$InputText = '', [int]$TimeoutSeconds = 90,
        [string[]]$Secrets = @(), [switch]$ClearPostgresEnvironment)
    $start = New-Object System.Diagnostics.ProcessStartInfo
    $start.FileName = $FilePath
    $start.Arguments = $Arguments
    $start.WorkingDirectory = $WorkingDirectory
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = New-Object System.Text.UTF8Encoding($false)
    $start.StandardErrorEncoding = New-Object System.Text.UTF8Encoding($false)
    if ($ClearPostgresEnvironment) {
        foreach ($key in @($start.EnvironmentVariables.Keys)) {
            if ($key.StartsWith('PG', [StringComparison]::OrdinalIgnoreCase)) { $start.EnvironmentVariables.Remove($key) }
        }
    }
    foreach ($key in $Environment.Keys) {
        if ($null -eq $Environment[$key]) { $start.EnvironmentVariables.Remove($key) }
        else { $start.EnvironmentVariables[$key] = [string]$Environment[$key] }
    }
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $start
    try {
        [void]$process.Start()
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if ($InputText) { $process.StandardInput.WriteLine($InputText) }
        $process.StandardInput.Close()
        if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
            $process.Kill()
            $process.WaitForExit()
            throw "执行超过 $TimeoutSeconds 秒，已停止本次操作。请检查数据库服务、连接地址及数据库锁占用；不要删除数据库后重试。"
        }
        return [pscustomobject]@{
            ExitCode = $process.ExitCode
            Output = Protect-InventoryOutput $stdoutTask.GetAwaiter().GetResult() $Secrets
            ErrorOutput = Protect-InventoryOutput $stderrTask.GetAwaiter().GetResult() $Secrets
        }
    } finally {
        foreach ($key in $Environment.Keys) { $start.EnvironmentVariables.Remove($key) }
        $process.Dispose()
    }
}

function Invoke-InventorySql([string]$Sql) {
    $result = Invoke-InventoryProcess -FilePath $script:inventoryPsql -Arguments '-X -w -q -A -t -v ON_ERROR_STOP=1 --file=-' `
        -WorkingDirectory $script:inventorySite -Environment $script:inventoryPgEnvironment -InputText $Sql `
        -Secrets $script:inventorySecrets -ClearPostgresEnvironment
    if ($result.ExitCode -ne 0) { throw ("数据库检查失败：`n" + $result.ErrorOutput + $result.Output) }
    return $result.Output.Trim()
}

function Read-InventoryInitialPassword {
    while ($true) {
        $first = $null; $second = $null; $plain = $null; $confirmation = $null
        try {
            $first = Read-Host '请设置至少 12 位的系统登录密码（输入不显示明文）' -AsSecureString
            if ($first.Length -lt 12) { Write-Host '密码不足 12 位，请重新输入。' -ForegroundColor Yellow; continue }
            $plain = [System.Net.NetworkCredential]::new('', $first).Password
            if ([string]::IsNullOrWhiteSpace($plain)) { Write-Host '密码不能全部为空格，请重新输入。' -ForegroundColor Yellow; continue }
            $second = Read-Host '请再次输入系统登录密码' -AsSecureString
            $confirmation = [System.Net.NetworkCredential]::new('', $second).Password
            if ($plain -cne $confirmation) { Write-Host '两次密码不一致，请重新输入。' -ForegroundColor Yellow; continue }
            return $plain
        } finally {
            if ($null -ne $first) { $first.Dispose() }
            if ($null -ne $second) { $second.Dispose() }
            $plain = $null; $confirmation = $null
        }
    }
}

function Invoke-InventoryDatabaseInitialization([string]$Directory, [string]$Psql) {
    $ErrorActionPreference = 'Stop'
    Set-StrictMode -Version Latest
    $script:inventorySecrets = @()
    $script:inventoryPgEnvironment = @{}
    $appEnvironment = @{}
    $password = $null
    try {
        $script:inventorySite = (Resolve-Path -LiteralPath $Directory).ProviderPath
        $executable = Join-Path $script:inventorySite 'Ls.Inventory.Api.exe'
        $configPath = Join-Path $script:inventorySite 'appsettings.Production.json'
        if (-not (Test-Path -LiteralPath $executable -PathType Leaf)) { throw '找不到 Ls.Inventory.Api.exe。请把两个初始化脚本放到发布程序同一目录，或使用 -SitePath 指定目录。' }
        if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) { throw '缺少 appsettings.Production.json。请从发布包复制配置示例、改名并填写数据库密码和 SigningKey；不要保留 .txt 后缀。' }
        Write-Host '[1/4] 检查生产配置……'
        $documents = @()
        foreach ($file in @((Join-Path $script:inventorySite 'appsettings.json'), $configPath)) {
            if (Test-Path -LiteralPath $file) {
                try { $documents += Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop }
                catch { throw ('配置文件不是有效的 JSON：' + [IO.Path]::GetFileName($file) + '。请检查逗号、双引号和反斜杠。') }
            }
        }
        $runtimeString = Get-InventorySetting $documents 'ConnectionStrings' 'Inventory'
        $migrationString = Get-InventorySetting $documents 'ConnectionStrings' 'InventoryMigration'
        if (-not $migrationString) { $migrationString = $runtimeString }
        $signingKey = Get-InventorySetting $documents 'Jwt' 'SigningKey'
        if ([string]::IsNullOrWhiteSpace($signingKey) -or [Text.Encoding]::UTF8.GetByteCount($signingKey) -lt 32 -or $signingKey.StartsWith('REPLACE_')) {
            throw 'Jwt:SigningKey 必须填写至少 32 字节的随机密钥，不能使用配置示例的占位值。'
        }
        $runtime = Get-InventoryConnection $runtimeString
        $migration = Get-InventoryConnection $migrationString
        foreach ($name in @('host', 'port', 'database')) {
            if ($runtime[$name] -cne $migration[$name]) { throw '运行连接和结构管理连接必须指向同一地址、端口及项目数据库。' }
        }
        $script:inventorySecrets = @($runtime.password, $migration.password, $signingKey)
        $script:inventoryPsql = Find-InventoryPsql $Psql
        $script:inventoryPgEnvironment = @{
            PGHOST = $migration.host; PGPORT = $migration.port; PGDATABASE = $migration.database
            PGUSER = $migration.username; PGPASSWORD = $migration.password; PGCONNECT_TIMEOUT = '10'
            PGCLIENTENCODING = 'UTF8'; PGSSLMODE = $migration.sslmode
            PGOPTIONS = '-c statement_timeout=60000 -c lock_timeout=10000'
        }
        if ($migration.rootcertificate) { $script:inventoryPgEnvironment.PGSSLROOTCERT = $migration.rootcertificate }
        $appEnvironment = @{
            ASPNETCORE_ENVIRONMENT = 'Production'; DOTNET_ENVIRONMENT = 'Production'
            ASPNETCORE_CONTENTROOT = $script:inventorySite; DOTNET_CONTENTROOT = $script:inventorySite
            ConnectionStrings__Inventory = $runtimeString; ConnectionStrings__InventoryMigration = $migrationString
            Jwt__SigningKey = $signingKey; DatabaseInitialization__Initialize = 'false'
            BootstrapAdmin__Password = $null
        }
        Write-Host ("[2/4] 检查数据库 {0}:{1}/{2}，请稍候……" -f $migration.host, $migration.port, $migration.database)
        $null = Invoke-InventorySql 'SELECT current_database();'
        $connectionCheck = Invoke-InventoryProcess -FilePath $executable -Arguments '--database-info' -WorkingDirectory $script:inventorySite -Environment $appEnvironment -Secrets $script:inventorySecrets
        if ($connectionCheck.ExitCode -ne 0) { throw ("程序连接数据库失败：`n" + $connectionCheck.ErrorOutput + $connectionCheck.Output) }
        $hasUsersTable = (Invoke-InventorySql "SELECT to_regclass('lite.users') IS NOT NULL;") -eq 't'
        if (-not $hasUsersTable) {
            $tableCount = [int](Invoke-InventorySql "SELECT count(*) FROM information_schema.tables WHERE table_type = 'BASE TABLE' AND table_schema NOT IN ('pg_catalog', 'information_schema') AND table_schema NOT LIKE 'pg_toast%';")
            if ($tableCount -gt 0) { throw '数据库已有表，但缺少 lite.users。可能不是本系统专用空库，或初始化不完整；已停止，请核实原有表，不要删除数据。' }
        }
        $hasAccount = $hasUsersTable -and ([int](Invoke-InventorySql 'SELECT count(*) FROM lite.users;') -gt 0)
        if ($hasAccount) {
            Write-Host '检测到已有账号：将保留原密码，只检查数据库结构。' -ForegroundColor Yellow
        } else {
            $password = Read-InventoryInitialPassword
            $script:inventorySecrets += $password
            $appEnvironment.BootstrapAdmin__Password = $password
        }
        Write-Host '[3/4] 准备 lite 数据结构空间（保留已有数据）……'
        $schemaResult = Invoke-InventorySql "CREATE SCHEMA IF NOT EXISTS lite; SELECT has_schema_privilege(current_user, 'lite', 'USAGE') AND has_schema_privilege(current_user, 'lite', 'CREATE');"
        if ($schemaResult -ne 't') { throw '数据库账号缺少 lite 的 USAGE 或 CREATE 权限，请使用结构管理连接初始化。' }
        Write-Host '[4/4] 初始化表和账号，请稍候……'
        $result = Invoke-InventoryProcess -FilePath $executable -Arguments '--initialize-database' -WorkingDirectory $script:inventorySite `
            -Environment $appEnvironment -Secrets $script:inventorySecrets -TimeoutSeconds 300
        if ($result.ExitCode -ne 0) { throw ("初始化失败，退出码：$($result.ExitCode)`n" + $result.ErrorOutput + $result.Output) }
        if ([int](Invoke-InventorySql 'SELECT count(*) FROM lite.users;') -lt 1) { throw '程序已退出，但未检测到账号，不能确认初始化成功。' }
        Write-Host ''
        Write-Host '初始化成功。数据库结构与账号已检查完成。' -ForegroundColor Green
        if ($hasAccount) { Write-Host '请使用原账号和原密码登录。此次操作未重置密码。' }
        else { Write-Host '登录用户名：admin；登录密码：你刚刚输入的密码。首次登录后按提示修改密码。' }
        Write-Host '可以继续启动 IIS 网站。本脚本已结束，不启动网站。'
    } finally {
        $appEnvironment.Clear()
        $script:inventoryPgEnvironment.Clear()
        $script:inventorySecrets = @()
        $password = $null
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    try {
        Invoke-InventoryDatabaseInitialization -Directory $SitePath -Psql $PsqlPath
        exit 0
    } catch {
        Write-Host ''
        Write-Host ('初始化未完成：' + $_.Exception.Message) -ForegroundColor Red
        Write-Host '请保留窗口中的报错。不要发送真实密码、SigningKey 或完整配置文件。'
        exit 1
    }
}
