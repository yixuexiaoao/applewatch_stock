# MarketWrist API v1 接口契约

本文档严格依据 [`Server/app/main.py`](../Server/app/main.py)、[`Server/app/models.py`](../Server/app/models.py)、[`Server/app/auth.py`](../Server/app/auth.py) 与 [`Server/app/storage.py`](../Server/app/storage.py) 编写，确保服务端与 Swift 客户端 [`ServerBridgeClient.swift`](../Apps/iOS/Services/ServerBridgeClient.swift) / `MarketWristServerQuoteProvider` 协议 100% 对齐。

---

## 1. 通用规范

- **Base URL**：生产环境通过 1Panel HTTPS 反代暴露（如 `https://your-domain.example.com`）；
- **时间与日期格式**：
  - 全部绝对时间字段使用 ISO 8601 UTC（如 `2026-12-07T14:30:00Z`）；
  - 交易所本地交易日 `tradeDate` 使用 `YYYY-MM-DD`；
- **鉴权方式**：`Authorization: Bearer <token>`
  - `MW_READ_TOKEN`：可访问所有只读 `/v1/*` GET 与 `POST /v1/quotes/batch`；调用 `PUT /v1/config` 返回 **`403 FORBIDDEN`**；
  - `MW_WRITE_TOKEN`：拥有只读与 `PUT /v1/config` 写入权限；
  - 未携带或无效 Token 返回 **`401 UNAUTHORIZED`**（仅当未配置任何 Token 且 `MW_ALLOW_UNAUTHENTICATED_DEV=true` 时允许本地免鉴权开发调试）；
- **限频与压缩**：
  - 默认每客户端（按 Token SHA-256 指纹分桶）每分钟 `120` 次请求（`MW_RATE_LIMIT_PER_MIN`）；超限返回 **`429 RATE_LIMITED`** 与 `Retry-After` 响应头；
  - 启用 `GZipMiddleware(minimum_size=500)`；每个响应均带 `X-Request-ID`；
- **统一错误体**（`ErrorResponse`）：
  ```json
  {
    "code": "CONFLICT",
    "message": "If-Match precondition failed or revision mismatch",
    "retryAfter": null,
    "requestId": "9f2a...",
    "currentRevision": 4,
    "currentETag": "\"cfg-v4-a1b2c3d4e5f67890\""
  }
  ```
  > 注：`currentRevision` 与 `currentETag` 仅在配置版本冲突（`409`）时返回。

---

## 2. 路由总览

| 方法 | 路径 | 权限 | 缓存 / 条件请求 | 说明 |
|---|---|---|---|---|
| `GET` | `/healthz` | 公开 | 无 | 服务存活、版本、`providerMode`、已加载日历数量（零敏感信息） |
| `GET` | `/v1/markets` | Read | 可选 `?at=<ISO8601>` | 返回五大市场当前/指定时刻状态评估 `MarketsResponse` |
| `GET` | `/v1/calendars/{market}` | Read | `ETag` / `If-None-Match` → `304`、`X-Calendar-SHA256` | 返回指定交易所日历；支持 `?from=YYYY-MM-DD&to=YYYY-MM-DD` 过滤例外 |
| `GET` | `/v1/instruments` | Read | `?q=&market=` | 检索授权证券目录（含 `venueMIC` 去歧义标识） |
| `POST` | `/v1/quotes/batch` | Read | `ETag` / `If-None-Match` → `304` | 批量获取标的快照（单批默认上限 `30` 个） |
| `GET` | `/v1/snapshot/widget` | Read | `ETag` / `If-None-Match` → `304` | 面向 Watch / Widget 的超轻量紧凑摘要（默认最多 10 个标的，< 64KB） |
| `GET` | `/v1/history/{instrument_id}` | Read | `?range=1d` | 日内曲线采样序列（注明采样时间、质量与延迟） |
| `GET` | `/v1/config` | Read | `ETag` / `If-None-Match` → `304`、`X-Config-Revision` | 拉取当前持久化 `UserConfig` |
| `PUT` | `/v1/config` | **Write** | `If-Match` / `revision` 乐观锁 → `409` | 更新 `UserConfig`；成功返回新 `ETag` 与递增后 `revision` |
| `GET` | `/v1/events/economic` | Read | `?market=&from=&to=` | 静态可审计宏观日程示例框架（附声明，无预测值） |

