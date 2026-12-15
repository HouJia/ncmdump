"""Inspect, plan and export music using local decoders."""

import argparse
from collections import Counter
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unicodedata
import zipfile

from media_core import INPUTS, MediaError, decode, describe, input_kind, sha256, verify_media


VERSION = "0.1.0"
SCHEMA = 1
PROGRAMS = {"ncm": ("ncmdump", "HJS_MUSIC_NCMDUMP"), "qq": ("qmc-decode", "HJS_MUSIC_QMC")}


def emit(event, **fields):
    print(json.dumps({"schema": SCHEMA, "event": event, **fields}, ensure_ascii=False), flush=True)


def executable(name, override):
    if override is not None:
        return shutil.which(os.path.expanduser(override))
    root = Path(__file__).resolve().parent
    candidates = [root / "engines" / name, root / name]
    if sys.platform == "darwin":
        candidates.extend([
            Path("/Applications/音乐解密转换.app/Contents/Resources") / name,
            Path.home() / "Applications/音乐解密转换.app/Contents/Resources" / name,
        ])
    return next((str(path) for path in candidates if path.is_file() and os.access(path, os.X_OK)),
                shutil.which(name))


def engine_paths():
    if sys.platform == "darwin":
        os.environ["PATH"] = os.pathsep.join([os.environ.get("PATH", os.defpath), "/opt/homebrew/bin", "/usr/local/bin"])
    return {kind: executable(name, os.environ.get(variable)) for kind, (name, variable) in PROGRAMS.items()}


def errcode(error):
    if isinstance(error, MediaError):
        return error.code, str(error)
    if isinstance(error, subprocess.TimeoutExpired):
        return "timeout", "本机工作进程超时。可检查文件是否完整后单独重试。"
    if isinstance(error, subprocess.CalledProcessError):
        return "media_failed", "无法完成解包或完整性检查。请核对格式和源文件。"
    if isinstance(error, OSError):
        return "filesystem_error", error.strerror or str(error)
    if isinstance(error, RuntimeError):
        return "filesystem_error", str(error)
    return "invalid_plan", str(error)


def failure(source, error):
    code, message = errcode(error)
    return {"source": str(source), "status": "error", "code": code, "message": message}


def fingerprint(path):
    stat = path.stat()
    return stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns, stat.st_ctime_ns


def list_inputs(arguments, recursive):
    seen = set()
    ignored = 0
    entries = []

    def add(path, root):
        try:
            canonical = path.resolve(strict=True)
            if not canonical.is_file():
                raise MediaError("invalid_input", "只接受普通文件或目录。")
            if canonical not in seen:
                seen.add(canonical)
                entries.append((canonical, root, None))
        except (OSError, RuntimeError, MediaError) as error:
            entries.append((path, root, error))

    for value in arguments:
        path = Path(value).expanduser().absolute()
        if not path.is_dir():
            add(path, None)
            continue
        root = path.resolve()

        def onerror(error):
            entries.append((error.filename or root, root, error))

        for folder, dirs, files in os.walk(root, onerror=onerror):
            dirs[:] = sorted(name for name in dirs if recursive and not name.startswith(".")
                             and not (Path(folder) / name).is_symlink())
            for name in sorted(files):
                if name.startswith(".") or name.lower().endswith(".lrc"):
                    continue
                item = Path(folder) / name
                try:
                    input_kind(item)
                except MediaError:
                    ignored += 1
                    continue
                if item.is_symlink():
                    ignored += 1
                    continue
                add(item, root)
    return entries, ignored


def destinations(source, root, output_dir, keep_tree, extension, archive):
    parent = source.parent if output_dir is None else output_dir
    if keep_tree and root is not None:
        parent = parent / source.parent.relative_to(root)
    output = parent / source.with_suffix("." + extension).name
    return output, output.with_name(output.name + ".zip") if archive else None


@contextmanager
def processed(source, engines, expected=None):
    kind = input_kind(source)
    before = fingerprint(source)
    source_sha = sha256(source)
    if fingerprint(source) != before or (expected is not None and source_sha != expected):
        raise MediaError("source_changed", "源文件自检查后已变化，请重新生成计划。")
    with tempfile.TemporaryDirectory(prefix="hjs-music-") as temp:
        media, report = decode(source, Path(temp), kind, engines[kind])
        meta = describe(media, report)
        meta.update(source_sha256=source_sha, media_sha256=sha256(media),
                    source_size=before[2], input_format=kind)
        if fingerprint(source) != before:
            raise MediaError("source_changed", "处理期间源文件已变化，请重试。")
        yield media, meta, before


def targets_taken(*targets):
    return next((str(path) for path in targets if path is not None and os.path.lexists(path)), None)


