# 前端性能与稳定性自查清单

接手一个新项目时，按这份清单逐项检查。每一项包含三部分：

- **查**：怎么确认现状
- **标准**：达到什么程度算合格
- **改**：不合格时的常见改法

不是每一项都适用所有项目，先跑「0. 先量基线」，再从收益最大的地方动手。

配套脚本：

- [`scripts/quick-audit.sh`](scripts/quick-audit.sh)：输入一个线上地址，检查协议、压缩、缓存头、安全头和首屏脚本数量
- [`scripts/bundle-stats.sh`](scripts/bundle-stats.sh)：输入构建产物目录，统计 JS 文件数、小文件数和体积排行

```bash
./scripts/quick-audit.sh https://example.com/
./scripts/bundle-stats.sh dist/assets
```

---

## 0. 先量基线

改之前先记下数字，改完用同样的条件再测，没有对比就说不清有没有用。

- [ ] **Network 面板测一次冷启动**
  - 查：DevTools → Network，勾选 Disable cache，节流选 Slow 4G，强制刷新。记下首屏请求数、JS 总大小、load 时间。
  - 技巧：在顶部总览图上从 0 拖选到红线（load 事件），列表就只剩首屏期间的请求。蓝线是 DOMContentLoaded。
- [ ] **打开关键列**
  - 查：在表头右键，勾选 Protocol、Priority、Initiator。
  - Initiator 是 HTML 文档本身的请求属于首屏；是某个 `.js` 发起的，说明要等那个 JS 执行后才开始下载。
- [ ] **Performance 面板录一次加载**
  - 查：看 LCP 出现的时间、主线程长任务（超过 50 ms 的红色三角）、水合或首次渲染的耗时。
- [ ] **Lighthouse 跑一遍**
  - 查：移动端模式下跑 Performance、Accessibility、Best Practices、SEO 四项，导出报告存档。
