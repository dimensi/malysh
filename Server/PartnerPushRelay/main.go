//go:build !ycf

package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
)

// Bash runtime entrypoint: the invocation envelope arrives on stdin and the
// response envelope is written to stdout; stderr carries diagnostics.
// The ycf build tag excludes this file when the Yandex Cloud Functions Go
// builder generates its own entrypoint, so the same sources deploy through
// either runtime.
func main() {
	input, err := io.ReadAll(os.Stdin)
	if err != nil {
		fatal("read stdin")
	}
	var call invocation
	if err := json.Unmarshal(input, &call); err != nil {
		fatal("parse invocation")
	}
	result, err := Handler(context.Background(), call)
	if err != nil {
		fatal("handler")
	}
	output, err := json.Marshal(result)
	if err != nil {
		fatal("encode response")
	}
	if _, err := os.Stdout.Write(output); err != nil {
		fatal("write response")
	}
}

func fatal(stage string) {
	fmt.Fprintf(os.Stderr, "relay %s failed\n", stage)
	os.Exit(1)
}
