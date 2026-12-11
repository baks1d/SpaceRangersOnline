unit OnlineSaveGate;

{$I GameOptions.inc}

interface

// The regular save path is disabled during an online session. The dedicated
// server must still persist its world, so it raises this gate only around its
// own SaveGameToFile call.
var
  OnlineAllowSaveDuringSession: Boolean = False;

implementation

end.
