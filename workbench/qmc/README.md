# QQ 音乐本地解包

`codec/` 的三种流算法与文件内密钥处理来自 [Unlock Music CLI v0.2.12](https://pkg.go.dev/unlock-music.dev/cli@v0.2.12/algo/qmc)。保留上游 MIT 许可。适配仅提取这四份源文件，修正长度检查和尾部填充逐字节校验。应用以固定版本的 Go `x/crypto/tea` 构建，打包时随附许可证。

`qmc-decode` 处理旧版静态掩码、带内嵌曲目密钥的长度尾和 QTag。只读取给定输入，流式写出未经重编码的原始媒体。调用者负责识别真实容器和验证成品。需要外部曲目密钥的 STag 和 musicex 文件会返回明确的提示。解包器独立运行，无需账号、远程接口或 QQ 客户端。
