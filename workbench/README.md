# 音乐解密转换（Mac 本机预览版）

Mac App 用 SwiftUI 和 AVKit，启动仅监听本机 `127.0.0.1` 的 Python 工作台。App 自带已核验的 ncmdump 2.0.0 和 QQ 解包器，运行时调用 Mac 本机的 Python 3、FFmpeg 与 FFprobe。导入、试听、封面预览与导出可以离线完成。工作台退出后清理临时副本，音乐原件留在原位置。

```sh
# 构建 QQ 解包器，并启动本机浏览器工作台
(cd workbench/qmc && go build -mod=readonly -o /tmp/qmc-decode .)
python3 workbench/server.py --engine /path/to/ncmdump --qq-engine /tmp/qmc-decode --port 8099
bash workbench/macos/build.sh /path/to/ncmdump /tmp/MediaWorkbench.app
open /tmp/MediaWorkbench.app
```

macOS 本机构建需要 Swift、macOS SDK、Go 1.23.3 或更新版本、Python 3 和 FFmpeg。构建签名供本机验证，应用内包含两套解包器及相应的许可证。输出支持与源文件同目录和集中目录，同名时保留现有文件。MP3 和 FLAC 可通过选择或拖入 JPEG、PNG 更换封面。成品可另存原件归档，其中包含可播放文件、原封包和摘要清单。

启动后端、验证真实 MP3 和 FLAC 的范围读取和落盘，可运行原生包的烟测。目的地必须是已有的空目录。

```sh
mkdir /tmp/ncm-workbench-smoke
/tmp/MediaWorkbench.app/Contents/MacOS/MediaWorkbench --smoke \
  /tmp/ncm-workbench-smoke /path/to/first.ncm /path/to/second.ncm
```

空队列显示单一居中入口。选择或拖入文件夹会递归导入支持的文件，跳过隐藏文件和其他格式。Mac 队列展示封面、歌手、时长和状态标签，可全选、反选、移除和清空。单击行查看详情，双击行或点击行尾播放按钮试听。常驻底部播放条支持 0.5× 至 2×，鼠标悬停在进度条时以毫秒显示对应位置；切换详情或单项移出时继续试听。清空队列会停止试听并重置待选内容，已经启动的导出照常完成。本机 Web 工作台支持自动导出及为 MP3、FLAC 成品补图。通用格式插件、配套服务认证、长期队列和安装包签名公证属于后续产品工作。

右上角作者头像打开「关于」，采用 [书签同步](https://github.com/jacegarage/hjs-bookmark-sync) 的作者头像、署名、邮件和单色 GitHub 图形，源码入口指向本项目。头像和图形随包提供。

Mac 应用图标由 `workbench/macos/make-icon.swift` 绘制并随构建打包。

应用包使用 `CFBundleAlternateNames` 和 `MDItemKeywords` 声明网易云、NetEase、NCM、QQ 音乐和 qqmusic 等关联词。系统索引可用于找到应用，具体输入格式见现行支持矩阵。

在 Finder 中右键 NCM 或已识别的 QQ 音乐文件，选「打开方式 → 音乐解密转换」可导入队列。本应用声明为候选打开程序。系统已发送的文件在后端就绪后处理，重复文件按来源路径去重。

统一的 Mac／Linux 命令及结构化结果参见 [hjs-music CLI](cli/README.md)。配套 [音乐转换 Skill](../skills/hjs-music-convert-zh-cn/SKILL.md) 描述单首和批量任务流程。两者与桌面工作台共用本机解包和媒体校验。

## 输入格式与原编码导出

| 输入 | 当前处理范围 |
|---|---|
| 网易云 NCM | 内嵌 MP3 或 FLAC。 |
| QQ 音乐 QMC、MFLAC、MGG、MMP4、TKM | 旧静态掩码及自带曲目密钥的长度尾和 QTag。以实际内层媒体决定输出 MP3、FLAC、Ogg、M4A 或 MP4。文件后缀清单以 `formats.json` 为准。 |
| QQ 音乐 STag、musicex | 需要外部曲目密钥。详情显示具体原因，可先导出队列中其他曲目。 |

默认把 QQ 解包后的媒体字节直接写出，保留内嵌标签和封面。Ogg、M4A、MP4 的试听会另外生成临时 AAC 音频。含视频的 MP4 可导出在播放器中观看。对 Ogg、M4A、MP4 的封面可预览已有图片，写入替换图暂限 MP3 和 FLAC。想保存 QQ 封包尾部等容器信息时，使用「另存原件归档」。

QQ 预览版以固定版本上游向量和完整合成媒体验证。不同 QQ 客户端版本的真实样本待补。来源和构建见 [QQ 音乐解包器](qmc/README.md)。
