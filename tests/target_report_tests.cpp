// SPDX-License-Identifier: MIT
#include "../src/target_report.hpp"
#include <array>
#include <cassert>
#include <cstdio>
using namespace mc203se::input;
int main() {
    for (unsigned buttons = 0; buttons < 256; ++buttons) {
        std::array<uint8_t,8> bytes{uint8_t(buttons),0,0,0,0,0,128,127};
        TargetReport out;
        assert(decode_target_report(bytes.data(),bytes.size(),out));
        assert(out.markers == ((buttons & 224) >> 3) && out.native == (buttons & 31));
    }
    for (int x : {-32768,-256,-128,-1,0,1,127,128,255,256,32767})
        for (int y : {-32768,-1,0,1,32767}) {
            const uint8_t bytes[]{32,0,uint8_t(x),uint8_t(x >> 8),uint8_t(y),uint8_t(y >> 8),0,0};
            TargetReport out;
            assert(decode_target_report(bytes,sizeof(bytes),out) && out.x == x && out.y == y);
        }
    TargetReport sentinel{4,2,-10,10};
    std::array<uint8_t,9> bytes{};
    for (size_t length : {size_t(0),size_t(7),size_t(9)})
        assert(!decode_target_report(bytes.data(),length,sentinel));
    assert(!decode_target_report(nullptr,8,sentinel));
    for (unsigned reserved=1;reserved<256;++reserved) {
        bytes[1]=uint8_t(reserved);
        assert(!decode_target_report(bytes.data(),8,sentinel));
    }
    assert(sentinel.markers==4 && sentinel.native==2 && sentinel.x==-10 && sentinel.y==10);
    std::puts("target report tests passed");
}