- [ ] **线上真实数据**
  - 查：有没有接 [web-vitals](https://github.com/GoogleChrome/web-vitals) 或其他 RUM 上报。实验室数据和真实用户的差别可能很大。
  - 标准（第 75 百分位）：LCP ≤ 2.5 s，INP ≤ 200 ms，CLS ≤ 0.1。

---

## 1. 网络与传输

- [ ] **HTTP 协议版本**
  - 查：Network 面板的 Protocol 列，或者 `curl -sI --http2 <地址> -o /dev/null -w '%{http_version}\n'`
  - 标准：HTML 和静态资源都走 `h2` 或 `h3`。
  - 改：在 CDN 或 nginx 上开启 HTTP/2。如果暂时开不了，就要控制首屏请求数（见第 2 节「合并碎包」）。HTTP/1.1 下同一个域名最多同时 6 个连接。
- [ ] **文本资源压缩**
  - 查：响应头里的 `content-encoding`。
  - 标准：HTML、JS、CSS、SVG、JSON 都有 `br` 或 `gzip`。
  - 改：服务器开启压缩；或者构建时预先生成 `.br` / `.gz`，由服务器按 `Accept-Encoding` 返回。
- [ ] **带 hash 的静态资源长缓存**
  - 查：JS、CSS 等文件名带内容 hash 的资源，看 `cache-control`。
  - 标准：`public, max-age=31536000, immutable`。
- [ ] **HTML 不长缓存**
  - 查：HTML 的 `cache-control`。
  - 标准：`no-cache`，或者很短的 max-age。HTML 一旦被长缓存，用户就拿不到新版本。
- [ ] **不带 hash 的资源缓存时间适中**
  - 查：字体、图标、`manifest.json` 等。
  - 标准：按更新频率设几小时到几十天；要更新时改文件名。
- [ ] **404 不被长缓存**
  - 查：请求一个不存在的 `/assets/xxx.js`，看 `cache-control`。
  - 标准：404 不带长缓存。滚动发版时，新 HTML 可能先于新文件到达某台机器，这个 404 被缓存一年的话，这批用户就永远加载不到这个文件。
- [ ] **发版保留旧资源**
  - 查：发版后，上一版的 `/assets` 文件还能不能访问。
  - 标准：至少保留一个发版周期。还开着旧页面的用户会去请求旧文件。
- [ ] **重定向链**
  - 查：`curl -sIL <地址>`，数一数有几次 3xx。
  - 标准：首页最多一次重定向（比如 http 跳 https）。
- [ ] **TTFB（首字节时间）**
  - 查：Network 面板里 HTML 请求的 Waiting (TTFB)。
  - 标准：≤ 800 ms。服务端渲染的页面重点看服务端取数是否串行、有没有走公网绕路。
- [ ] **第三方域名预连接**
  - 查：首屏一定会请求的第三方域名（CDN、接口、字体）。
  - 改：`<link rel="preconnect" href="https://...">`。只给首屏马上要用的 2-4 个域名加，加多了反而浪费连接。

---

## 2. JS 包体积与分包

- [ ] **首屏请求数**
  - 查：拖选 0 到 load 的区间，过滤器选 JS，数文件数。或者跑 `bundle-stats.sh` 看产物里有多少个小于 1 KB 的文件。
  - 标准：HTTP/1.1 下首屏 JS 控制在 10 个左右；HTTP/2 下可以放宽。
  - 改：把首屏必加载的模块合成 `vendor`（第三方库）和 `app`（业务代码）。Rollup 或旧版 Vite 用 `manualChunks`，Rolldown 用 `codeSplitting.groups` 加 `$initial` 标签。**只合首屏的代码**，懒加载部分保持按路由切分，否则用户直接打开某个页面时会顺带下载别的页面的代码。
- [ ] **大依赖**
  - 查：用打包可视化工具（如 `rollup-plugin-visualizer`、`webpack-bundle-analyzer`）生成依赖体积图。
  - 改：常见的大依赖有 `moment`、`lodash`（整包）、`crypto-js`（整包）、完整版视频播放器、图表库、富文本编辑器。改成按子模块引入、换轻量替代品，或者改成用到时才加载。
- [ ] **重复依赖**
  - 查：可视化图里同一个库出现多个版本，或者 `pnpm why <包名>` / `npm ls <包名>`。
  - 改：统一版本（`resolutions` / `overrides`）。
- [ ] **路由和重组件懒加载**
  - 查：首屏包里有没有弹窗、编辑器、播放器、非首页路由的代码。
  - 改：`lazy(() => import(...))` 或框架自带的路由懒加载。
- [ ] **Tree-shaking 生效**
  - 查：`package.json` 里有没有 `"sideEffects": false`（库或业务包）；是否用了 `import * as` 或 CommonJS 导致无法摇树。
  - 改：用 ESM 写法按名引入；在大的公共入口文件（barrel）里避免导出带副作用的模块。
- [ ] **目标浏览器和 polyfill**
  - 查：`browserslist` 配置；产物里有没有大量 `core-js`。
  - 改：按真实用户浏览器设置目标，不要默认兼容很老的浏览器。
- [ ] **第三方脚本**
  - 查：统计、埋点、客服、录屏、广告等脚本是在首屏加载还是延后加载；体积多大。
  - 改：等页面 load 完并且浏览器空闲（`requestIdleCallback`）再加载。录屏这类大功能考虑按比例采样。
- [ ] **体积预算**
  - 查：CI 里有没有包体积检查。
  - 改：用 `size-limit` 或者自己写脚本，在包体积超标时让 CI 失败。

---

## 3. 加载顺序与优先级

- [ ] **懒加载代码的瀑布**
  - 查：瀑布图里，懒加载的 JS 是不是要等主包执行完才开始下载。
  - 改：服务端渲染时，把首屏用到的懒加载模块写进 `<head>` 作为 `modulepreload` 或 `preload as=script`。注意优先级：预加载默认高优先级，可能排到主包前面反而拖慢首屏，需要时加 `fetchpriority="low"`。
- [ ] **LCP 元素优先**
  - 查：Performance 面板或 Lighthouse 标出的 LCP 元素是什么。
  - 改：LCP 图片加 `fetchpriority="high"`，**不要**加 `loading="lazy"`；如果它是 CSS 背景图，改成 `<img>` 或者 `<link rel="preload" as="image">`。
- [ ] **阻塞渲染的脚本和样式**
  - 查：`<head>` 里有没有不带 `defer` / `async` / `type="module"` 的 `<script>`。
  - 改：脚本加 `defer` 或改成 module；非关键 CSS 延后加载。
- [ ] **字体**
  - 查：首屏加载了几个字重、几个字体文件；文字有没有长时间不可见。
  - 标准：只预加载常规字重；`font-display: swap` 或 `optional`；中文字体做子集化或者用系统字体。
- [ ] **空闲预取**
  - 查：用户下一步很可能去的页面，代码有没有提前下载。
  - 改：首屏 load 完并且浏览器空闲后，预取导航入口页面的代码；鼠标悬停或按下链接时预取。用户开了省流量（`navigator.connection.saveData`）时跳过。

---

## 4. 图片与媒体

- [ ] **格式**
  - 标准：照片用 AVIF 或 WebP，图标用 SVG。
- [ ] **尺寸**
  - 查：图片实际像素是不是远大于显示尺寸。
  - 改：用 `srcset` 和 `sizes` 按屏幕提供不同尺寸；接入图片 CDN 的裁剪参数。
- [ ] **懒加载**
  - 标准：首屏以下的图片加 `loading="lazy"`，首屏图片不加。
- [ ] **预留尺寸**
  - 查：图片加载时页面有没有跳动（CLS）。
  - 改：写 `width` / `height`，或者用 CSS `aspect-ratio` 占位。
- [ ] **视频**
  - 查：首屏有没有自动下载视频。
  - 改：非首屏视频 `preload="none"` 并配 `poster`，空闲后再改成预加载。
- [ ] **大图解码**
  - 改：非关键图片加 `decoding="async"`；需要解密或处理的图片放到 Web Worker。

---

## 5. 渲染与运行时

- [ ] **首屏渲染方式**
  - 查：查看网页源代码，首屏内容是否已经在 HTML 里。
  - 标准：内容型页面用 SSR 或静态生成，避免先白屏再出内容。
- [ ] **长任务**
  - 查：Performance 面板里主线程超过 50 ms 的任务。
  - 改：拆分任务、延后非关键初始化、把重计算放到 Web Worker 或 WASM。
- [ ] **不必要的重渲染**
  - 查：React DevTools Profiler 录一次操作（点赞、切换标签、滚动），看哪些组件重复渲染。
  - 改：React Compiler、`memo`、拆分状态，避免整个列表随一项变化重渲染。
- [ ] **长列表**
  - 改：上百项的列表用虚拟滚动，或者给屏外内容加 `content-visibility: auto`。
- [ ] **高频事件**
  - 改：`scroll`、`resize`、拖动进度条等事件做节流；多次尺寸测量合并到一帧；滚动和触摸监听加 `{ passive: true }`。
- [ ] **动画**
  - 标准：只动 `transform` 和 `opacity`，不动 `width`、`top` 这类会触发重新布局的属性。
- [ ] **高频消息合批**
  - 改：聊天、行情、弹幕等推送消息先放进缓冲区，按帧或按固定间隔批量更新界面。

---

## 6. 数据请求

- [ ] **请求瀑布**
  - 查：瀑布图里接口是不是一个等一个串行发出的。
  - 改：首屏数据在服务端预取或者并行请求；路由级的数据在路由 loader 里提前请求，不要等组件挂载。
- [ ] **重复请求**
  - 查：同一个接口在一次页面加载里调了几次。
  - 改：用 React Query / SWR 这类库去重和缓存，设置合理的 `staleTime`。
- [ ] **重试策略**
  - 标准：只对网络失败、超时、5xx 重试，最多 1-2 次。4xx 和业务错误码重试结果也不会变，不要重试。
- [ ] **超时**
  - 标准：每个请求都有超时时间（`AbortSignal.timeout`），不会一直转圈。
- [ ] **加载态**
  - 标准：骨架屏的尺寸和布局与真实内容一致，加载完不跳动；加载失败有重试按钮。
- [ ] **乐观更新**
  - 改：点赞、关注、发消息、切换分类等操作先更新界面，失败再回滚。
- [ ] **分页预取**
  - 改：无限滚动在距离底部还有一段距离时就请求下一页。
- [ ] **接口数据校验**
  - 改：用 zod 等工具校验接口返回的数据；单个字段异常时局部降级，不让整个页面报错。

---

## 7. 稳定性与容错

- [ ] **发版后旧代码文件 404**
  - 查：开着旧页面时发版，再点一个懒加载的页面，看会不会报 `Failed to fetch dynamically imported module`。
  - 改：监听 `vite:preloadError`（webpack 是 `ChunkLoadError`），自动刷新一次拿新版本；用 sessionStorage 记录刷新时间，限制在一段时间内只刷一次，避免无限刷新。
- [ ] **错误隔离**
  - 查：一个区块报错会不会让整个页面白屏。
  - 改：按区块或路由包裹错误边界（Error Boundary），出错时只有这一块显示「加载失败，重试」。注意 `React.lazy` 会缓存失败的结果，代码文件加载失败时原地重试没用，要刷新整页。
- [ ] **网络状态**
  - 改：断网时显示提示条；切换页面时显示进度条。
- [ ] **白屏和错误监控**
  - 查：有没有接 Sentry 或类似工具；能不能按版本号定位问题。
  - 改：构建时把 commit id 和构建时间写进产物，上报时带上。
- [ ] **服务端渲染失败降级**
  - 查：服务端取数失败时，页面是整页报错还是只缺这一块。
  - 标准：服务端取数失败时降级到浏览器端再取，不让整页 500。

---

## 8. 布局稳定（CLS）与交互响应（INP）

- [ ] **CLS 来源**
  - 查：Performance 面板的 Layout Shifts 轨道。
  - 常见原因：图片或广告没预留尺寸、字体切换、异步插入的横幅、骨架屏和真实内容尺寸不一致。
- [ ] **INP 来源**
  - 查：DevTools 的 Performance 面板或 web-vitals 的 attribution 数据，找出响应最慢的交互。
  - 改：事件处理里先更新界面再做重活（`startTransition`、`scheduler.yield()`、`setTimeout` 拆分）。

---

## 9. 移动端

- [ ] **视口**
  - 标准：`<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">`
- [ ] **iOS 输入框放大**
  - 标准：输入框字号 ≥ 16px，否则 iOS 聚焦时会自动放大页面。
- [ ] **安全区**
  - 标准：顶栏、底栏用 `env(safe-area-inset-*)` 避开刘海和底部 Home 条。
- [ ] **视口高度**
  - 查：iOS Safari 里 `100vh` 被地址栏挡住。
  - 改：用 `100dvh` / `100svh`，或者用 JS 计算真实高度。
- [ ] **点击区域**
  - 标准：可点击区域至少 44×44 px。
- [ ] **省流量**
  - 改：检测到 `saveData` 时关闭预取、自动播放和高清图。

---

## 10. 安全响应头（顺带检查）

- [ ] `X-Content-Type-Options: nosniff`：防止上传的「图片」被浏览器当成脚本执行
- [ ] `Content-Security-Policy: frame-ancestors 'self'`（或 `X-Frame-Options: SAMEORIGIN`）：防止页面被别的网站嵌入做点击劫持
- [ ] `Referrer-Policy: strict-origin-when-cross-origin`
- [ ] `Strict-Transport-Security`：如果前面有 CDN，确认是哪一层下发的，避免重复
- [ ] 线上不公开 source map，或者只上传给错误监控平台
- [ ] 前端代码里没有写死的密钥；接口签名密钥通过环境变量在构建时注入

---

## 11. SEO 与可访问性基础

- [ ] 每个页面有独立的 `<title>` 和 `<meta name="description">`
- [ ] 分享卡片：`og:title`、`og:image`、`twitter:card`
- [ ] `<html lang="...">` 和页面语言一致
- [ ] `robots.txt` 和 `sitemap.xml`；测试环境禁止收录
- [ ] 图片有 `alt`；图标按钮有 `aria-label`
- [ ] 文字和背景对比度达标（Lighthouse 会检查）
- [ ] 键盘可以操作，焦点样式可见；弹窗打开时焦点进入弹窗，关闭时回到原位

---

## 12. 工程化

- [ ] CI 里跑代码检查、类型检查、单元测试和构建，失败就阻止合并
- [ ] CI 缓存依赖（pnpm store、node_modules），浅克隆仓库
- [ ] 锁定 Node 版本（`.nvmrc` + `engines`）
- [ ] 定期清理无用代码和依赖（如 [knip](https://knip.dev/)）
- [ ] 关键交互有 e2e 冒烟用例（如 Playwright）
- [ ] 非生产环境有调试面板和环境标识，避免把测试环境当成线上

---

## 优先级建议

时间有限时，按这个顺序做，前面几项通常收益最大、改动最小：

1. 开启 HTTP/2 和压缩、配好缓存头（只改服务器配置）
2. 去掉或延后加载大依赖和第三方脚本
3. 首屏碎包合并、懒加载代码预加载
4. LCP 图片优先级、字体策略
5. 发版 404 自动刷新、区块错误隔离
6. 接入线上性能监控，持续观察
