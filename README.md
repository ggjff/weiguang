# 简微（Weiguang）

原生 SwiftUI 微博客户端。最低 **iOS 18.4**，新 SDK（Xcode 26）构建，iOS 26+ 适配液态玻璃，无第三方依赖。原名微光，仓库名与 bundle id 不变。

更新与反馈：[Telegram 频道「叶子🍃」](https://t.me/shuyezit)

> 简微是独立开发的原生客户端，接口行为参考了开源项目 Cobo 文档化的 m.weibo.cn Web API；代码为 Swift 原生重写，未复制其 Kotlin 代码。

## 功能

- 登录：全屏 WKWebView 走 passport.weibo.cn 网页登录，抓取 SUB 等 Cookie 存入钥匙串；登录过期（HTTP 432 / ok:-100）提示重新登录
- 首页：推荐（containerid=102803）/ 关注（/feed/friends）双栏，下拉刷新、无限滚动、广告过滤（mark 含 WeiboAD 等）
- 微博卡片：头像/昵称/认证、时间来源、富文本（@提及、#话题#、链接可点）、转发嵌套、九宫格图片（全屏翻页 + 双指缩放）、视频封面点开 AVPlayer 播放、转发/评论/点赞
- 详情：全文（含长微博展开）、评论热度/时间双排序分页、评论点赞、回复评论、发评论、转发
- 发微博：文字 + 最多 9 图（PhotosPicker 选图，逐张 uploadPic 后发布）
- 主页：封面/头像/简介/关注·粉丝·微博数、用户时间线分页、关注/取消关注；关注/粉丝数可点进列表
- 通知：@我 / 评论 / 赞三类，点进微博详情或用户页
- 收藏：卡片与详情可收藏/取消收藏，「我」页有收藏列表分页
- 设置：正文字号、深色模式（跟随系统/浅色/深色）、图片质量（原图/大图/中图）、视频自动播放
- 搜索：热搜榜、搜微博、搜用户
- 深色模式与图标变体（白底默认 / 黑底深色 / 灰阶着色，由 `scripts/generate_icons.py` 以 `Resources/icon-source.png` 为源生成）

未包含：私信、超话、多账号、纯本地模式等进阶功能。

## 安装（SideStore / AltStore）

添加软件源：

```
https://raw.githubusercontent.com/ggjff/weiguang/main/apps.json
```

或到 Releases 下载未签名 `Weiguang.ipa` 自签安装。

## 构建

工程由 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 生成：

```bash
brew install xcodegen
xcodegen generate
open Weiguang.xcodeproj
```

GitHub Actions（macos-26 / macos-26-intel 双池 + Xcode 26）在 push 到 main 时自动归档未签名 IPA、发布 Release 并回写 `apps.json` 软件源。

## 防风控

- 请求指纹对齐 m.weibo.cn 网页版（移动 Safari UA、Referer、X-Requested-With、MWeibo-Pwa、X-XSRF-TOKEN）
- 限速与去重：API GET 起始间隔 ≥250ms，相同 URL 并发合并为一次请求；429/5xx/网络错误指数退避重试（仅 GET）
- Cookie 滚动：每次响应的 Set-Cookie 合并回本地会话并落盘钥匙串，避免登录态慢慢过期
- 验证码就地过：公开接口返回 ok:-100 且带 captcha 地址时，弹 WebView 当场验证，完成后自动重试
- 访客兜底：公开只读接口撞 HTTP 432 / ok:-100 时，改用访客身份（genvisitor2 领取，60 秒内只领一次）读取；关注流、私信、写操作等私密接口永不走访客
- 信息流快照：首页两栏第一页落盘缓存（按账号、7 天过期），冷启动先显示快照，30 分钟内不自动刷新

## 说明

- 数据接口为 m.weibo.cn 网页端 Cookie 会话，写操作带 `/api/config` 下发的 `st` 令牌。
- 登录状态仅保存在本机钥匙串，不上传任何服务器。
- 本项目与微博官方无关，仅供个人学习使用。

## 许可证

[GPL-3.0](LICENSE)

<!-- build retry 2026-12-14 -->

<!-- build retry 2026-12-15 -->

<!-- build retry 2026-12-15 01:05 runner not acquired -->

<!-- build retry 2026-12-15 morning -->
