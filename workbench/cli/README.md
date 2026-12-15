# hjs-music · 音乐解密转换 CLI 0.1.0

Mac Apple Silicon、Linux arm64 和 Linux x86-64 共用命令和 JSON Lines 结果。运行依赖 Python 3.9 或更新版本、FFmpeg、FFprobe。平台包自带两套解包器。

```sh
bash install.sh
hjs-music doctor
hjs-music formats
hjs-music inspect -- "/path/单首.ncm"
hjs-music export --same-dir -- "/path/单首.ncm"
hjs-music plan --recursive --output-dir "/path/成品" --keep-tree \
  --archive --save-plan "/path/私有计划.json" -- "/path/音乐目录"
hjs-music export --plan "/path/私有计划.json"
```

不安装也可用 `bin/hjs-music`。从源码直接运行使用 `workbench/cli/hjs-music`，优先查找包内解包器、Mac App 资源以及 PATH；可用 `HJS_MUSIC_NCMDUMP` 和 `HJS_MUSIC_QMC` 指定本机解包器。用 `workbench/cli/package.sh 平台 ncmdump目录 输出目录` 构建压缩包。构建需 Go 1.23.3 或更新版本及带许可证的 ncmdump 2.0.0 发布目录。

## 使用边界

- 目录默认只读第一层，`--recursive` 包含子目录。目录扫描忽略隐藏项、歌词、符号链接和无相应解包器的扩展名；`summary.ignored` 报告跳过的普通文件数。显式传入不支持的文件，会给出具体失败项。
- `--keep-tree` 要与 `--output-dir` 配合，保留各扫描根下的相对目录。预演检测批次内重复目标和已存在的目标。直接导出按参数顺序处理，先成功的文件占用目标名。
- 预演在临时目录识别真实媒体。指定 `--save-plan` 时只保存计划文件。执行时复核源文件、目标路径和解包后的摘要；已存在的成品不会覆盖。成品在通过完整解码及字节校验后写入，需要支持原子硬链接提交的目标文件系统，例如 APFS 和 ext4。
- 不重编码成品。已有内嵌标签、封面随原媒体保留。`--archive` 额外生成含原封包、可播成品和校验清单的 ZIP。
- QQ 支持旧静态与内嵌密钥变体；需要外部密钥的文件显示失败原因。支持确认以真实封包和输出媒体为准。

每行 JSON 含 `schema` 与 `event`。逐项包括 `status`、源、目标、格式、标签和哈希；失败或跳过具有 `code` 与 `message`。末行 `summary` 汇总。退出码 0 为全部所需结果完成，1 表示有跳过／失败或无可处理项，2 为参数／依赖／计划错误，130 为中断。预演可能返回 1，同时保存了部分可执行的计划。

完整 Skill 随包位于 `skills/hjs-music-convert-zh-cn/`。复制到助手的技能目录即可启用。
