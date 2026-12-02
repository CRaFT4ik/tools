#pragma once

#include <algorithm>
#include <cstdint>
#include <limits>
#include <optional>

struct IntervalRange {
    static constexpr int lowerLimit = 5;
    static constexpr int upperLimit = 30 * 60;
    static constexpr int step = 5;
    int minimum;
    int maximum;

    constexpr IntervalRange(int first = 25, int second = 55)
        : minimum(snap(std::min(first, second))),
          maximum(snap(std::max(first, second))) {}

    constexpr uint32_t count() const { return maximum - minimum + 1; }

private:
    static constexpr int snap(int seconds) {
        int bounded = std::clamp(seconds, lowerLimit, upperLimit);
        return ((bounded + step / 2) / step) * step;
    }
};

struct WorkHours {
    int start;
    int end;

    constexpr WorkHours(int first = 0, int last = 24)
        : start(std::clamp(first, 0, 23)), end(std::clamp(last, 0, 24)) {}

    constexpr bool contains(int hour) const {
        return start <= end ? start <= hour && hour < end : hour >= start || hour < end;
    }
};

struct MotionPoint { double x, y; };
struct ScreenBounds { double left, top, right, bottom; };

inline double distanceToEdge(MotionPoint start, MotionPoint direction, ScreenBounds bounds) {
    auto axisLimit = [](double position, double delta, double lower, double upper) {
        if (delta > 0) return (upper - position) / delta;
        if (delta < 0) return (lower - position) / delta;
        return std::numeric_limits<double>::infinity();
    };
    return std::max(0.0, std::min(axisLimit(start.x, direction.x, bounds.left, bounds.right),
                                  axisLimit(start.y, direction.y, bounds.top, bounds.bottom)));
}

class Schedule {
public:
    template <typename PickInterval>
    bool ready(double now, double idle, bool enabled, int minimum, PickInterval pickInterval) {
        if (!enabled || idle < minimum) {
            deadline.reset();
            return false;
        }
        if (!deadline) deadline = now - idle + pickInterval();
        return now >= *deadline;
    }

    void moved(double now, double interval) { deadline = now + interval; }
    void reschedule(double now, double interval) {
        if (deadline) moved(now, interval);
    }

private:
    std::optional<double> deadline;
};

inline double smoothDuration(double distance, double minimumInterval, double randomFraction) {
    double baseDuration = std::min(std::clamp(distance / 550.0, 0.35, 2.4),
                                   minimumInterval * 0.9);
    return baseDuration / (1.0 + 4.0 * randomFraction);
}

inline double smoothProgress(double fraction) {
    double t = std::clamp(fraction, 0.0, 1.0);
    return t * t * (3 - 2 * t);
}
