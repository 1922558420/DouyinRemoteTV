#import <XCTest/XCTest.h>
#import "../TV/Audio/Leveler.h"

@interface LevelerTests : XCTestCase
@end

@implementation LevelerTests

// Two seconds of the same signal at different input levels. Measure the
// second half, once the envelope has settled.
static float measure(float amplitude, int rate) {
    TVLeveler state;
    TVLevelReset(&state, rate);
    double energy = 0;
    float samples[480];
    unsigned n = rate / 100;
    AudioBufferList list = {1, {{1, n * sizeof(float), samples}}};
    for (int block = 0; block < 200; block++) {
        for (int j = 0; j < n; j++)
            samples[j] = amplitude * sinf(2 * M_PI * 500 * j / rate);
        TVLevelProcess(&state, &list, n);
        if (block >= 100)
            for (int j = 0; j < n; j++) energy += samples[j] * samples[j];
    }
    return 10 * log10(energy / rate);
}

- (void)testDifferentRecordings {
    for (int rate = 44100; rate <= 48000; rate += 3900) {
        float quiet = measure(0.05f, rate), loud = measure(0.8f, rate);
        NSLog(@"Audio test %d Hz, input gap 24.08 dB, output %.2f and %.2f dBFS", rate, quiet, loud);
        XCTAssertGreaterThan(quiet, -21);
        XCTAssertLessThan(loud, -16);
        XCTAssertLessThan(fabsf(loud - quiet), 2.5f);
    }
}

- (void)testGapsAndSuddenPeaks {
    TVLeveler state;
    TVLevelReset(&state, 48000);
    float samples[960] = {0};
    AudioBufferList list = {1, {{2, sizeof(samples), samples}}};
    TVLevelProcess(&state, &list, 480);
    XCTAssertEqual(state.gain, 1);
    for (int j = 0; j < 960; j++) samples[j] = 0.002f;
    TVLevelProcess(&state, &list, 480);
    XCTAssertEqual(state.gain, 1);
    for (int block = 0; block < 80; block++) {
        for (int j = 0; j < 960; j++) samples[j] = 0.04f;
        TVLevelProcess(&state, &list, 480);
    }
    XCTAssertGreaterThan(state.gain, 2.8);
    samples[0] = 1;
    samples[1] = -0.5f;
    TVLevelProcess(&state, &list, 480);
    XCTAssertLessThanOrEqual(samples[0], 0.89f);
    XCTAssertEqualWithAccuracy(samples[1], -0.5f * samples[0], 0.00001f);
    TVLevelReset(&state, 48000);
    for (int i = 0; i < 960; i++) samples[i] = 0.8f;
    TVLevelProcess(&state, &list, 480);
    XCTAssertLessThan(samples[0], 0.16f);
}

- (void)testSeparateChannelsAndShortBuffer {
    TVLeveler state;
    TVLevelReset(&state, 48000);
    float left[512], right[512];
    struct { UInt32 count; AudioBuffer buffers[2]; } planes =
        {2, {{1, sizeof(left), left}, {1, sizeof(right), right}}};
    for (int i = 0; i < 512; i++) { left[i] = 0.6f; right[i] = 0.2f; }
    TVLevelProcess(&state, (AudioBufferList *)&planes, 513);
    XCTAssertEqual(left[0], 0.6f);
    TVLevelProcess(&state, (AudioBufferList *)&planes, 512);
    XCTAssertLessThan(left[0], 0.3f);
    XCTAssertEqualWithAccuracy(left[511], 3 * right[511], 0.00001f);
}
@end
