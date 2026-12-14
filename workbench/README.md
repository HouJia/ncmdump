# 音乐解密转换（Mac 本机预览版）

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

本机预览版支持 NCM 内嵌的 MP3 和 FLAC。空队列显示单一居中入口。选择或拖入文件夹会递归导入其中的 NCM，忽略隐藏文件和其他格式。Mac 队列展示封面、歌手、时长和状态标签，可全选、反选、移除和清空。单击行查看详情，双击行或点击行尾播放按钮试听。常驻底部播放条支持 0.5× 至 2×，鼠标悬停在进度条时以毫秒显示对应位置；切换详情或单项移出时继续试听。清空队列会停止试听并重置待选内容，已经启动的导出照常完成。Web 也可为成品补图。通用格式插件、配套服务认证、长期队列和安装包签名公证属于后续产品工作。

右上角作者头像打开「关于」，采用 [书签同步](https://github.com/jacegarage/hjs-bookmark-sync) 的作者头像、署名、邮件和单色 GitHub 图形，源码入口指向本项目。头像和图形随包提供。

Mac 应用图标由 `workbench/macos/make-icon.swift` 绘制并随构建打包。

应用包使用 `CFBundleAlternateNames` 和 `MDItemKeywords` 声明网易云、NetEase、NCM、QQ 音乐和 qqmusic 等关联词。系统索引可用于找到应用，具体输入格式见现行支持矩阵。

在 Finder 中右键 NCM，选「打开方式 → 音乐解密转换」可导入队列。本应用声明为候选打开程序。系统已发送的文件在后端就绪后处理，重复文件按来源路径去重。
