# 安装与恢复

从 [hjs-music CLI 0.1.0](https://github.com/HouJia/ncmdump/releases/tag/music-cli-v0.1.0) 下载对应平台的压缩包和 `SHA256SUMS`。选择 `darwin-arm64`、`linux-arm64` 或 `linux-amd64`，核对该包的 SHA-256 后解压。

运行需要 Python 3.9 或更新版本、FFmpeg 和 FFprobe。Mac 上可使用 Homebrew 的 Python、FFmpeg，Linux 上可使用发行版包管理器的 `python3`、`ffmpeg` 软件包。平台压缩包自带 ncmdump 2.0.0 与 QQ 解包器，已存在的 Mac 应用包也可以提供这两个程序。 Go 只用于从源码构建。

```sh
# 在解压的发行目录中运行
bash install.sh
"$HOME/.local/bin/hjs-music" doctor
```

也可直接运行包内的 `bin/hjs-music`。安装程序只写入用户前缀，默认 `~/.local`。如果该前缀不在 PATH，助手可使用绝对路径。

将完整技能目录复制到助手的技能发现目录。技能本身不需要专属插件或运行服务。换机时重新安装对应平台的命令，再用 `doctor` 和一份普通样本核对输出。