---

## 3. 核心接口契约细节

### 3.1 `GET /healthz`

无鉴权要求，供 1Panel Docker 健康检查与 iPhone 端一键连通性探测使用。

```json
{
  "status": "ok",
  "version": "1.0.0",
  "providerMode": "clock_only",
  "calendarsLoaded": 5
}
```

### 3.2 `GET /v1/markets?at=<ISO8601>`

返回五大交易所（`XSHG`, `XHKG`, `XNAS`, `XTKS`, `XKRX`）在 `evaluatedAt` 时刻的精确日程评估（`MarketEvaluation`）：
- `status`: `CLOSED_WEEKEND | CLOSED_HOLIDAY | CLOSED_OTHER | PRE_MARKET | OPENING_AUCTION | REGULAR_AM | LUNCH_BREAK | REGULAR_PM | REGULAR | CLOSING_AUCTION | AFTER_HOURS | OVERNIGHT | CLOSED | UNKNOWN`
- `currentSession` / `nextSession` / `daySessions`：包含 `randomCloseWindow`（港股 CAS `earliestEnd` / `latestEnd`）
- `nextRegularOpen`、`currentPhaseEnd`、`finalRegularClose`、`tradeDate`、`earlyClose`、`specialSchedule`、`specialReason`、`calendarStale`、`calendarExpiringSoon`、`coverageEnd`、`phaseProgress`

### 3.3 `GET /v1/calendars/{market}?from=YYYY-MM-DD&to=YYYY-MM-DD`

- 响应头附带 `ETag`、`X-Calendar-SHA256`、`Cache-Control: public, max-age=300`；
- 传入 `If-None-Match` 命中当前 `ETag` 时直接返回 `304 Not Modified`；
- 当指定 `from` / `to` 时，服务端对 `dailyOverrides` 按日期闭区间过滤；注意在客户端做整文件 SHA-256 替换验真时应不带日期过滤拉取完整日历 JSON。

### 3.4 `POST /v1/quotes/batch`

请求体（`instruments` 单批超过 `MW_MAX_BATCH_SIZE` 默认 30 个时返回 HTTP `400`）：

```json
{
  "instruments": ["XNAS:STOCK:AAPL", "XSHG:INDEX:000001", "XSHE:STOCK:000001"]
}
```

返回 `QuoteBatchResponse`：
- 当服务端处于 `clock_only` 模式时，返回 `"quotes": []` 并说明当前为纯时钟模式；
- 当上游返回无效价格（`NaN` / `<= 0`）、缺失时间戳、错币种或旧时间戳回包时，自动过滤不放行；若缓存存在旧有效快照且上游暂时受限/超时，按需降级为 `quality: "STALE"` 或自然闭市 `quality: "EOD"`；
- 支持 `changePercent` 相对 `previousRegularClose` 计算，同时在美股延长时段保留 `extendedPrice`、`extendedChange`、`extendedChangePercent` 与 `extendedBasisLabel`。

### 3.5 `GET /v1/snapshot/widget?markets=XNAS,XSHG&instruments=...`

专为 Apple Watch 表盘组件设计：
- 默认合并配置中前 5 个指数与前 5 只自选股（去重上限 10 个标的），省略冗长描述和日内点阵，实测载荷远低于 64KB；
- 同样支持 `ETag` / `304 Not Modified`。

### 3.6 `GET / PUT /v1/config`（版本并发控制）

1. 客户端先通过 `GET /v1/config` 获取当前 `UserConfig`、`ETag` 响应头与 `X-Config-Revision`；
2. 更新时在 `PUT /v1/config` 携带 `If-Match: "<etag>"`（与 Write Bearer Token）；
3. 若服务端当前版本与客户端提交的 `If-Match` 或 `body.revision` 不一致，服务端拒绝覆盖并返回 **HTTP `409 CONFLICT`** 及最新 `currentRevision` / `currentETag`；
4. 客户端收到 `409` 后拉取服务端最新配置，调用 Swift `ConfigMerger.merge(local:remote:)` 完成字段合并后重新提交。
