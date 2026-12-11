unit OnlineTickMode;

{$I GameOptions.inc}

interface

// When active, ship movement is driven exclusively by server ticks
// (OnlineWorldTick); the day/turn calculation still runs economy, events,
// AI orders and scripts, but does not move ships.
var
  OnlineTickMovementActive: Boolean = False;

implementation

end.
