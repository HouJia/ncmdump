"""仅监听本机的音乐试听与导出工作台。"""

import argparse
import hashlib
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import math
from pathlib import Path
import re
import shutil
import signal
import subprocess
import tempfile
from threading import BoundedSemaphore, Lock
from urllib.parse import parse_qs, quote, urlsplit
from uuid import uuid4
import zipfile


UI = Path(__file__).with_name("index.html")
INPUTS = json.loads(Path(__file__).with_name("formats.json").read_text())
MAX_MUSIC = 512 * 1024 * 1024
MAX_COVER = 16 * 1024 * 1024
MEDIA_TYPES = {
    ".mp3": "audio/mpeg", ".flac": "audio/flac", ".ogg": "audio/ogg",
    ".m4a": "audio/mp4", ".mp4": "video/mp4",
}
COVER_EDITABLE = {".mp3", ".flac"}
IMAGE_TYPES = {"jpeg": ("image/jpeg", "mjpeg"), "png": ("image/png", "png")}


def command(*args):
    result = subprocess.run(args, capture_output=True, timeout=180, check=True)
    return result.stdout


def probe(path):
    return json.loads(command("ffprobe", "-v", "error", "-show_format", "-show_streams", "-of", "json", str(path)))


def audio_hash(path, codec):
    return command("ffmpeg", "-nostdin", "-v", "error", "-xerror", "-i", str(path),
                   "-map", "0:a:0", "-c:a", codec, "-f", "streamhash", "-")


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def music_file(directory):
    outputs = sorted(path for path in directory.iterdir() if path.suffix in COVER_EDITABLE)
    if len(outputs) != 1:
        raise ValueError("解包器未生成可播放的 MP3 或 FLAC。请确认输入格式。")
    return outputs[0]


def audio_streams(report):
    return [stream for stream in report["streams"] if stream["codec_type"] == "audio"]


def tags_of(report):
    # Vorbis and Opus carry comments on the audio stream. MP3 and FLAC
    # commonly expose them at the container level.
    first_audio = next(iter(audio_streams(report)), {})
    tags = {key.lower(): value for key, value in first_audio.get("tags", {}).items()}
    tags.update({key.lower(): value for key, value in report["format"].get("tags", {}).items()})
    return tags


def qq_output_extension(report):
    containers = set(report["format"]["format_name"].split(","))
    if "mov" in containers:
        has_video = any(stream["codec_type"] == "video" and not stream.get("disposition", {}).get("attached_pic")
                        for stream in report["streams"])
        return ".mp4" if has_video else ".m4a"
    for extension in (".mp3", ".flac", ".ogg"):
        if extension[1:] in containers:
            return extension
    raise ValueError("已识别 QQ 音乐封包，但其中的媒体格式暂不支持导出。")


def duration_of(report):
    try:
        seconds = float(report["format"].get("duration"))
    except (TypeError, ValueError):
        return None
    return seconds if math.isfinite(seconds) and seconds > 0 else None


def pictures_of(report):
    return [part for part in report["streams"] if part.get("disposition", {}).get("attached_pic")]


def picture_type(data):
    if data.startswith(b"\xff\xd8\xff"):
        return "jpeg"
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return "png"
    raise ValueError("封面只支持 JPEG 和 PNG。")


def name_only(value, fallback):
    name = re.sub(r'[\\/:*?"<>|\x00-\x1f]', "_", value).strip(" .")
    return name[:140] or fallback


def stage_cover(path, data):
    kind = picture_type(data)
    path.write_bytes(data)
    streams = probe(path).get("streams", [])
    if len(streams) != 1:
        raise ValueError("不能识别封面。")
    image = streams[0]
    if image.get("codec_name") != IMAGE_TYPES[kind][1] or not (
        0 < image.get("width", 0) * image.get("height", 0) <= 24_000_000
    ):
        raise ValueError("封面格式无效或图片过大。")
    command("ffmpeg", "-nostdin", "-v", "error", "-xerror", "-i", str(path), "-frames:v", "1", "-f", "null", "-")


