// Modified by f1owerain for iPhone-skydive. See CHANGELOG.md.
#include "MicrophoneGain.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    assert(skyMicPercent(49) == 100 && skyMicPercent(301) == 100);
    for (int percent = 50; percent <= 300; percent += 10) {
        float last = 0;
        int previous = INT16_MIN;
        for (int i = INT16_MIN; i <= INT16_MAX; i++) {
            int16_t s = (int16_t)i;
            skyMicApply(&s, 1, percent, &last);
            assert(s >= previous);
            previous = s;
            assert((i >= 0 && s >= 0) || (i < 0 && s <= 0));
            if (percent == 100 || !i) assert(s == i);
            if (percent > 100) assert(i < 0 ? s <= i : s >= i);
            if (i >= -8000 && i <= 8000) {
                int e = s * 100 - i * percent;
                assert(e >= -100 && e <= 100);
            }
        }
    }
    float last = 0;
    int16_t block[480];
    for (size_t i = 0; i < 480; i++) block[i] = 1000;
    skyMicApply(block, 480, 100, &last);
    skyMicApply(block, 480, 300, &last);
    assert(block[0] <= 1005 && block[479] == 3000);
    for (size_t i = 1; i < 480; i++) assert(block[i] >= block[i-1]);
    for (size_t i = 0; i < 480; i++) block[i] = 0;
    skyMicApply(block, 480, 50, &last);
    for (size_t i = 0; i < 480; i++) assert(block[i] == 0);
    skyMicApply(NULL, 0, 100, &last);
    assert(last == .5f);
    puts("Input gain passed 1,703,936 PCM cases, silence, ramp and reset");
    return 0;
}