def make_row(source, root, options, meta):
    output, archive = destinations(source, root, options["directory"], options["keep_tree"],
                                   meta["format"], options["archive"])
    clash = targets_taken(output, archive)
    row = {"source": str(source), "root": str(root) if root else None, "output": str(output),
           "archive": str(archive) if archive else None, "status": "ready", **meta}
    if clash:
        row.update(status="skipped", code="destination_exists", message=f"已保留同名文件：{clash}")
    return row


def temp_file(parent):
    return tempfile.NamedTemporaryFile(prefix=".hjs-music-", dir=parent, delete=False)


class PublishedFiles:
    """Link verified staging files into place without replacing an existing name."""
    def __init__(self):
        self.pending = []
        self.present = []

    def __enter__(self):
        return self

    def stage(self, target):
        with temp_file(target.parent) as handle:
            staging = Path(handle.name)
        self.pending.append((staging, target))
        return staging

    def commit(self):
        for staging, target in self.pending:
            try:
                os.link(staging, target)
            except FileExistsError as error:
                raise MediaError("destination_exists", f"已保留同名文件：{target}") from error
            self.present.append((staging, target))

    def __exit__(self, exc_type, *_):
        if exc_type:
            for staging, target in self.present:
                try:
                    if target.samefile(staging):
                        target.unlink()
                except FileNotFoundError:
                    pass
        for staging, _ in self.pending:
            staging.unlink(missing_ok=True)


def publish(source, media, row, before):
    output = Path(row["output"])
    archive = Path(row["archive"]) if row["archive"] else None
    # Refuse output directories redirected through a symlink after planning.
    if output.parent != output.parent.resolve():
        raise MediaError("destination_changed", "输出目录已被重定向，请重新生成计划。")
    verify_media(media)
    output.parent.mkdir(parents=True, exist_ok=True)
    with PublishedFiles() as outputs:
        staged = outputs.stage(output)
        shutil.copyfile(media, staged)
        if sha256(staged) != row["media_sha256"]:
            raise MediaError("integrity_failed", "成品字节校验失败，请检查目标存储。")
        if archive:
            with zipfile.ZipFile(outputs.stage(archive), "w") as content:
                content.write(source, f"original/{source.name}")
                content.write(staged, f"media/{output.name}")
                content.writestr("manifest.json", json.dumps(
                    {"schema": SCHEMA, **row, "status": "exported"}, ensure_ascii=False))
        if fingerprint(source) != before:
            raise MediaError("source_changed", "处理期间源文件已变化，请重试。")
        outputs.commit()
    return {**row, "status": "exported"}


def walk_items(entries, engines, action, options):
    for source, root, error in entries:
        try:
            if error is not None:
                raise error
            with processed(source, engines) as (media, meta, snapshot):
                if action == "inspect":
                    yield {"source": str(source), "status": "inspected", **meta}
                else:
                    row = make_row(source, root, options, meta)
                    if action == "export" and row["status"] == "ready":
                        row = publish(source, media, row, snapshot)
                    yield row
        except (MediaError, OSError, RuntimeError, subprocess.SubprocessError) as problem:
            yield failure(source, problem)


