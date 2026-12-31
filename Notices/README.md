# 来源与变更

本项目以 GNU GPL v3.0 发布，完整条款见 [LICENSE](../LICENSE)。

## douyin-tv

[Amor5207/douyin-tv](https://github.com/Amor5207/douyin-tv/tree/114544739c22e9cc65c5e86bf6c953e79e202362) 由原作者和贡献者维护。原项目采用 GPL-3.0。2026 年 12 月 26 日，DouyinRemoteTV 对下列 Java 模块做了部分移植，改用 Go 标准网络库及 Swift 设备存储。

| 原实现 | 当前实现 |
| --- | --- |
| DouyinApi、Http、CookieStore | native/api.go、native/routes.go、native/login.go、native/discovery.go |
| Abogus | native/web.go |
| Aweme | native/videos.go |

客户端不包含 Android UI、自动更新器和投屏服务。网页接口所用的固定客户端参数来自上游公开源码。用户登录会话仅在运行时获取。

## 构建与依赖

[guoapp-tvos](https://github.com/lukaschan/guoapp-tvos) 提供了 Go 核心与 tvOS 的架构参考。公开版的 Xcode 工程由 XcodeGen 生成，使用独立的构建脚本、Swift 桥接、分页和播放状态实现。

- [Go 运行时与标准库](go.txt)
- [emmansun/gmsm](gmsm.txt)