def with_cover(input_path, picture, output):
    before = probe(input_path)
    additional_pictures = pictures_of(before)
    args = ["ffmpeg", "-nostdin", "-n", "-v", "error", "-i", str(input_path), "-i", str(picture),
            "-map", "0:a:0", "-map", "1:v:0"]
    for stream in additional_pictures:
        args += ["-map", f"0:{stream['index']}"]
    args += ["-map_metadata", "0", "-c", "copy", "-disposition:v:0", "attached_pic",
             "-metadata:s:v:0", "title=Front cover", "-metadata:s:v:0", "comment=Cover (front)"]
    if input_path.suffix == ".mp3":
        args += ["-id3v2_version", "3"]
    command(*args, str(output))
    after = probe(output)
    after_tags = tags_of(after)
    if any(after_tags.get(key) != val for key, val in tags_of(before).items() if key != "encoder"):
        raise ValueError("封面写入后有文字标签无法回读，已保留原成品。")
    expected_pictures = [picture.read_bytes()]
    for stream in additional_pictures:
        expected_pictures.append(read_picture(input_path, stream["index"]))
    actual_pictures = [read_picture(output, image["index"]) for image in pictures_of(after)]
    if actual_pictures != expected_pictures:
        raise ValueError("封面回读不一致，已保留原成品。")
    if any(audio_hash(input_path, codec) != audio_hash(output, codec) for codec in ("copy", "pcm_s32le")):
        raise ValueError("写封面后音频校验不一致，已保留原成品。")


def read_picture(media, stream):
    return command("ffmpeg", "-nostdin", "-v", "error", "-i", str(media),
                   "-map", f"0:{stream}", "-c:v", "copy", "-f", "image2pipe", "-")


