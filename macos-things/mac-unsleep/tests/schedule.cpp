#include "motion.hpp"
#include <cassert>
#include <cmath>

int main() {
    static_assert(IntervalRange{}.minimum == 25 && IntervalRange{}.maximum == 55);
    auto invalid = IntervalRange(-3, 2000);
    assert(invalid.minimum == 5 && invalid.maximum == 1800);
    assert(IntervalRange(1, 300).minimum == 5);
    auto reversed = IntervalRange(42, 10);
    assert(reversed.minimum == 10 && reversed.maximum == 40);
    assert(IntervalRange(43, 58).minimum == 45 && IntervalRange(43, 58).maximum == 60);
    assert(IntervalRange(1798, 1799).count() == 1);
    assert(IntervalRange(1800, 1800).count() == 1);
    constexpr WorkHours allDay;
    static_assert(allDay.contains(0) && allDay.contains(23));
    constexpr WorkHours daytime(9, 18);
    static_assert(!daytime.contains(8) && daytime.contains(9) && !daytime.contains(18));
    constexpr WorkHours overnight(22, 7);
    static_assert(overnight.contains(22) && overnight.contains(0) && !overnight.contains(7));
    static_assert(!WorkHours(9, 9).contains(9));

    ScreenBounds bounds{-1920, -180, -1, 899};
    assert(distanceToEdge({-1920, -180}, {-1, 0}, bounds) == 0);
    assert(distanceToEdge({-1920, -180}, {0, 1}, bounds) == 1079);
    assert(distanceToEdge({-1000, 0}, {1, 0}, bounds) == 999);
    assert(distanceToEdge({-1000, 0}, {0, -1}, bounds) == 180);
    assert(distanceToEdge({-1000, 0}, {0.6, 0.8}, bounds) == 899 / 0.8);

    Schedule schedule;
    int draws = 0;
    auto pickInterval = [&] { ++draws; return 200; };
    assert(!schedule.ready(115, 15, true, 180, pickInterval));
    assert(!schedule.ready(280, 180, true, 180, pickInterval));
    assert(!schedule.ready(299, 199, true, 180, pickInterval));
    assert(schedule.ready(300, 200, true, 180, pickInterval));
    assert(draws == 1);
    schedule.moved(300, 180);
    assert(!schedule.ready(479, 379, true, 180, pickInterval));
    assert(schedule.ready(480, 380, true, 180, pickInterval));
    assert(!schedule.ready(480, 380, false, 180, pickInterval));
    assert(!schedule.ready(482, 1, true, 180, pickInterval));
    assert(!schedule.ready(680, 199, true, 180, pickInterval));
    assert(schedule.ready(681, 200, true, 180, pickInterval));
    assert(draws == 2);

    Schedule fixed;
    auto pickFive = [] { return 5; };
    assert(!fixed.ready(104.99, 4.99, true, 5, pickFive));
    assert(fixed.ready(105, 5, true, 5, pickFive));
    fixed.moved(105, 5);
    fixed.reschedule(106, 10);
    assert(!fixed.ready(115, 15, true, 5, pickFive));
    assert(fixed.ready(116, 16, true, 5, pickFive));
    assert(!fixed.ready(117, 0, true, 5, pickFive));
    assert(fixed.ready(122, 5, true, 5, pickFive));

    assert(smoothDuration(550, 10, 0) == 1.0);
    assert(smoothDuration(550, 10, 0.5) == 1.0 / 3);
    assert(smoothDuration(550, 10, 1) == 0.2);
    assert(smoothDuration(12, 10, 0) == 0.35);
    assert(smoothDuration(3000, 10, 1) == 2.4 / 5);
    assert(smoothProgress(0) == 0);
    assert(smoothProgress(1) == 1);
    assert(smoothProgress(-1) == 0);
    assert(smoothProgress(2) == 1);
    for (int step = 1; step <= 60; ++step) {
        double previous = smoothProgress((step - 1) / 60.0);
        double current = smoothProgress(step / 60.0);
        assert(current > previous);
        assert(current - previous < .03);
    }
}
