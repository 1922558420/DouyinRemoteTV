package main

// #include <stdlib.h>
import "C"
import (
	"livingroom"
	"unsafe"
)

//export RemoteTVCall
func RemoteTVCall(input *C.char) *C.char { return C.CString(livingroom.Handle(C.GoString(input))) }

//export RemoteTVStatus
func RemoteTVStatus(path *C.char) *C.char {
	return C.CString(livingroom.PlaybackStatus(C.GoString(path)))
}

//export RemoteTVRelease
func RemoteTVRelease(p *C.char) { C.free(unsafe.Pointer(p)) }
func main()                     {}
