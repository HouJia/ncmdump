package qmc

// Stream applies the QMC mask starting at the given byte offset.
type Stream interface {
	Decrypt(buf []byte, offset int)
}

// New creates a stream decoder for a key embedded in the file. An empty
// key selects the legacy static mask.
func New(key []byte) (Stream, error) {
	if len(key) == 0 {
		return newStaticCipher(), nil
	}

	decoded, err := deriveKey(key)
	if err != nil {
		return nil, err
	}
	if len(decoded) > 300 {
		return newRC4Cipher(decoded)
	}
	return newMapCipher(decoded)
}
