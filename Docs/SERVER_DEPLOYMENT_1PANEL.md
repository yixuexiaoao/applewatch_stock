# 1Panel Docker Compose 部署与运维指南（模式 B）

模式 B 面向已经拥有 **1Panel** 服务器的用户：由服务端统一拉取外部行情 API、缓存日历与日内快照、并通过 **HTTPS 反向代理 + 读写双 Token** 为 iPhone、Apple Watch、Watch Widget 与 LiveContainer 提供低功耗、防限流的安全桥接服务。

> **状态说明**：服务端 Python 逻辑已通过 `pytest Server/tests -v` 全部 11 项集成测试（含 WAL 并发锁、鉴权隔离、限频与行情降级）；Docker Compose 容器构建与 1Panel OpenResty 线上联调需在目标 Linux 服务器上实际执行验证。

---

## 1. 服务架构与安全边界

- **运行时**：`python:3.12-slim` 非 root 用户（`marketwrist`, UID/GID `10001`）运行 `uvicorn app.main:app --host 0.0.0.0 --port 8080 --proxy-headers`；
- **存储引擎**：单机内置 SQLite（`PRAGMA journal_mode=WAL; synchronous=NORMAL; busy_timeout=5000;`），无需额外 Redis 即可满足单用户高频读与配置写入；
- **网络绑定**：默认绑定宿主机 `127.0.0.1:8080`，禁止直接暴露明文 HTTP 给公网，必须经过 1Panel OpenResty / Nginx HTTPS 反向代理；
- **凭证隔离**：
  - 第三方行情 API Key（`MW_TWELVEDATA_API_KEY` / `MW_FINNHUB_API_KEY`）**仅**保存在服务端 `Server/.env`；
  - Watch 与 Widget 仅配置 **Read Token (`MW_READ_TOKEN`)**，不可修改服务端全局配置；
  - iPhone 端配置管理可选填入 **Write Token (`MW_WRITE_TOKEN`)**；
  - `/healthz` 为公开存活探针，**不返回**任何路径、Token、API Key 或敏感环境值。

---

## 2. 部署步骤（1Panel 宿主机）

### 步骤 1：准备仓库与环境变量

将本项目克隆或同步至服务器（例如 `/opt/marketwrist`）：

```bash
cd /opt/marketwrist/Server
cp .env.example .env
chmod 600 .env
```

使用强随机生成器生成读写双 Token：

```bash
openssl rand -hex 32   # 填入 MW_READ_TOKEN
openssl rand -hex 32   # 填入 MW_WRITE_TOKEN（务必与 Read Token 不同）
```

编辑 `Server/.env` 核心项：

```env
MW_READ_TOKEN=replace-with-strong-read-token
MW_WRITE_TOKEN=replace-with-strong-write-token
MW_ALLOW_UNAUTHENTICATED_DEV=false

MW_BIND_HOST=127.0.0.1
MW_PORT=8080

# 可选模式：clock_only | demo_preview | twelvedata | finnhub
MW_PROVIDER_MODE=clock_only
MW_TWELVEDATA_API_KEY=
MW_FINNHUB_API_KEY=

MW_RATE_LIMIT_PER_MIN=120
MW_MAX_BATCH_SIZE=30
MW_QUOTE_CACHE_TTL_SECONDS=30
MW_HTTP_TIMEOUT_SECONDS=7.0
MW_LOG_LEVEL=INFO
```

### 步骤 2：启动 Docker Compose 编排

确保 `Resources/Calendars/`（挂载为容器只读 `/app/calendars:ro`）与 `Server/data` 目录存在并可写（注意容器内使用 UID `10001`）：

```bash
cd /opt/marketwrist/Server
mkdir -p data
chown -R 10001:10001 data

docker compose up -d --build
docker compose ps
```

本地验证存活探针与限权接口：

```bash
curl -s http://127.0.0.1:8080/healthz
# 预期输出：{"status":"ok","version":"1.0.0","providerMode":"clock_only","calendarsLoaded":5}

# 验证未携带 Token 访问 /v1/markets 被 401 拒绝：
curl -i http://127.0.0.1:8080/v1/markets
```

### 步骤 3：在 1Panel 配置 OpenResty HTTPS 反向代理

1. 打开 **1Panel → 网站 → 创建网站 → 反向代理**；
2. 绑定你的域名（例如 `marketwrist.example.com`），目标代理地址填 **`http://127.0.0.1:8080`**；
3. 在网站 **HTTPS** 页签申请并开启 Let's Encrypt TLS 证书，勾选 **强制 HTTPS**（客户端 Swift 应用严格遵守 ATS，不使用明文 HTTP）；
4. 检查反向代理配置，确保透传 `Authorization`、`If-None-Match`、`If-Match`、`X-Request-ID` 请求头且保留 `ETag`、`Retry-After` 响应头；
5. 在 iPhone 端 **设置 → 服务端地址** 输入 `https://marketwrist.example.com`，分别录入 `Server Read Token`（与可选 `Server Write Token`），点击 **测试服务连接 (/healthz)**。

---

## 3. 日历更新、备份与故障降级

### 更新年度交易日历

当 2027 交易所官方年历正式发布或有临时休市调整时，在仓库运行：

```bash
python Scripts/generate_calendars.py
python Scripts/validate_calendars.py --require-tzdata
```

由于 [`Server/docker-compose.yml`](../Server/docker-compose.yml) 将 `../Resources/Calendars` 以 `:ro` 挂载进 `/app/calendars`，更新 JSON 后执行：

```bash
docker compose restart marketwrist-server
```

客户端（iOS / Watch）在调用 **刷新日历** 或自动检查 `/v1/calendars/{market}` 时，会按 SHA-256 验真并原子替换本地缓存；若校验异常，自动保留内置或上一份有效日历。

### 数据备份

仅需定期备份 `Server/data/marketwrist.db`（建议先停止写入或使用 `sqlite3 marketwrist.db ".backup backup.db"` 进行在线热备）。

### 故障降级机制

| 故障场景 | 服务端与客户端实际表现 |
|---|---|
| 上游行情 API 返回 `429` 或超时 | 服务端保留并降级返回 SQLite 中最近有效快照并标注 `quality=STALE` / `EOD`；客户端退避等待，绝不把旧价标为实时 |
| `Server` 临时宕机或手机无网 | iOS 与 Apple Watch 自动切换到内置 `Resources/Calendars/` 与本地缓存快照，市场时钟与倒计时保持精确运行 |
| 读写 Token 轮换 | 更新 `Server/.env` 后执行 `docker compose up -d` 热重启；在客户端设置页重新录入新 Token 即可 |
