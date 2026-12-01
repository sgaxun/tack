// Command tisctl prints the installed input sources, the current one, or
// selects one: a small debugging tool for Tack.
//
//	go run ./cmd/tisctl          # list, marking the current source
//	go run ./cmd/tisctl <id>     # select com.apple.keylayout.ABC
package main

import (
	"fmt"
	"os"

	"tack/internal/tis"
)

func main() {
	if len(os.Args) > 1 {
		if err := tis.Select(os.Args[1]); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
	}
	current, _ := tis.Current()
	sources, err := tis.Keyboard()
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	fmt.Println("current:", current)
	for _, s := range sources {
		mark := " "
		if s.ID == current {
			mark = "*"
		}
		fmt.Printf("%s %-45s %s\n", mark, s.ID, s.Name)
	}
}
