"""Shared local decoding and validation for the desktop, Web workbench and CLI."""

import hashlib
import json
import math
from pathlib import Path
import subprocess


INPUTS = json.loads(Path(__file__).with_name("formats.json").read_text(encoding="utf-8"))
COVER_EDITABLE = {".mp3", ".flac"}


class MediaError(ValueError):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


def input_kind(path):
    extension = path.suffix.lower().lstrip(".")
    for kind, extensions in INPUTS.items():
        if extension in extensions:
            return kind
    raise MediaError("unsupported_format", "当前支持网易云 NCM 与 QQ 音乐 QMC、MFLAC、MGG、MMP4、TKM。")


def command(*args):
    result = subprocess.run(args, capture_output=True, timeout=180, check=True)
    return result.stdout


def probe(path):
    return json.loads(command("ffprobe", "-v", "error", "-protocol_whitelist", "file,pipe", "-show_format", "-show_streams", "-of", "json", str(path)))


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


def decode_qq(directory, source, engine):
    decoded = directory / "decoded.bin"
    with decoded.open("wb") as target:
        result = subprocess.run([engine, str(source)], stdout=target,
                                stderr=subprocess.PIPE, timeout=180)
    if result.returncode:
        # The engine's diagnostics are static and never include a key.
        reason = result.stderr.decode("utf-8", "replace").splitlines()
        message = reason[0] if reason else "QQ 音乐文件无法解包，请检查原文件。"
        code = "requires_key" if "外部曲目密钥" in message else "decode_failed"
        raise MediaError(code, message)
    try:
        report = probe(decoded)
    except subprocess.CalledProcessError as error:
        raise MediaError("unknown_payload", "无法识别解包后的 QQ 音乐。文件可能已损坏，或需要外部曲目密钥。") from error
    media = decoded.with_suffix(qq_output_extension(report))
    decoded.rename(media)
    return media, report



def decode(source, directory, kind, engine):
    if not engine:
        hint = "ncmdump" if kind == "ncm" else "qmc-decode"
        raise MediaError("missing_engine", f"未找到 {hint}。请运行 hjs-music doctor 检查安装。")
    if kind == "qq":
        media, result = decode_qq(directory, source, engine)
    else:
        with source.open("rb") as handle:
            if handle.read(8) != b"CTENFDAM":
                raise MediaError("invalid_container", "未识别 NCM 封包。")
        command(engine, "-o", str(directory), str(source))
        media = music_file(directory)
        result = probe(media)

    audio = audio_streams(result)
    if not audio or (kind == "ncm" and (len(audio) != 1 or audio[0]["codec_name"] != media.suffix[1:])):
        raise MediaError("missing_audio", "没有找到可播放的音频轨道。")
    return media, result


def describe(media, result):
    audio = audio_streams(result)[0]
    return {
        "format": media.suffix[1:],
        "tags": tags_of(result),
        "cover": bool(pictures_of(result)),
        "cover_editable": media.suffix in COVER_EDITABLE,
        "sample_rate": audio.get("sample_rate"),
        "channels": audio["channels"],
        "duration": duration_of(result),
        "streams": [
            {"type": stream["codec_type"], "codec": stream.get("codec_name"),
             "attached_picture": bool(stream.get("disposition", {}).get("attached_pic"))}
            for stream in result["streams"]
        ],
    }


def verify_media(media):
    command("ffmpeg", "-nostdin", "-v", "error", "-xerror", "-protocol_whitelist", "file,pipe",
            "-i", str(media), "-map", "0:a", "-map", "0:V?", "-f", "null", "-")
