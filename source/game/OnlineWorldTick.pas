unit OnlineWorldTick;

{$I GameOptions.inc}

interface

uses
  aGalaxy,
  aShip,
  EC_Struct;

// Advance ships of the star by StepCount movement steps. The original per-day
// loop uses 200 steps (BaseMovementStepsPerTurn); running one step per server
// tick decouples movement from the player's End Turn action.
// Radius <= 0 simulates every ship; otherwise only ships within Radius of
// Center are advanced (interest management), the player is always advanced.
// MoveBots also issues deterministic patrol orders for idle NPC ships in range.
procedure AdvanceWorldTickNear(Star: TStar; const Center: TPointF; Radius: Single;
    StepCount: Integer; MoveBots: Boolean);
procedure AdvanceWorldTick(Star: TStar; StepCount: Integer; MoveBots: Boolean);
function OnlineTickMovingShipCount(Star: TStar): Integer;

implementation

uses
  SysUtils,
  Math,
  aPath,
  aPlayer,
  aMyFunction;

function ShipInInterest(Ship: TShip; const Center: TPointF; Radius: Single): Boolean;
begin
  if Radius <= 0 then
    Exit(True);
  if Ship = GetPlayer then
    Exit(True);
  Result := PointDistance(Ship.Position, Center) <= Radius;
end;

procedure EnsureMovementPath(Ship: TShip; Star: TStar);
begin
  if not Ship.InNormalSpace then
    Exit;
  if Ship.DockedTo <> nil then
    Exit;
  if not (Ship.Order in [soMove, soLand, soFollowShip]) then
    Exit;
  if Ship.MovementPath = nil then
    Exit;
  if Ship.MovementPath.ActiveHead = nil then
    Ship.BuildOrderMovementPath(Star.MovementStepCount);
end;

procedure IssueBotPatrolOrder(Ship: TShip; Star: TStar; Turn: Integer);
var
  Angle, Radius: Single;
  Destination: TPointF;
begin
  if not Ship.InNormalSpace then
    Exit;
  if (Ship.DockedTo <> nil) or (Ship.CurrentPlanet <> nil) then
    Exit;
  if Ship.IsHullDestroyed then
    Exit;
  if Ship.MovementPath = nil then
    Exit;
  Angle := DegToRad(SeededRandomIntRange(0, 359, Cardinal(Ship.Id) * 977 + Cardinal(Turn)));
  Radius := 900 + SeededRandomIntRange(0, 2500, Cardinal(Ship.Seed) + Cardinal(Turn) * 31);
  Destination := MakePointF(Sin(Angle) * Radius, -Cos(Angle) * Radius);
  Ship.OrderMove(Destination, False);
  if Ship.Order = soMove then
    Ship.BuildOrderMovementPath(Star.MovementStepCount);
end;

procedure AdvanceWorldTickNear(Star: TStar; const Center: TPointF; Radius: Single;
    StepCount: Integer; MoveBots: Boolean);
var
  I, J: Integer;
  Ship: TShip;
begin
  if Star = nil then
    Exit;
  if StepCount < 1 then
    StepCount := 1;
  for J := 1 to StepCount do
  begin
    for I := 0 to Star.Ships.Count - 1 do
    begin
      if not (TObject(Star.Ships[I]) is TShip) then
        Continue;
      Ship := TShip(Star.Ships[I]);
      if Ship.IsHullDestroyed then
        Continue;
      if not ShipInInterest(Ship, Center, Radius) then
        Continue;
      EnsureMovementPath(Ship, Star);
      Ship.ProcessMovementStep(0, False);
      // Direct tick movement bypasses the turn film. Heading updates here;
      // the per-frame smoother interpolates the drawn position.
      if Ship.Graphic <> nil then
        Ship.Graphic.SetAngle(HeadingDegreesToByte(Ship.MovementDirection));
    end;
  end;
  if not MoveBots then
    Exit;
  for I := 0 to Star.Ships.Count - 1 do
  begin
    if not (TObject(Star.Ships[I]) is TShip) then
      Continue;
    Ship := TShip(Star.Ships[I]);
    if GetPlayer = Ship then
      Continue;
    if not ShipInInterest(Ship, Center, Radius) then
      Continue;
    if (Ship.Order = soNone) and (Ship.MovementPath <> nil)
        and (Ship.MovementPath.ActiveHead = nil)
        and (((Cardinal(Ship.Id) * 7 + Cardinal(Galaxy.CurrentTurn) * 13) mod 97) = 0) then
      IssueBotPatrolOrder(Ship, Star, Galaxy.CurrentTurn);
  end;
end;

procedure AdvanceWorldTick(Star: TStar; StepCount: Integer; MoveBots: Boolean);
var
  Center: TPointF;
begin
  Center := MakePointF(0, 0);
  AdvanceWorldTickNear(Star, Center, -1, StepCount, MoveBots);
end;

function OnlineTickMovingShipCount(Star: TStar): Integer;
var
  I: Integer;
  Ship: TShip;
begin
  Result := 0;
  if Star = nil then
    Exit;
  for I := 0 to Star.Ships.Count - 1 do
  begin
    if not (TObject(Star.Ships[I]) is TShip) then
      Continue;
    Ship := TShip(Star.Ships[I]);
    if (Ship.MovementPath <> nil) and (Ship.MovementPath.ActiveHead <> nil) then
      Inc(Result);
  end;
end;

end.
