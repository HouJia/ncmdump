package main

import (
	"bytes"
	"encoding/binary"
	"testing"
)

func TestMediaTrailer(t *testing.T) {
	body := []byte("0123456789abcdef")
	key := []byte("YWJj")
	legacy := binary.LittleEndian.AppendUint32(bytes.Join([][]byte{body, key}, nil), uint32(len(key)))
	fields := []byte("YWJj,123,2")
	qtag := binary.BigEndian.AppendUint32(bytes.Join([][]byte{body, fields}, nil), uint32(len(fields)))
	qtag = append(qtag, "QTag"...)

	tests := []struct {
		name   string
		raw    []byte
		key    string
		reject bool
	}{
		{"static", body, "", false},
		{"legacy embedded key", legacy, string(key), false},
		{"QTag embedded key", qtag, string(key), false},
		{"external key STag", bytes.Join([][]byte{body, []byte("STag")}, nil), "", true},
		{"external key musicex", bytes.Join([][]byte{body, []byte("cex\x00")}, nil), "", true},
		{"oversized QTag", []byte("abcdef\xff\xff\xff\xffQTag"), "", true},
		{"truncated legacy trailer", []byte("abcdefga\x64\x00\x00\x00"), "", true},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			got, err := mediaTrailer(bytes.NewReader(test.raw), int64(len(test.raw)))
			if test.reject {
				if err == nil {
					t.Fatal("invalid or externally keyed trailer was accepted")
				}
				return
			}
			if err != nil || got.audioSize != int64(len(body)) || string(got.key) != test.key {
				t.Fatalf("mediaTrailer: size %d, key %q, err %v", got.audioSize, got.key, err)
			}
		})
	}
}