def integrity(payload):
    return hashlib.sha256(json.dumps(payload, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def create_plan(rows, options):
    def path_key(path):
        return unicodedata.normalize("NFC", path).casefold() if sys.platform == "darwin" else path

    def targets(row):
        return [path_key(name) for name in (row["output"], row["archive"]) if name]

    counts = Counter(target for row in rows if row["status"] == "ready" for target in targets(row))
    for row in rows:
        if row["status"] == "ready" and any(counts[name] > 1 for name in targets(row)):
            row.update(status="skipped", code="batch_conflict", message="批次内有同名目标，可使用 --keep-tree 后重试。")
    body = {"schema": SCHEMA, "directory": str(options["directory"]) if options["directory"] else None,
            "keep_tree": options["keep_tree"], "archive": options["archive"], "items": rows}
    return {**body, "plan_id": integrity(body)}


def save_plan(path, plan):
    path = path.expanduser().absolute()
    with PublishedFiles() as files:
        files.stage(path).write_text(json.dumps(plan, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        files.commit()


def read_plan(path):
    plan = json.loads(path.expanduser().read_text(encoding="utf-8"))
    if not isinstance(plan, dict):
        raise ValueError("计划格式无效，请重新生成。")
    plan_id = plan.pop("plan_id", None)
    if plan.get("schema") != SCHEMA or plan_id != integrity(plan) or not isinstance(plan.get("items"), list):
        raise ValueError("计划已变化或格式不兼容，请重新生成。")
    plan["directory"] = Path(plan["directory"]) if plan["directory"] else None
    return plan


def execute_plan(plan, engines):
    for original in plan["items"]:
        if original["status"] != "ready":
            yield original
            continue
        source = Path(original["source"])
        try:
            root = Path(original["root"]) if original["root"] else None
            if source != source.resolve(strict=True):
                raise MediaError("source_changed", "源文件路径已变化，请重新生成计划。")
            with processed(source, engines, expected=original["source_sha256"]) as (media, meta, before):
                row = make_row(source, root, plan, meta)
                if any(row[key] != original[key] for key in ("output", "archive", "format", "media_sha256")):
                    raise MediaError("plan_changed", "目标或媒体字节与预演不一致，请重新生成计划。")
                yield publish(source, media, row, before) if row["status"] == "ready" else row
        except (MediaError, OSError, RuntimeError, subprocess.SubprocessError) as error:
            yield failure(source, error)


def iterate_and_report(rows, ignored=0, *, allow_ready=False):
    counts = Counter()
    for row in rows:
        counts[row["status"]] += 1
        emit("item", **row)
    emit("summary", total=sum(counts.values()), ignored=ignored, counts=dict(counts))
    if not counts:
        return 1
    if counts["error"] or counts["skipped"]:
        return 1
    return 0 if allow_ready or counts["exported"] or counts["inspected"] else 1


def parser():
    cli = argparse.ArgumentParser(prog="hjs-music", description=__doc__)
    cli.add_argument("--version", action="version", version=f"hjs-music {VERSION}")
    sub = cli.add_subparsers(dest="action", required=True)
    sub.add_parser("formats", help="输出支持的输入和输出格式")
    sub.add_parser("doctor", help="检查本机解包器与验证工具")
    for action, help_text in (("inspect", "读取媒体和标签"), ("plan", "预演并检查批量冲突"),
                              ("export", "按原编码导出")):
        cmd = sub.add_parser(action, help=help_text)
        cmd.add_argument("paths", nargs="*" if action == "export" else "+", metavar="PATH")
        cmd.add_argument("--recursive", action="store_true", help="扫描子目录")
        if action != "inspect":
            target = cmd.add_mutually_exclusive_group()
            target.add_argument("--output-dir", type=Path, help="统一导出目录")
            target.add_argument("--same-dir", action="store_true", help="导出到源文件目录（默认）")
            cmd.add_argument("--keep-tree", action="store_true", help="保留输入目录下的相对结构")
            cmd.add_argument("--archive", action="store_true", help="另存源封包、成品与校验清单的 ZIP")
        if action == "plan":
            cmd.add_argument("--save-plan", type=Path, help="保存计划 JSON，仅写指定计划文件")
        if action == "export":
            cmd.add_argument("--plan", type=Path, help="执行保存的计划")
    return cli


def main():
    cli = parser()
    args = cli.parse_args()
    engines = engine_paths()
    if args.action == "formats":
        emit("formats", inputs=INPUTS, outputs=["mp3", "flac", "ogg", "m4a", "mp4"],
             qq_external_key=False)
        return 0
    tools = {name: shutil.which(name) for name in ("ffmpeg", "ffprobe")}
    if args.action == "doctor":
        emit("doctor", version=VERSION, platform=sys.platform, engines=engines, tools=tools,
             instructions="检查 PATH 或 HJS_MUSIC_NCMDUMP、HJS_MUSIC_QMC。")
        return 0 if all(engines.values()) and all(tools.values()) else 2
    if not all(tools.values()):
        emit("error", code="missing_dependency", message="需要本机 FFmpeg 和 FFprobe。运行 hjs-music doctor 检查。")
        return 2

    if args.action == "export" and args.plan is not None:
        if args.paths or args.output_dir or args.same_dir or args.archive or args.keep_tree or args.recursive:
            cli.error("--plan 不能与路径或输出选项同时使用")
        try:
            plan = read_plan(args.plan)
            return iterate_and_report(execute_plan(plan, engines))
        except (OSError, ValueError, TypeError, KeyError) as error:
            code, message = errcode(error)
            emit("error", code=code, message=message)
            return 2

    if not args.paths:
        cli.error("提供待处理路径或 --plan")
    options = {}
    if args.action in {"plan", "export"}:
        if args.keep_tree and args.output_dir is None:
            cli.error("--keep-tree 需要 --output-dir")
        directory = args.output_dir.expanduser().resolve() if args.output_dir is not None else None
        options = {"directory": directory, "keep_tree": args.keep_tree, "archive": args.archive}
    entries, ignored = list_inputs(args.paths, args.recursive)
    rows = walk_items(entries, engines, args.action, options)
    if args.action == "plan":
        plan = create_plan(list(rows), options)
        try:
            if args.save_plan is not None:
                save_plan(args.save_plan, plan)
        except (OSError, MediaError) as error:
            code, message = errcode(error)
            emit("error", code=code, message=message)
            return 2
        emit("plan", plan_id=plan["plan_id"], path=str(args.save_plan) if args.save_plan else None)
        return iterate_and_report(plan["items"], ignored, allow_ready=True)
    return iterate_and_report(rows, ignored)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        emit("error", code="interrupted", message="已停止。已成功导出的文件会保留。")
        sys.exit(130)
