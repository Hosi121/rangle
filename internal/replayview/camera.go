package replayview

import (
	"encoding/base64"
	"encoding/binary"
	"math"
)

func ValidEncodedCamera(encoded string) bool {
	if len(encoded) != 54 {
		return false
	}
	bytes, err := base64.RawURLEncoding.Strict().DecodeString(encoded)
	if err != nil || len(bytes) != 40 {
		return false
	}
	var camera [10]float64
	for i := range camera {
		camera[i] = float64(math.Float32frombits(binary.LittleEndian.Uint32(bytes[i*4:])))
	}
	return ValidCamera(camera[:])
}

// ValidCamera checks the position, orbit target, up vector and zoom accepted by the viewer.
func ValidCamera(values []float64) bool {
	if len(values) != 10 {
		return false
	}
	for _, value := range values {
		if math.IsNaN(value) || math.Abs(value) > 1_000_000 {
			return false
		}
	}
	if values[9] < .25 || values[9] > 4 {
		return false
	}
	dx, dy, dz := values[0]-values[3], values[1]-values[4], values[2]-values[5]
	x := dy*values[8] - dz*values[7]
	y := dz*values[6] - dx*values[8]
	z := dx*values[7] - dy*values[6]
	return x*x+y*y+z*z >= 1e-12
}
