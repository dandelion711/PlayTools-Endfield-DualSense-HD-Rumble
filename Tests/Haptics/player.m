// Exercise the real assignment code without mutating attached hardware.
#import "../../PlayTools/Haptics/EndfieldPlayer.h"
#include <assert.h>

@interface TestPad : NSObject
@property GCControllerPlayerIndex playerIndex;
@end
@implementation TestPad
@end

int main(void) {
    @autoreleasepool {
        GCController *pad = (GCController *)[TestPad new];
        GCController *other = (GCController *)[TestPad new];
        pad.playerIndex = GCControllerPlayerIndexUnset;
        assert(!assignMotionPlayer(pad, @[]));
        assert(!assignMotionPlayer(pad, @[other]));
        assert(!assignMotionPlayer(pad, @[pad, other]));
        assert(pad.playerIndex == GCControllerPlayerIndexUnset);
        assert(assignMotionPlayer(pad, @[pad]));
        assert(pad.playerIndex == GCControllerPlayerIndex1);
        for (NSInteger i = 0; i < 4; ++i) {
            pad.playerIndex = i;
            assert(!assignMotionPlayer(pad, @[pad]));
            assert(pad.playerIndex == i);
        }
        puts("PASS assign sole unset player, preserve assigned players, refuse ambiguous controllers");
    }
}
