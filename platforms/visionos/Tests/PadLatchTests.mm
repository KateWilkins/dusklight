#import <XCTest/XCTest.h>

#include <dolphin/pad.h>
#include <cstdint>

extern "C" void aurora_pad_latch_button_down(uint32_t port, uint16_t padButtonMask);
extern "C" uint16_t aurora_pad_consume_latched_buttons(uint32_t port);

@interface PadLatchTests : XCTestCase
@end

@implementation PadLatchTests

- (void)tearDown {
    for (uint32_t port = 0; port < 4; ++port) {
        aurora_pad_consume_latched_buttons(port);
    }
    [super tearDown];
}

// A quick tap is latched even though the button is no longer held when the game reads it.
// The latch is delivered once and is clear on the following read.
- (void)testQuickTapSurvivesUntilOneReadThenClears {
    aurora_pad_latch_button_down(0, PAD_BUTTON_A);
    const uint16_t firstRead = aurora_pad_consume_latched_buttons(0);
    XCTAssertEqual(firstRead, PAD_BUTTON_A);
    const uint16_t secondRead = aurora_pad_consume_latched_buttons(0);
    XCTAssertEqual(secondRead, 0);
}

- (void)testMultipleButtonsTappedBetweenReadsAreAllPreserved {
    aurora_pad_latch_button_down(0, PAD_BUTTON_A);
    aurora_pad_latch_button_down(0, PAD_BUTTON_B);
    aurora_pad_latch_button_down(0, PAD_TRIGGER_Z);
    const uint16_t read = aurora_pad_consume_latched_buttons(0);
    XCTAssertEqual(read, PAD_BUTTON_A | PAD_BUTTON_B | PAD_TRIGGER_Z);
    XCTAssertEqual(aurora_pad_consume_latched_buttons(0), 0);
}

- (void)testLatchIsIsolatedPerPort {
    aurora_pad_latch_button_down(0, PAD_BUTTON_A);
    XCTAssertEqual(aurora_pad_consume_latched_buttons(1), 0);
    XCTAssertEqual(aurora_pad_consume_latched_buttons(0), PAD_BUTTON_A);

    aurora_pad_latch_button_down(1, PAD_BUTTON_X);
    aurora_pad_latch_button_down(2, PAD_BUTTON_Y);
    XCTAssertEqual(aurora_pad_consume_latched_buttons(0), 0);
    XCTAssertEqual(aurora_pad_consume_latched_buttons(1), PAD_BUTTON_X);
    XCTAssertEqual(aurora_pad_consume_latched_buttons(2), PAD_BUTTON_Y);
    XCTAssertEqual(aurora_pad_consume_latched_buttons(3), 0);
}

- (void)testHeldButtonOrLatchKeepsTheSamePressedBit {
    // Held state and a latched edge of the same button combine with OR, so the
    // reported button stays pressed and does not become a second distinct press.
    const uint16_t held = PAD_BUTTON_A;
    aurora_pad_latch_button_down(0, PAD_BUTTON_A);
    const uint16_t combined = held | aurora_pad_consume_latched_buttons(0);
    XCTAssertEqual(combined, PAD_BUTTON_A);
    // Next tick the button is still held, and the latch is gone.
    const uint16_t next = held | aurora_pad_consume_latched_buttons(0);
    XCTAssertEqual(next, PAD_BUTTON_A);
}

- (void)testOutOfRangePortIsIgnored {
    aurora_pad_latch_button_down(9, PAD_BUTTON_A);
    XCTAssertEqual(aurora_pad_consume_latched_buttons(9), 0);
    XCTAssertEqual(aurora_pad_consume_latched_buttons(0), 0);
}

@end
