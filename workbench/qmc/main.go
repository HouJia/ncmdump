// Decode a local QQ Music file using Unlock Music's streaming ciphers.
package main

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"os"

	"github.com/HouJia/ncmdump/workbench/qmc/codec"
)

const maxTrailer = 65535

type trailer struct {
	audioSize int64
	key       []byte
}

func mediaTrailer(source io.ReaderAt, size int64) (trailer, error) {
	if size < 8 {
		return trailer{}, errors.New("QQ 音乐文件太短，请检查原文件")
	}
	var end [8]byte
	if _, err := source.ReadAt(end[:], size-8); err != nil {
		return trailer{}, err
	}

	var length, markerSize int64
	switch string(end[4:]) {
	case "STag", "cex\x00":
		return trailer{}, errors.New("这个 QQ 音乐文件需要外部曲目密钥，当前版本无法打开")
	case "QTag":
		length = int64(binary.BigEndian.Uint32(end[:4]))
		markerSize = 8
	default:
		length = int64(binary.LittleEndian.Uint32(end[4:]))
		if length == 0 || length > maxTrailer {
			return trailer{audioSize: size}, nil
		}
		markerSize = 4
	}

	audioSize := size - markerSize - length
	if length < 1 || length > maxTrailer || audioSize < 8 {
		return trailer{}, errors.New("QQ 音乐文件尾部不完整，请重新导入原文件")
	}
	payload := make([]byte, length)
	if _, err := source.ReadAt(payload, audioSize); err != nil {
		return trailer{}, err
	}
	if markerSize == 8 {
		key, rest, found := bytes.Cut(payload, []byte(","))
		if !found || bytes.Count(rest, []byte(",")) != 1 {
			return trailer{}, errors.New("QQ 音乐 QTag 信息不完整")
		}
		payload = key
	}
	key := bytes.TrimRight(payload, "\x00")
	if len(key) == 0 {
		return trailer{}, errors.New("QQ 音乐文件内缺少曲目密钥")
	}
	return trailer{audioSize: audioSize, key: key}, nil
}

func decode(source *os.File, output io.Writer) error {
	info, err := source.Stat()
	if err != nil {
		return err
	}
	meta, err := mediaTrailer(source, info.Size())
	if err != nil {
		return err
	}
	cipher, err := qmc.New(meta.key)
	if err != nil {
		return errors.New("QQ 音乐文件内的曲目密钥无法识别")
	}

	// Preserve every decoded byte, including media tags and embedded art.
	raw := io.NewSectionReader(source, 0, meta.audioSize)
	buffer := make([]byte, 256*1024)
	for offset := int64(0); offset < meta.audioSize; {
		count, readErr := raw.Read(buffer)
		if count > 0 {
			chunk := buffer[:count]
			cipher.Decrypt(chunk, int(offset))
			if _, err := output.Write(chunk); err != nil {
				return err
			}
			offset += int64(count)
		}
		if readErr != nil {
			if readErr == io.EOF && offset == meta.audioSize {
				return nil
			}
			return readErr
		}
	}
	return nil
}

func main() {
	if len(os.Args) != 2 {
		fmt.Fprintln(os.Stderr, "用法：qmc-decode QQ音乐文件 > 媒体文件")
		os.Exit(2)
	}
	source, err := os.Open(os.Args[1])
	if err != nil {
		fmt.Fprintln(os.Stderr, "无法读取 QQ 音乐文件")
		os.Exit(1)
	}
	defer source.Close()
	if err := decode(source, os.Stdout); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
