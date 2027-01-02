// Sub-Store 脚本参数：name 为订阅/组合订阅名，type 默认为 collection（可传 subscription）
const { type = 'collection', name } = $arguments || {}

if (!name) {
    throw new Error('缺少脚本参数 name，请在脚本链接后追加 #name=订阅名')
}

// 解析 Mihomo YAML 模板内容；文件脚本场景通常来自 $content 或 $files[0]
const yaml = ProxyUtils.yaml.load($content ?? $files?.[0] ?? '') || {}

// 获取 Mihomo 格式的节点对象数组
const mihomoProxies = await produceArtifact({
    type,
    name,
    platform: 'mihomo',
    produceType: 'internal',
    produceOpts: {
        'include-unsupported-proxy': false,
    },
})

// 递归就地删除所有 _ 开头的 Sub-Store 内部字段与 null/undefined 空值字段
function stripPrivateFields(value) {
    if (!value || typeof value !== 'object') return
    if (Array.isArray(value)) {
        value.forEach(stripPrivateFields)
        return
    }
    for (const key of Object.keys(value)) {
        if (key.startsWith('_') || value[key] == null) {
            delete value[key]
        } else {
            stripPrivateFields(value[key])
        }
    }
}

for (const p of mihomoProxies) {
    stripPrivateFields(p)

    // 统一已有指纹及 REALITY 节点的 TLS 客户端指纹为 chrome
    if (p['client-fingerprint'] || p['reality-opts']?.['public-key']) {
        p['client-fingerprint'] = 'chrome'
    }

    if (p.type !== 'vless') continue

    const ds = p['xhttp-opts']?.['download-settings']
    if (ds && (ds['client-fingerprint'] || ds['reality-opts']?.['public-key'])) {
        ds['client-fingerprint'] = 'chrome'
    }

    // 为 VLESS REALITY 节点（含 xhttp 下行独立配置）开启 X25519MLKEM768
    for (const ro of [p['reality-opts'], ds?.['reality-opts']]) {
        if (ro?.['public-key'] && ro['support-x25519mlkem768'] == null) {
            ro['support-x25519mlkem768'] = true
        }
    }
}

// 将 Sub-Store 节点放在模板内置节点前面，保留模板中的直连等静态节点
yaml.proxies = [
    ...mihomoProxies,
    ...(Array.isArray(yaml.proxies) ? yaml.proxies : []),
]

// 输出最终 Mihomo YAML
$content = ProxyUtils.yaml.dump(yaml)
