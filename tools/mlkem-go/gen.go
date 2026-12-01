// The reference side of tools/test-mlkem-go-differential.sh: Go's crypto/mlkem (and crypto/mlkem/mlkemtest for encapsulation from a fixed message) writes the cases
// tools/mlkem-go/verify.ab checks abla/crypto/mlkem against, one per line, fields in hex:
//
//	K d z ek                    key generation from the seeds d and z (Go's 64-byte seed is d || z): the encapsulation key
//	E ek m ct ss                encapsulation of the message m under ek (FIPS 203 Encaps_internal): the ciphertext and the shared secret
//	D d z ct ss                 decapsulation under the key of the seeds d, z
//	F d z ct pos xor ss         the same with byte pos of ct xored with xor (implicit rejection): Go's shared secret of the changed ciphertext
//	V ek accept                 whether Go takes ek as an encapsulation key (accept 1/0): wrong lengths and coefficients at q or above
//	W d z ct                    a ciphertext of the wrong length: Go's decapsulation refuses it
//
// usage: gen SEED KEYS RANDOM_CIPHERTEXTS
package main

import (
	"bufio"
	"crypto/mlkem"
	"crypto/mlkem/mlkemtest"
	"encoding/hex"
	"fmt"
	"math/rand"
	"os"
	"strconv"
)

func h(b []byte) string { return hex.EncodeToString(b) }

func main() {
	seed, _ := strconv.ParseInt(os.Args[1], 10, 64)
	keys, _ := strconv.Atoi(os.Args[2])
	randoms, _ := strconv.Atoi(os.Args[3])
	r := rand.New(rand.NewSource(seed))
	buf := func(n int) []byte { b := make([]byte, n); r.Read(b); return b }
	out := bufio.NewWriter(os.Stdout)
	defer out.Flush()
	for k := 0; k < keys; k++ {
		s := buf(64)
		if k == 0 { // the all-zero seed
			s = make([]byte, 64)
		} else if k == 1 { // all 0xff
			for i := range s {
				s[i] = 0xff
			}
		}
		dk, err := mlkem.NewDecapsulationKey768(s)
		if err != nil {
			panic(err)
		}
		ek := dk.EncapsulationKey()
		d, z := s[:32], s[32:]
		fmt.Fprintf(out, "K %s %s %s\n", h(d), h(z), h(ek.Bytes()))
		// encapsulations: a fresh message each, including all-zero and all-ones
		for e := 0; e < 3; e++ {
			m := buf(32)
			if k == 0 && e == 0 {
				m = make([]byte, 32)
			}
			ss, ct, err := mlkemtest.Encapsulate768(ek, m)
			if err != nil {
				panic(err)
			}
			fmt.Fprintf(out, "E %s %s %s %s\n", h(ek.Bytes()), h(m), h(ct), h(ss))
			got, err := dk.Decapsulate(ct)
			if err != nil || h(got) != h(ss) {
				panic("go does not decapsulate its own ciphertext")
			}
			fmt.Fprintf(out, "D %s %s %s %s\n", h(d), h(z), h(ct), h(got))
			// a flip of every byte on the first few keys' first ciphertext, a few on the rest
			if e == 0 {
				flips := 1088
				if k >= 3 {
					flips = 12
				}
				for p := 0; p < flips; p++ {
					pos := p
					if k >= 3 {
						pos = r.Intn(1088)
					}
					x := byte(1 + r.Intn(255))
					if p%3 == 0 {
						x = 1 << uint(r.Intn(8))
					}
					c2 := append([]byte(nil), ct...)
					c2[pos] ^= x
					ss2, err := dk.Decapsulate(c2)
					if err != nil {
						panic(err)
					}
					fmt.Fprintf(out, "F %s %s %s %d %d %s\n", h(d), h(z), h(ct), pos, x, h(ss2))
				}
			}
		}
		// random ciphertexts (never made by Encaps)
		for c := 0; c < randoms; c++ {
			ct := buf(1088)
			ss, err := dk.Decapsulate(ct)
			if err != nil {
				panic(err)
			}
			fmt.Fprintf(out, "D %s %s %s %s\n", h(d), h(z), h(ct), h(ss))
		}
		// wrong-length ciphertexts
		for _, n := range []int{0, 1, 1087, 1089, 1184, 1568} {
			ct := buf(n)
			if _, err := dk.Decapsulate(ct); err == nil {
				panic("go took a ciphertext of the wrong length")
			}
			fmt.Fprintf(out, "W %s %s %s\n", h(d), h(z), h(ct))
		}
		// encapsulation key checks from this key's: wrong lengths, and a coefficient set to q-1 (accepted), q, q+1, 4095 at the first, a middle and the last positions
		good := ek.Bytes()
		emit := func(b []byte) {
			_, err := mlkem.NewEncapsulationKey768(b)
			a := 0
			if err == nil {
				a = 1
			}
			fmt.Fprintf(out, "V %s %d\n", h(b), a)
		}
		emit(good)
		for _, n := range []int{0, 1, 1183, 1185, 1216, 1152, 2400} {
			b := make([]byte, n)
			copy(b, good)
			emit(b)
		}
		for _, idx := range []int{0, 1, 255, 256, 300, 511, 1} {
			for _, v := range []int{3328, 3329, 3330, 4095, 4094} {
				b := append([]byte(nil), good...)
				i := idx
				if k%2 == 1 {
					i = 3 + r.Intn(255) // another of the 256 x 3 coefficients
				}
				off := (i / 2) * 3 // two 12-bit values in 3 bytes
				if i%2 == 0 {
					b[off] = byte(v)
					b[off+1] = b[off+1]&0xf0 | byte(v>>8)
				} else {
					b[off+1] = b[off+1]&0x0f | byte(v&15)<<4
					b[off+2] = byte(v >> 4)
				}
				emit(b)
			}
		}
		// any change in the last 32 bytes (rho) is a different key, still valid
		b := append([]byte(nil), good...)
		b[1183] ^= 0xff
		emit(b)
		// a coefficient in the last triple of the vector (position 767: bytes 1149..1151)
		b = append([]byte(nil), good...)
		b[1151] = 0xff
		emit(b)
	}
}
