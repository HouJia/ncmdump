# 媒体导出工作台（本机预览版）

需要 Python 3、FFmpeg、FFprobe 和已核验的 ncmdump 2.0.0。本机服务只绑定回环地址，退出后清理导入的副本。Mac 原生界面使用 SwiftUI 和 AVKit。服务器负责流式接收、临时转换、标签与封面回读、范围读取和下载。音乐原件不被覆盖。

```sh
python3 workbench/server.py --engine /path/to/ncmdump --port 8099
bash workbench/macos/build.sh /path/to/ncmdump /tmp/MediaWorkbench.app
open /tmp/MediaWorkbench.app
```

macOS 本机构建需要 Swift、macOS SDK、Python 3 和 FFmpeg。构建签名供本机验证，应用内带上游 ncmdump 与其发布包附带的许可证。输出支持与源文件同目录和集中目录，同名时保留现有文件。选择或拖入 JPEG、PNG 封面后随所选条目导出。已导出媒体可另存原件归档，其中包含可播放文件、原始 NCM 和摘要清单。

启动后端、验证真实 MP3 和 FLAC 的范围读取和落盘，可运行原生包的烟测。目的地必须是已有的空目录。

```sh
mkdir /tmp/ncm-workbench-smoke
/tmp/MediaWorkbench.app/Contents/MacOS/MediaWorkbench --smoke \
  /tmp/ncm-workbench-smoke /path/to/first.ncm /path/to/second.ncm
```

本机预览版支持 NCM 内嵌的 MP3 和 FLAC。当前提供本地批量队列、文件与图片拖放、试听和批量导出，Web 里也可为成品补图。通用格式插件、配套服务认证、长期队列和安装包签名公证属于后续产品工作。