class Workbench(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, port, engine, directory, qq_engine=None):
        self.engine = engine
        self.qq_engine = qq_engine
        self.directory = directory
        self.worker = BoundedSemaphore()
        self.preview_lock = Lock()
        super().__init__(("127.0.0.1", port), Handler)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def end_headers(self):
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Cache-Control", "no-store")
        super().end_headers()

    def json_response(self, status, body):
        data = json.dumps(body, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def safe_browser(self):
        allowed = {f"127.0.0.1:{self.server.server_port}", f"localhost:{self.server.server_port}"}
        host = self.headers.get("Host")
        origin = self.headers.get("Origin")
        return host in allowed and origin in (None, f"http://{host}")

    def request_size(self, maximum):
        try:
            size = int(self.headers.get("Content-Length", 0))
        except ValueError as error:
            raise ValueError("无效的文件长度。") from error
        if not 0 < size <= maximum:
            raise ValueError("文件为空或超过允许的大小。")
        return size

    def read_exact(self, size):
        data = self.rfile.read(size)
        if len(data) != size:
            raise ValueError("文件传输中断。")
        return data

    def receive_music(self, source, ncm):
        remaining = self.request_size(MAX_MUSIC)
        with source.open("wb") as target:
            magic = self.read_exact(min(8, remaining))
            if ncm and magic != b"CTENFDAM":
                raise ValueError("未识别 NCM 封包。")
            target.write(magic)
            remaining -= len(magic)
            while remaining:
                data = self.read_exact(min(remaining, 1024 * 1024))
                target.write(data)
                remaining -= len(data)

    def decode_qq(self, directory, source):
        decoded = directory / "decoded.bin"
        with decoded.open("wb") as target:
            result = subprocess.run([self.server.qq_engine, str(source)], stdout=target,
                                    stderr=subprocess.PIPE, timeout=180)
        if result.returncode:
            # The engine's diagnostics are static and never include a key.
            reason = result.stderr.decode("utf-8", "replace").splitlines()
            raise ValueError(reason[0] if reason else "QQ 音乐文件无法解包，请检查原文件。")
        try:
            report = probe(decoded)
        except subprocess.CalledProcessError as error:
            raise ValueError("无法识别解包后的 QQ 音乐。文件可能已损坏，或需要外部曲目密钥。") from error
        media = decoded.with_suffix(qq_output_extension(report))
        decoded.rename(media)
        return media, report

    def preview_file(self, directory, media):
        if media.suffix not in {".ogg", ".m4a", ".mp4"}:
            return media
        # The native player and browsers can share an AAC preview. Only the
        # preview is encoded. The export continues to use the decoded bytes.
        target = directory / "preview.m4a"
        with self.server.preview_lock:
            if not target.exists():
                with tempfile.TemporaryDirectory(dir=directory) as staging:
                    draft = Path(staging) / "preview.m4a"
                    command("ffmpeg", "-nostdin", "-v", "error", "-xerror", "-i", str(media),
                            "-map", "0:a:0", "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", str(draft))
                    draft.replace(target)
        return target

    def send_file(self, path, mime, download=None):
        size = path.stat().st_size
        start, end = 0, size - 1
        header = self.headers.get("Range")
        if header:
            match = re.fullmatch(r"bytes=(\d*)-(\d*)", header)
            if match and match[1]:
                start = int(match[1])
                end = min(int(match[2]), end) if match[2] else end
            elif match and match[2] and int(match[2]) > 0:
                start = max(0, size - int(match[2]))
            else:
                start = size
            if not 0 <= start <= end < size:
                self.send_response(HTTPStatus.REQUESTED_RANGE_NOT_SATISFIABLE)
                self.send_header("Content-Range", f"bytes */{size}")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
        self.send_response(HTTPStatus.PARTIAL_CONTENT if header else HTTPStatus.OK)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(end - start + 1))
        self.send_header("Accept-Ranges", "bytes")
        if download:
            self.send_header("Content-Disposition", f"attachment; filename*=UTF-8''{quote(download, safe='')}")
        if header:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        with path.open("rb") as handle:
            handle.seek(start)
            remaining = end - start + 1
            while remaining:
                block = handle.read(min(remaining, 1024 * 1024))
                if not block:
                    break
                self.wfile.write(block)
                remaining -= len(block)

    def get_job(self, identifier):
        if not re.fullmatch(r"[a-f0-9]{32}", identifier):
            raise FileNotFoundError
        directory = self.server.directory / identifier
        report = json.loads((directory / "report.json").read_text())
        return directory, report

    def do_GET(self):
        try:
            if not self.safe_browser():
                self.json_response(403, {"error": "工作台仅允许本机访问。"})
                return
            route = urlsplit(self.path).path.split("/")
            if route == ["", ""]:
                self.send_file(UI, "text/html; charset=utf-8")
            elif len(route) == 4 and route[1] == "tracks":
                directory, report = self.get_job(route[2])
                if route[3] == "audio":
                    media = self.preview_file(directory, directory / report["media"])
                    self.send_file(media, MEDIA_TYPES[media.suffix])
                elif route[3] == "cover":
                    cover = directory / "embedded-cover"
                    image_type = picture_type(cover.read_bytes())
                    self.send_file(cover, IMAGE_TYPES[image_type][0])
                elif route[3] == "export":
                    media = directory / "exports" / report["media"]
                    self.send_file(media, MEDIA_TYPES[media.suffix], report["output_name"])
                elif route[3] == "archive":
                    self.send_file(directory / "export.zip", "application/zip", report["output_name"] + ".zip")
                else:
                    self.json_response(404, {"error": "没有这个项目。"})
            else:
                self.json_response(404, {"error": "没有这个入口。"})
        except FileNotFoundError:
            self.json_response(404, {"error": "没有这个项目。"})
        except (BrokenPipeError, ConnectionResetError):
            pass
        except subprocess.SubprocessError:
            self.json_response(422, {"error": "无法生成试听音频，可以尝试直接导出媒体。"})

    def do_POST(self):
        if not self.safe_browser():
            self.json_response(403, {"error": "工作台仅允许本机访问。"})
            return
        if not self.server.worker.acquire(blocking=False):
            self.json_response(503, {"error": "工作进程正在处理另一首，请稍后重试。"})
            return
        try:
            route = urlsplit(self.path)
            if route.path == "/tracks":
                self.add_track(parse_qs(route.query).get("name", ["source.ncm"])[0])
            elif re.fullmatch(r"/tracks/[a-f0-9]{32}/export", route.path):
                self.export_track(route.path.split("/")[2], parse_qs(route.query))
            else:
                self.json_response(404, {"error": "没有这个入口。"})
        except FileNotFoundError:
            self.json_response(404, {"error": "没有这个项目。"})
        except ValueError as error:
            self.json_response(422, {"error": str(error)})
        except (OSError, subprocess.SubprocessError):
            self.json_response(422, {"error": "媒体处理或完整性检查失败，源文件保持不变。"})
        finally:
            self.server.worker.release()

    def add_track(self, supplied_name):
        filename = Path(supplied_name)
        extension = filename.suffix.lower().lstrip(".")
        only_name = name_only(filename.stem, "source") + filename.suffix
        ncm = extension in INPUTS["ncm"]
        if not ncm and extension not in INPUTS["qq"]:
            raise ValueError("当前支持网易云 NCM 与 QQ 音乐 QMC、MFLAC、MGG、MMP4、TKM。")
        if not ncm and not self.server.qq_engine:
            raise ValueError("当前工作台缺少 QQ 音乐解码器。请使用带解码器的应用包。")
        identifier = uuid4().hex
        directory = self.server.directory / identifier
        directory.mkdir()
        try:
            source = directory / ("source.ncm" if ncm else "source.qq")
            self.receive_music(source, ncm)
            if ncm:
                command(self.server.engine, "-o", str(directory), str(source))
                media = music_file(directory)
                result = probe(media)
            else:
                media, result = self.decode_qq(directory, source)
            audio = audio_streams(result)
            if not audio or (ncm and (len(audio) != 1 or audio[0]["codec_name"] != media.suffix[1:])):
                raise ValueError("没有找到可播放的音频轨道。")
            pictures = pictures_of(result)
            if pictures:
                if pictures[0]["codec_name"] in {"mjpeg", "png"}:
                    data = read_picture(media, pictures[0]["index"])
                else:
                    data = command("ffmpeg", "-nostdin", "-v", "error", "-i", str(media),
                                   "-map", f"0:{pictures[0]['index']}", "-frames:v", "1",
                                   "-c:v", "png", "-f", "image2pipe", "-")
                picture_type(data)
                (directory / "embedded-cover").write_bytes(data)
            report = {"id": identifier, "source_name": only_name, "source_file": source.name, "media": media.name,
                      "format": media.suffix[1:], "tags": tags_of(result), "media_sha256": sha256(media),
                      "source_sha256": sha256(source), "cover": bool(pictures),
                      "cover_editable": media.suffix in COVER_EDITABLE,
                      "sample_rate": audio[0].get("sample_rate"), "channels": audio[0]["channels"],
                      "duration": duration_of(result)}
            (directory / "report.json").write_text(json.dumps(report, ensure_ascii=False))
            self.json_response(201, report)
        except Exception:
            shutil.rmtree(directory)
            raise

    def export_track(self, identifier, query):
        directory, report = self.get_job(identifier)
        media = directory / report["media"]
        changed = query.get("cover", ["0"])[0] == "1"
        if changed and media.suffix not in COVER_EDITABLE:
            raise ValueError("这个输出格式可保留原标签与封面，暂不支持写入新封面。")
        stem = name_only(query.get("name", [Path(report["source_name"]).stem])[0], "audio")
        report["output_name"] = stem + media.suffix
        with tempfile.TemporaryDirectory(dir=directory) as staging_path:
            staging = Path(staging_path)
            output = staging / media.name
            if changed:
                picture = staging / "cover.img"
                stage_cover(picture, self.read_exact(self.request_size(MAX_COVER)))
                with_cover(media, picture, output)
            else:
                audio_hash(media, "pcm_s32le")
                if media.suffix == ".mp4":
                    command("ffmpeg", "-nostdin", "-v", "error", "-xerror", "-i", str(media),
                            "-map", "0:v", "-map", "0:a", "-f", "null", "-")
                shutil.copyfile(media, output)
            report["cover_pending"] = not report["cover"] and not changed
            report["output_sha256"] = sha256(output)
            report["archive_contains_original"] = True
            manifest = json.dumps(report, ensure_ascii=False)
            staged_zip = staging / "export.zip"
            with zipfile.ZipFile(staged_zip, "w") as archive:
                archive.write(output, "media/" + report["output_name"])
                archive.write(directory / report["source_file"], "original/" + report["source_name"])
                archive.writestr("manifest.json", manifest)
            exports = directory / "exports"
            exports.mkdir(exist_ok=True)
            output.replace(exports / media.name)
            staged_zip.replace(directory / "export.zip")
            (directory / "report.json").write_text(manifest)
        self.json_response(200, report)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--engine", required=True, help="已核验的 ncmdump 可执行文件")
    parser.add_argument("--qq-engine", help="已构建的 qmc-decode 可执行文件")
    parser.add_argument("--port", default=8099, type=int)
    args = parser.parse_args()
    engine = shutil.which(args.engine)
    if not engine or not shutil.which("ffmpeg") or not shutil.which("ffprobe"):
        parser.error("需要 ncmdump、FFmpeg 和 FFprobe。")
    qq_engine = shutil.which(args.qq_engine) if args.qq_engine else None
    if args.qq_engine and not qq_engine:
        parser.error("无法找到 QQ 音乐解码器。")
    def stop(_signum, _frame):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, stop)
    with tempfile.TemporaryDirectory(prefix="ncm-workbench-") as directory:
        with Workbench(args.port, str(Path(engine).resolve()), Path(directory), qq_engine) as server:
            print(f"本机工作台 http://127.0.0.1:{server.server_port}", flush=True)
            try:
                server.serve_forever()
            except KeyboardInterrupt:
                pass


if __name__ == "__main__":
    main()
