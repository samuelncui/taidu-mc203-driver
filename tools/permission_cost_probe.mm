// SPDX-License-Identifier: MIT
// Read-only native permission-query cost. No prompt, event posting or USB.
#import <ApplicationServices/ApplicationServices.h>
#include <mach/mach_time.h>
#include <algorithm>
#include <cstdio>
#include <utility>
#include <vector>

int main() {
    mach_timebase_info_data_t base;
    if (mach_timebase_info(&base) != KERN_SUCCESS) return 1;
    const auto ns = [&] { return double(mach_absolute_time()) * base.numer / base.denom; };
    for (auto [name, which] : {std::pair{"AX",0}, std::pair{"Preflight",1}, std::pair{"Both",2}}) {
        std::vector<double> samples;
        bool granted = true;
        const double start = ns();
        for (unsigned i = 0; i < 256; ++i) {
            const double before = ns();
            const bool okay = which == 0 ? AXIsProcessTrusted() : which == 1 ? CGPreflightPostEventAccess() :
                (AXIsProcessTrusted() && CGPreflightPostEventAccess());
            samples.push_back((ns() - before) / 1e3);
            granted &= okay;
            if (ns() - start > 3e9) break;
        }
        std::sort(samples.begin(), samples.end());
        double sum = 0;
        for (const auto value : samples) sum += value;
        std::printf("%s granted=%d calls=%zu avg_us=%.3f p50_us=%.3f p95_us=%.3f max_us=%.3f\n", name,
            granted, samples.size(), sum / samples.size(), samples[samples.size()/2],
            samples[samples.size()*95/100], samples.back());
    }
}
