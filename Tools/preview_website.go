// Run from the project root: go run Tools/preview_website.go
package main

import (
	"log"
	"mime"
	"net"
	"net/http"
	"os"
)

func main() {
	if _, err := os.Stat("Website/index.html"); err != nil {
		log.Fatal(err)
	}
	// FileServer handles byte ranges for seeking. Keep captions typed on macOS.
	if err := mime.AddExtensionType(".vtt", "text/vtt"); err != nil {
		log.Fatal(err)
	}
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		log.Fatal(err)
	}
	log.Printf("Beddy Butler preview: http://%s/#explainer", listener.Addr())
	log.Fatal(http.Serve(listener, http.FileServer(http.Dir("Website"))))
}
