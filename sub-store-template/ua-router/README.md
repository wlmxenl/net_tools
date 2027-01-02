# Sub-Store UA 分流文件脚本

根据客户端请求的 `User-Agent`，自动分流返回指定的 Mihomo 配置文件或 V2Ray 订阅内容。

## 远程脚本链接

推送到 GitHub `main` 分支后，使用以下链接（按需替换参数值）：

```text
https://raw.githubusercontent.com/wlmxenl/net_tools/main/sub-store-template/ua-router/script.js#mihomo=你的Mihomo文件名&collection=你的组合订阅名
```

> 名称含中文或特殊字符（如 `&`、`=`、`#`、空格）时，建议先进行 URL 编码。

## 参数说明

通过脚本链接的 `#` 片段传入，多个参数用 `&` 分隔：

| 参数 | 必填 | 默认值 | 说明 |
| :--- | :--- | :--- | :--- |
| `mihomo` | 是 | - | 命中 UA 正则时返回的 Sub-Store 文件名（`type: 'file'`） |
| `collection` | 是 | - | 未命中正则时返回的组合订阅/订阅名 |
| `type` | 否 | `collection` | 未命中时的来源类型，支持 `collection` 或 `subscription` |
| `platform` | 否 | `V2Ray` | 未命中时的输出目标平台 |
| `regex` | 否 | 见下方默认正则 | 自定义 UA 匹配正则（固定忽略大小写 `i`） |

## 默认 UA 匹配正则

```regex
/(mihomo|clash|flclash|stash|shadowrocket|rabbit|flowvy|murge|prizrak-box|koala-clash)/i
```

## Sub-Store 配置步骤

1. 在 Sub-Store **文件** 页面点击新建。
2. **类型** 选择 `通用文件`，**来源** 选择 `本地`，**内容** 留空即可。
3. 可按需在文件设置中填写 **订阅流量信息链接**（用于透传 `subscription-userinfo` 响应头）。
4. 添加 **脚本操作**：模式选择 **链接**，填入上方带 `#` 参数的远程脚本链接。
5. 保存后，将生成的文件订阅链接填入客户端使用；`mihomo` 参数不可填写当前文件自身名称，以免循环调用。

## 运行环境说明

- 优先读取 `$options._req.headers`（Sub-Store Node.js / Docker 后端），找不到时回退到 `$request.headers`（Surge / Loon / Stash / Quantumult X），大小写不敏感。
- 使用文件脚本顶层 `$content = await produceArtifact(...)` 写法，避免 `operator` 返回裸字符串导致 Sub-Store 文件输出为空。
- 当请求查询参数包含 `noCache=true` 或 `noCache=1` 时，会自动向 `produceArtifact` 透传 `noCache: true`。
