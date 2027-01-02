// Sub-Store 文件脚本：根据客户端 User-Agent 分流返回 Mihomo 文件或 V2Ray 订阅
const DEFAULT_MIHOMO_REGEX = 'mihomo|clash|flclash|stash|shadowrocket|rabbit|flowvy|murge|prizrak-box|koala-clash'

function readStringArg(value) {
    return typeof value === 'string' ? value.trim() : ''
}

const args = (typeof $arguments !== 'undefined' && $arguments) || {}
const mihomoFileName = readStringArg(args.mihomo)
const fallbackName = readStringArg(args.collection)
const fallbackType = readStringArg(args.type) || 'collection'
const fallbackPlatform = readStringArg(args.platform) || 'V2Ray'
const regexPattern = readStringArg(args.regex) || DEFAULT_MIHOMO_REGEX

if (!mihomoFileName || !fallbackName) {
    throw new Error('缺少脚本参数，请在脚本链接后追加 #mihomo=Mihomo文件名&collection=组合订阅名')
}

if (typeof $file !== 'undefined' && $file?.name && mihomoFileName === $file.name) {
    throw new Error(`参数 mihomo 不能指向当前文件自身（${mihomoFileName}），否则会导致循环调用`)
}

const mihomoRegex = new RegExp(regexPattern, 'i')

// Node.js 后端请求头位于 $options._req.headers，代理 App 运行时兼容 $request.headers
const req =
    (typeof $options !== 'undefined' && $options?._req) ||
    (typeof $request !== 'undefined' ? $request : null) ||
    {}
const headers = req.headers || {}
const uaKey = Object.keys(headers).find((key) => key.toLowerCase() === 'user-agent')
const ua = uaKey ? String(headers[uaKey] ?? '') : ''

const noCacheParam = req.query?.noCache
const noCache = noCacheParam === true || noCacheParam === 'true' || noCacheParam === '1'
const extraOpts = noCache ? { noCache: true } : {}

// 宽泛匹配 Mihomo 系 + Shadowrocket 返回指定文件，其余客户端返回目标平台订阅
if (mihomoRegex.test(ua)) {
    $content = await produceArtifact({
        type: 'file',
        name: mihomoFileName,
        ...extraOpts,
    })
} else {
    $content = await produceArtifact({
        type: fallbackType,
        name: fallbackName,
        platform: fallbackPlatform,
        ...extraOpts,
    })
}
