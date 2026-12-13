// Wwise looks up the real GCController by playerIndex. Sending a synthetic
// device ID alone cannot find a controller still reporting indexUnset.
#pragma once
#import <GameController/GameController.h>

static inline BOOL assignMotionPlayer(GCController *pad, NSArray<GCController *> *controllers) {
    if (controllers.count != 1 || controllers.firstObject != pad ||
        pad.playerIndex != GCControllerPlayerIndexUnset) return NO;
    pad.playerIndex = GCControllerPlayerIndex1;
    return pad.playerIndex == GCControllerPlayerIndex1;
}
