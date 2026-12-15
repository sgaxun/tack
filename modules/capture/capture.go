// Package capture hosts the native screenshot, pin and shelf windows.
package capture

type Options struct {
	Directory    string
	Format       string
	Prefix       string
	ShelfMode    string
	ShelfDisplay string
	ShelfCorner  string
	Quality      int
	Scale        int
	Opacity      int
	Duration     int
	Capacity     int
	Border            bool
	Sound             bool
	DoubleLeftAction  string
	SingleRightAction string
	DoubleRightAction string
	Crosshair         bool
	Magnifier    bool
	Cursor       bool
	Hint         bool
	Shadow       bool
	PinBorder    bool
	PinShadow    bool
	Rounded      bool
	DoubleClose  bool
	Restore      bool
	Reverse      bool
	Hover        bool
	RemoveOnDrop bool
}

//mygo:native
//mygo:mainthread
type Service interface {
	Configure(options Options)
	Run(action string)
	Displays() []string
	Shutdown()
}
